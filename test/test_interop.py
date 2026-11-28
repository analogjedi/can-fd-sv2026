"""Offline tests of the physical-bench client. No CAN or serial device is opened.

    python3 -B test/test_interop.py

All traffic below is synthetic. Reports are in-memory assertions and never
become entries in the hardware evidence archive.
"""
from collections import Counter
from dataclasses import replace
from pathlib import Path
import socket
import sys
import unittest
from unittest.mock import Mock

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "board"))
import interop


class SyntheticBoard:
    def __init__(self):
        self.peer = None
        self.sent = []
        self.inbox = []
        self.tec = 0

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
                    tx_done_seen=bool(self.sent), rec=0, tec=self.tec)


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
