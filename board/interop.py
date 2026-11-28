#!/usr/bin/env python3
"""Exchange bench data frames on an isolated Cmod + physical SocketCAN peer bus."""
import argparse
import hashlib
import json
import re
import socket
import struct
import subprocess
import sys
import termios
import time
from dataclasses import dataclass
from datetime import datetime, timezone
from pathlib import Path
from types import SimpleNamespace

import bench


EFF = 0x80000000
RTR = 0x40000000
ERR = 0x20000000
BRS, ESI, FDF = 1, 2, 4
CC = struct.Struct("=IB3x8s")
FD = struct.Struct("=IBB2x64s")
TIMEOUT = 1.0
QUIET = 0.025


@dataclass(frozen=True)
class Frame:
    identifier: int
    extended: bool
    fd: bool
    brs: bool
    data: bytes

    def __post_init__(self):
        if not 0 <= self.identifier < (1 << (29 if self.extended else 11)):
            raise ValueError("invalid identifier")
        if len(self.data) not in bench.LENGTHS or (not self.fd and (self.brs or len(self.data) > 8)):
            raise ValueError("invalid frame length or BRS")


def encode_frame(frame):
    identifier = frame.identifier | (EFF if frame.extended else 0)
    if frame.fd:
        return FD.pack(identifier, len(frame.data), FDF | int(frame.brs), frame.data)
    return CC.pack(identifier, len(frame.data), frame.data)


def decode_frame(packet):
    if len(packet) == FD.size:
        identifier, length, flags, data = FD.unpack(packet)
        if flags & ~(BRS | FDF):
            raise ValueError(f"unexpected FD flags 0x{flags:02x} (including passive ESI)")
        is_fd = True
    elif len(packet) == CC.size:
        identifier, length, data = CC.unpack(packet)
        if packet[7] > 8:  # Linux can_frame.len8_dlc (when supported)
            raise ValueError("unexpected raw classical DLC greater than 8")
        flags, is_fd = 0, False
    else:
        raise ValueError(f"unexpected SocketCAN packet size {len(packet)}")
    if identifier & (RTR | ERR) or length > len(data):
        raise ValueError(f"unexpected CAN control/error frame or invalid length: 0x{identifier:x}, {length}")
    return Frame(identifier & ~EFF, bool(identifier & EFF), is_fd, bool(flags & BRS), data[:length])


def cases():
    frames = []
    for extended in (False, True):
        profiles = [(False, False, n) for n in (0, 8)]
        profiles.extend((True, brs, n) for brs in (False, True) for n in (0, 8, 12, 16, 20, 64))
        for fd, brs, length in profiles:
            seq = len(frames)
            identifier = (0x135A0000 if extended else 0x520) + seq
            data = bytes((seq * 31 + i * 19) & 255 for i in range(length))
            frames.append(Frame(identifier, extended, fd, brs, data))
    return frames


def record(frame):
    return dict(identifier=frame.identifier, extended=frame.extended, fd=frame.fd,
                brs=frame.brs, data_hex=frame.data.hex())


class Board:
    def __init__(self, fd):
        self.fd = fd

    def request(self, command, **args):
        return bench.exchange(self.fd, bench.make_request(SimpleNamespace(command=command, **args)))

    def status(self):
        reply = self.request("status")
        names = ("bus_off", "error_passive", "error_seen", "rx_overrun", "tx_ready", "rx_pending", "tx_done_seen")
        status = {name: bool(reply[2] & (1 << bit)) for bit, name in enumerate(names)}
        status.update(tec=int.from_bytes(reply[9:11], "little"), rec=reply[11], image_id=bench.status_image_id(reply))
        return status

    def send(self, frame):
        self.request("send", id=frame.identifier, extended=frame.extended, fd=frame.fd,
                     brs=frame.brs, hex_data=frame.data.hex(), remote_dlc=None)

    def receive(self):
        reply = self.request("receive")
        flags, dlc = reply[3:5]
        if flags & ~7 or dlc >= len(bench.LENGTHS) or (not flags & 2 and dlc > 8):
            raise ValueError(f"unexpected RX mailbox flags/DLC: {flags:#x}/{dlc}")
        length = bench.LENGTHS[dlc]
        return Frame(int.from_bytes(reply[5:9], "big"), bool(flags & 1), bool(flags & 2),
                     bool(flags & 4), bytes(reply[9:9 + length]))


