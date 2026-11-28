"""Offline tests of the physical-bench client. No CAN or serial device is opened.

    python3 -B test/test_interop.py

All traffic below is synthetic. Reports are in-memory assertions and never
become entries in the hardware evidence archive.
"""
from collections import Counter
from dataclasses import replace
from pathlib import Path
from tempfile import TemporaryDirectory
import json
import socket
import sys
import unittest
from unittest.mock import Mock, patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "board"))
import interop


class SyntheticBoard:
    def __init__(self):
        self.peer = None
        self.sent = []
        self.inbox = []
        self.tec = 0
        self.image_id = None

    def send(self, frame):
        self.sent.append(frame)
        self.peer.inbox.append(frame)

    def receive(self):
        if not self.inbox:
            raise TimeoutError("synthetic board has no incoming frame")
        return self.inbox.pop(0)

    def status(self):
        return dict(bus_off=False, error_passive=False, error_seen=False,
                    rx_overrun=False, tx_ready=True, rx_pending=bool(self.inbox),
                    tx_done_seen=bool(self.sent), rec=0, tec=self.tec, image_id=self.image_id)


class SyntheticPeer:
    def __init__(self, board, failure=None):
        self.board = board
        self.failure = failure
        self.sent = []
        self.inbox = []
        board.peer = self

    def send(self, frame):
        self.sent.append(frame)
        if self.failure == "reverse_mismatch":
            frame = replace(frame, identifier=frame.identifier ^ 1)
        self.board.inbox.append(frame)
        if self.failure == "counter":
            self.board.tec = 8

    def receive(self, timeout_seconds):
        if not self.inbox or self.failure == "timeout":
            raise TimeoutError("synthetic peer timed out")
        frame = self.inbox.pop(0)
        if self.failure == "mismatch":
            return replace(frame, identifier=frame.identifier ^ 1)
        return frame

    def expect_quiet(self, timeout_seconds):
        if self.inbox:
            raise ValueError("unexpected synthetic CAN traffic")


class SocketCANLayout(unittest.TestCase):
    def test_classical_and_fd_datagrams(self):
        # Linux UAPI linux/can.h places payload at byte 8 in both ABIs.
        classic = interop.Frame(0x123, False, False, False, b"\xca\xfe")
        encoded = interop.encode_frame(classic)
        self.assertEqual(len(encoded), 16)
        self.assertEqual(int.from_bytes(encoded[:4], sys.byteorder), 0x123)
        self.assertEqual(encoded[4:8], bytes([2, 0, 0, 0]))
        self.assertEqual(encoded[8:], b"\xca\xfe" + bytes(6))
        self.assertEqual(interop.decode_frame(encoded), classic)

        for count in (0, 8, 12, 16, 20, 64):
            with self.subTest(length=count):
                fd = interop.Frame(0x18DA0012, True, True, True, bytes(range(count)))
                encoded = interop.encode_frame(fd)
                self.assertEqual(len(encoded), 72)
                self.assertEqual(int.from_bytes(encoded[:4], sys.byteorder), 0x98DA0012)
                self.assertEqual(encoded[4], count)
                # BRS, with the optional newer CANFD_FDF marker on transmit.
                self.assertIn(encoded[5], (1, 5))
                self.assertEqual(encoded[6:8], bytes(2))
                self.assertEqual(encoded[8:], fd.data + bytes(64-count))
                for flags in (1, 5):
                    # Linux peers may supply the FDF marker to userspace.
                    wire = encoded[:5] + bytes([flags]) + encoded[6:]
                    self.assertEqual(interop.decode_frame(wire), fd)

    def test_peer_rejects_local_echo_and_truncated_capture(self):
        packet = interop.encode_frame(interop.Frame(0x123, False, False, False, b""))
        sock = Mock(spec=socket.socket)
        peer = interop.Peer(sock)
        # These are recvmsg flags, distinct from flags at wire byte 5.
        for flag in (socket.MSG_DONTROUTE, getattr(socket, "MSG_CONFIRM", 0x800),
                     socket.MSG_TRUNC):
            with self.subTest(flag=flag):
                sock.recvmsg.return_value = (packet, [], flag, ("can0",))
                with self.assertRaises(RuntimeError):
                    peer.receive(0.005)

    def test_invalid_length_and_error_frame(self):
        classic = interop.encode_frame(interop.Frame(1, False, False, False, b""))
        for packet in (classic[:-1], classic[:4] + b"\x09" + classic[5:],
                       (0x20000001).to_bytes(4, sys.byteorder) + classic[4:]):
            with self.subTest(datagram=packet.hex()):
                with self.assertRaises((ValueError, RuntimeError)):
                    interop.decode_frame(packet)