class Peer:
    def __init__(self, sock):
        self.sock = sock

    def send(self, frame):
        packet = encode_frame(frame)
        self.sock.settimeout(TIMEOUT)
        if self.sock.send(packet) != len(packet):
            raise OSError("incomplete CAN packet write")

    def receive(self, timeout):
        self.sock.settimeout(timeout)
        packet, _, flags, _ = self.sock.recvmsg(FD.size)
        if flags & (socket.MSG_DONTROUTE | getattr(socket, "MSG_CONFIRM", 0x800) | socket.MSG_TRUNC):
            raise RuntimeError("unexpected local echo or truncated packet on the bench interface")
        return decode_frame(packet)

    def expect_quiet(self, timeout):
        try:
            frame = self.receive(timeout)
        except (socket.timeout, TimeoutError):
            return
        raise RuntimeError(f"unexpected extra bus frame: {record(frame)}")


def open_peer(iface):
    sock = socket.socket(socket.AF_CAN, socket.SOCK_RAW, socket.CAN_RAW)
    try:
        sock.setsockopt(socket.SOL_CAN_RAW, socket.CAN_RAW_FD_FRAMES, 1)
        sock.setsockopt(socket.SOL_CAN_RAW, socket.CAN_RAW_LOOPBACK, 0)
        sock.setsockopt(socket.SOL_CAN_RAW, socket.CAN_RAW_RECV_OWN_MSGS, 0)
        # linux/can/raw.h uses option 2 for the CAN error mask. CPython does
        # not expose this constant on all supported Ubuntu Python builds.
        sock.setsockopt(socket.SOL_CAN_RAW, 2, struct.pack("=I", 0x1fffffff))
        sock.bind((iface,))
    except BaseException:
        sock.close()
        raise
    return sock


def read_link(iface):
    # A real adapter has a kernel device parent. vcan/vxcan interfaces do not.
    socket.if_nametoindex(iface)
    device = Path("/sys/class/net") / iface / "device"
    if not device.is_dir():
        raise RuntimeError(f"{iface} has no physical device parent in sysfs")
    result = subprocess.run(["ip", "-j", "-details", "-statistics", "link", "show", "dev", iface],
                            capture_output=True, text=True, check=True, timeout=5)
    link, = json.loads(result.stdout)
    return link


def validate_link(link):
    info = link.get("linkinfo", {})
    cfg = info.get("info_data", {})
    modes = set(cfg.get("ctrlmode", []))
    if info.get("info_kind") != "can" or "UP" not in link.get("flags", []) or link.get("mtu") != FD.size:
        raise RuntimeError("peer requires an active physical CAN FD interface with MTU 72")
    if "FD" not in modes or modes & {"LOOPBACK", "LISTEN-ONLY", "FD-NON-ISO", "PRESUME-ACK", "RESTRICTED"}:
        raise RuntimeError(f"unsupported peer control modes: {sorted(modes)}")
    if cfg.get("state") != "ERROR-ACTIVE" or any(cfg.get("berr_counter", {}).values()):
        raise RuntimeError("peer is not error-active with clean reported error counters")
    for name, target in (("bittiming", 500000), ("data_bittiming", 2000000)):
        timing = cfg.get(name, {})
        bitrate = timing.get("bitrate", cfg.get(name + "_bitrate"))
        if bitrate != target:
            raise RuntimeError(f"{name} bitrate {bitrate}, expected {target}")


def check_status(status):
    if any(status[name] for name in ("tec", "rec", "bus_off", "error_passive", "error_seen", "rx_overrun")):
        raise RuntimeError(f"FPGA reports a bus error or RX overrun: {status}")


def check_idle(status):
    check_status(status)
    if not status["tx_ready"] or status["rx_pending"]:
        raise RuntimeError(f"FPGA mailbox was not idle: {status}")


def wait_mailbox(board):
    deadline = time.monotonic() + TIMEOUT
    while time.monotonic() < deadline:
        status = board.status()
        check_status(status)
        if status["rx_pending"]:
            return
        time.sleep(0.005)
    raise TimeoutError("FPGA RX mailbox remained empty")


def routed_image_id(path, bitstream_sha256):
    route = json.loads(path.read_text(encoding="utf8"))
    if (not isinstance(route, dict) or route.get("schema") != "canfd-route-v1" or
            route.get("part") != "xc7s25csga225-1"):
        raise ValueError(f"Invalid Cmod S7 routed report: {path}")
    if route.get("bitstream_sha256") != bitstream_sha256:
        raise ValueError("The bitstream file and routed report have different SHA-256 hashes")
    if "image_id" not in route:  # Earlier builds have only the bitstream digest.
        return None
    tag = route["image_id"]
    if not isinstance(tag, str) or not re.fullmatch(r"[0-9a-f]{8}", tag) or tag == "00000000":
        raise ValueError(f"Invalid FPGA image ID in {path}")
    return tag


def check_image_id(status, expected):
    observed = status.get("image_id")
    if observed != expected:
        raise RuntimeError(f"FPGA STATUS image ID {observed!r} differs from expected {expected!r}")


def exercise(board, peer, report, checkpoint=None, expected_image_id=None):
    report["status_before"] = board.status()
    check_idle(report["status_before"])
    # Older images return zero in these reserved STATUS bytes. Without a
    # tagged manifest we can still detect a change of image during the run.
    live_id = report["status_before"].get("image_id")
    check_image_id(report["status_before"], expected_image_id or live_id)
    peer.expect_quiet(QUIET)
    for frame in cases():
        for direction in ("fpga_to_peer", "peer_to_fpga"):
            row = dict(direction=direction, expected=record(frame), passed=False)
            report["checks"].append(row)
            if direction == "fpga_to_peer":
                board.send(frame)
                observed = peer.receive(TIMEOUT)
            else:
                peer.send(frame)
                wait_mailbox(board)
                observed = board.receive()
            row["observed"] = record(observed)
            if frame != observed:
                raise RuntimeError(f"{direction} frame mismatch: {row}")
            peer.expect_quiet(QUIET)
            row["status"] = board.status()
            check_idle(row["status"])
            check_image_id(row["status"], live_id)
            if direction == "fpga_to_peer" and not row["status"]["tx_done_seen"]:
                raise RuntimeError("FPGA TX completion was not observed")
            row["passed"] = True
            if checkpoint:
                checkpoint()
    report["status_after"] = board.status()
    check_idle(report["status_after"])
    check_image_id(report["status_after"], live_id)


def check_link_deltas(before, after):
    for direction in ("rx", "tx"):
        old_stats = before.get("stats64", before.get("stats", {})).get(direction, {})
        new_stats = after.get("stats64", after.get("stats", {})).get(direction, {})
        if "packets" in old_stats and "packets" in new_stats:
            packets = new_stats["packets"] - old_stats["packets"]
            if packets != len(cases()):
                raise RuntimeError(f"peer {direction} reported {packets} packets, expected {len(cases())}")
        for key in ("errors", "dropped"):
            old, new = old_stats.get(key), new_stats.get(key)
            if old != new:
                raise RuntimeError(f"peer {direction} {key} changed from {old} to {new}")

    old_xstats = before.get("linkinfo", {}).get("info_xstats", {})
    new_xstats = after.get("linkinfo", {}).get("info_xstats", {})
    for key in ("restarts", "bus_error", "arbitration_lost", "error_warning", "error_passive", "bus_off"):
        old, new = old_xstats.get(key), new_xstats.get(key)
        if old != new:
            raise RuntimeError(f"peer CAN {key} changed from {old} to {new}")