class ProgrammedImage(unittest.TestCase):
    def test_status_decodes_little_endian_image_id(self):
        reply = bytearray(74)
        board = interop.Board(None)
        board.request = Mock(return_value=reply)
        self.assertIsNone(board.status()["image_id"])
        reply[9:16] = bytes.fromhex("19 00 03 78 56 34 12")
        status = board.status()
        self.assertEqual((status["tec"], status["rec"], status["image_id"]), (25, 3, "12345678"))

    def test_manifest_matches_the_selected_file(self):
        digest = "ab" * 32
        route = dict(schema="canfd-route-v1", part="xc7s25csga225-1", bitstream_sha256=digest)
        with TemporaryDirectory() as work:
            path = Path(work) / "routed.json"
            path.write_text(json.dumps(route))
            self.assertIsNone(interop.routed_image_id(path, digest))
            route["image_id"] = "12345678"
            path.write_text(json.dumps(route))
            self.assertEqual(interop.routed_image_id(path, digest), "12345678")
            with self.assertRaisesRegex(ValueError, "SHA-256"):
                interop.routed_image_id(path, "11" * 32)
            for bad in (None, "00000000", "123", "xyz01234"):
                route["image_id"] = bad
                path.write_text(json.dumps(route))
                with self.assertRaisesRegex(ValueError, "image ID"):
                    interop.routed_image_id(path, digest)

    def test_image_mismatch_blocks_first_transmission(self):
        for live in (None, "12435678"):
            with self.subTest(live=live):
                board = SyntheticBoard()
                board.image_id = live
                peer = SyntheticPeer(board)
                report = {"checks": []}
                with self.assertRaisesRegex(RuntimeError, "FPGA STATUS image ID"):
                    interop.exercise(board, peer, report, expected_image_id="12345678")
                self.assertEqual((board.sent, peer.sent, report["checks"]), ([], [], []))

    def test_matching_tag_and_reconfiguration(self):
        board = SyntheticBoard()
        board.image_id = "12345678"
        peer = SyntheticPeer(board)
        report = {"checks": []}
        interop.exercise(board, peer, report, expected_image_id=board.image_id)
        self.assertTrue(all(r["status"]["image_id"] == board.image_id for r in report["checks"]))
        self.assertEqual(report["status_after"]["image_id"], board.image_id)

        def reconfigure():
            board.image_id = "90abcdef"
        report = {"checks": []}
        with self.assertRaisesRegex(RuntimeError, "FPGA STATUS image ID"):
            interop.exercise(board, peer, report, checkpoint=reconfigure, expected_image_id="12345678")
        self.assertFalse(report["checks"][-1]["passed"])


class SocketCANHealth(unittest.TestCase):
    def test_quiet_accepts_legacy_timeout_and_propagates_socket_failure(self):
        class LegacySocketTimeout(OSError):
            pass

        sock = Mock(spec=socket.socket)
        peer = interop.Peer(sock)
        # Through Python 3.9, socket.timeout was distinct from TimeoutError.
        with patch.object(socket, "timeout", LegacySocketTimeout):
            for error in (LegacySocketTimeout(), TimeoutError()):
                sock.recvmsg.side_effect = error
                peer.expect_quiet(0.02)
            sock.recvmsg.side_effect = OSError("disconnected")
            with self.assertRaisesRegex(OSError, "disconnected"):
                peer.expect_quiet(0.02)

    def test_optional_controller_counters(self):
        counters = dict(restarts=3, bus_error=2, arbitration_lost=1, error_warning=4,
                        error_passive=5, bus_off=6)
        def snapshot(packets, xstats=None):
            linkinfo = {"info_kind": "can", "info_data": {"state": "ERROR-ACTIVE"}}
            if xstats is not None:
                linkinfo["info_xstats"] = xstats
            return {"linkinfo": linkinfo,
                    "stats64": {d: dict(packets=packets, errors=0, dropped=0) for d in ("rx", "tx")}}

        first = 39
        last = first + len(interop.cases())
        for optional in (None, {}, counters, {"bus_error": 2}):
            interop.check_link_deltas(snapshot(first, optional), snapshot(last, optional))
        for key, value in counters.items():
            with self.subTest(counter=key):
                with self.assertRaisesRegex(RuntimeError, key):
                    interop.check_link_deltas(snapshot(first, counters),
                                              snapshot(last, {**counters, key: value + 1}))
        for missing in ({}, {"bus_error": 0}):
            with self.assertRaisesRegex(RuntimeError, "bus_error"):
                interop.check_link_deltas(snapshot(first, {"bus_error": 2}), snapshot(last, missing))


class BenchAcceptance(unittest.TestCase):
    def test_offline_bidirectional_traffic(self):
        board = SyntheticBoard()
        peer = SyntheticPeer(board)
        report = {"checks": []}
        interop.exercise(board, peer, report)
        expected_profiles = [(True, brs, size) for brs in (False, True) for size in (0, 8, 12, 16, 20, 64)]
        expected_profiles += [(False, False, size) for size in (0, 8)]
        expected = Counter((ext, fd, brs, size) for ext in (False, True)
                           for fd, brs, size in expected_profiles)
        self.assertEqual(len(report["checks"]), 2 * sum(expected.values()))
        for row in report["checks"]:
            self.assertTrue(row["passed"])
            self.assertEqual(row["expected"], row["observed"])
        self.assertFalse(board.inbox or peer.inbox)
        # Each direction covers the same CAN formats and payload boundaries.
        def coverage(frames):
            return Counter((f.extended, f.fd, f.brs, len(f.data)) for f in frames)
        self.assertEqual(coverage(board.sent), expected)
        self.assertEqual(coverage(peer.sent), expected)

    def test_failure_cannot_complete_acceptance(self):
        for failure in ("timeout", "mismatch", "reverse_mismatch", "counter"):
            with self.subTest(failure=failure):
                board = SyntheticBoard()
                peer = SyntheticPeer(board, failure)
                report = {"checks": []}
                with self.assertRaises((ValueError, RuntimeError, TimeoutError)):
                    interop.exercise(board, peer, report)
                self.assertTrue(report["checks"])
                self.assertFalse(report["checks"][-1]["passed"])


if __name__ == "__main__":
    unittest.main()