def utc():
    return datetime.now(timezone.utc).isoformat(timespec="seconds")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    for name, help_text in (("tty", "Cmod USB UART device"), ("iface", "physical SocketCAN peer"),
                            ("peer", "peer controller/adapter model and serial"), ("transceiver", "FPGA transceiver model")):
        parser.add_argument("--" + name, required=True, help=help_text)
    parser.add_argument("--bitstream", required=True, type=Path, help="file the operator programmed into the Cmod")
    parser.add_argument("--routed", type=Path, help="Vivado routed.json, defaults to the file beside the bitstream")
    parser.add_argument("--output", required=True, type=Path, help="new JSON evidence file")
    args = parser.parse_args()
    report = dict(schema="canfd-interop-v1", result="running", started_utc=utc(),
                  tty=args.tty, iface=args.iface, peer=args.peer, transceiver=args.transceiver,
                  bitstream=dict(path=str(args.bitstream.resolve()), identity_source="operator-supplied file"), checks=[])
    with args.output.open("x", encoding="utf8") as output:
        def save():
            output.seek(0)
            json.dump(report, output, indent=2)
            output.write("\n")
            output.truncate()
            output.flush()

        save()
        try:
            if sys.platform != "linux":
                raise RuntimeError("physical SocketCAN acceptance requires Linux")
            digest = hashlib.sha256()
            with args.bitstream.open("rb") as source:
                for chunk in iter(lambda: source.read(65536), b""):
                    digest.update(chunk)
            if not args.bitstream.stat().st_size:
                raise ValueError("empty bitstream file")
            report["bitstream"]["sha256"] = digest.hexdigest()
            expected_id = None
            manifest = args.routed if args.routed is not None else args.bitstream.with_name("routed.json")
            if args.routed is not None or manifest.exists():
                expected_id = routed_image_id(manifest, digest.hexdigest())
                report["bitstream"]["routed_report"] = str(manifest.resolve())
                report["bitstream"]["route_image_id"] = expected_id
            report["link_before"] = read_link(args.iface)
            validate_link(report["link_before"])
            with open_peer(args.iface) as sock, bench.port(args.tty) as serial:
                board = Board(serial)
                try:
                    exercise(board, Peer(sock), report, save, expected_image_id=expected_id)
                    if expected_id is not None:
                        report["bitstream"]["identity_source"] = "routed SHA-256 and FPGA UART image ID"
                except (OSError, ValueError, RuntimeError, termios.error, KeyboardInterrupt):
                    # Read-only final snapshot also records the TEC/REC of a failed test.
                    try:
                        report["status_after"] = board.status()
                    except (OSError, ValueError, termios.error) as snapshot_error:
                        report["status_read_error"] = str(snapshot_error)
                    raise
            report["link_after"] = read_link(args.iface)
            validate_link(report["link_after"])
            check_link_deltas(report["link_before"], report["link_after"])
            report["result"] = "pass"
        except (OSError, ValueError, RuntimeError, termios.error, subprocess.SubprocessError, KeyboardInterrupt) as error:
            report["result"] = "fail"
            report["error"] = str(error) or type(error).__name__
        finally:
            report["finished_utc"] = utc()
            save()
    print(f"{report['result'].upper()} {sum(row['passed'] for row in report['checks'])} / 56 frame exchanges; {args.output}")
    if "error" in report:
        print(report["error"], file=sys.stderr)
    return int(report["result"] != "pass")


if __name__ == "__main__":
    sys.exit(main())
