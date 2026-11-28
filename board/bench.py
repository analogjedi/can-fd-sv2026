#!/usr/bin/env python3
"""Cmod S7 USB UART bench client, Linux/macOS, Python standard library."""
import argparse
import contextlib
import os
import select
import sys
import termios
import time
import tty

LENGTHS = (0, 1, 2, 3, 4, 5, 6, 7, 8, 12, 16, 20, 24, 32, 48, 64)
RESULTS = ("ok", "busy or bus off", "RX mailbox empty", "invalid request", "request CRC mismatch")


def crc8(data):
    crc = 0
    for byte in data:
        crc ^= byte
        for _ in range(8):
            crc = ((crc << 1) ^ (0x07 if crc & 128 else 0)) & 255
    return crc


def status_image_id(reply):
    value = int.from_bytes(reply[12:16], "little")
    return f"{value:08x}" if value else None


def make_request(args):
    body = bytearray(72)
    if args.command == "send":
        data = bytes.fromhex(args.hex_data)
        length = args.remote_dlc if args.remote_dlc is not None else len(data)
        if length not in LENGTHS or (not args.fd and length > 8):
            raise ValueError("invalid payload length for selected CAN frame format")
        if args.brs and not args.fd:
            raise ValueError("--brs requires --fd")
        if args.remote_dlc is not None and (args.fd or data):
            raise ValueError("remote requests require a classical frame and empty payload")
        if not 0 <= args.id < 1 << (29 if args.extended else 11):
            raise ValueError("identifier out of range")
        flags = args.extended | (args.fd << 1) | (args.brs << 2) | ((args.remote_dlc is not None) << 3)
        body[0] = 1
        body[2:8] = bytes([flags, LENGTHS.index(length)]) + args.id.to_bytes(4, "big")
        body[8:8 + len(data)] = data
    elif args.command == "receive":
        body[0] = 2
    return bytes([0xA5]) + body + bytes([crc8(body)])


@contextlib.contextmanager
def port(path):
    fd = os.open(path, os.O_RDWR | os.O_NOCTTY | os.O_NONBLOCK)
    try:
        original = termios.tcgetattr(fd)
        try:
            tty.setraw(fd, termios.TCSANOW)
            config = termios.tcgetattr(fd)
            config[2] = termios.CLOCAL | termios.CREAD | termios.CS8
            config[4] = config[5] = termios.B115200
            termios.tcsetattr(fd, termios.TCSANOW, config)
            termios.tcflush(fd, termios.TCIFLUSH)
            yield fd
        finally:
            termios.tcsetattr(fd, termios.TCSANOW, original)
    finally:
        os.close(fd)


def exchange(fd, request):
    deadline = time.monotonic() + 2
    pending = memoryview(request)
    while pending:
        if not select.select([], [fd], [], max(0, deadline - time.monotonic()))[1]:
            raise TimeoutError("UART write timed out")
        pending = pending[os.write(fd, pending):]
    reply = bytearray()
    while len(reply) < 74:
        if not select.select([fd], [], [], max(0, deadline - time.monotonic()))[0]:
            raise TimeoutError("UART reply timed out")
        chunk = os.read(fd, 74 - len(reply))
        if not chunk:
            raise OSError("UART disconnected")
        reply.extend(chunk)
    if reply[0] != 0x5A or crc8(reply[1:-1]) != reply[-1]:
        raise ValueError("damaged UART reply")
    if reply[1] != 0:
        raise ValueError(RESULTS[reply[1]] if reply[1] < len(RESULTS) else "unknown result")
    return reply


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("port", help="Cmod UART, e.g. /dev/ttyUSB1")
    cmds = parser.add_subparsers(dest="command", required=True)
    cmds.add_parser("status")
    cmds.add_parser("receive")
    send = cmds.add_parser("send")
    send.add_argument("id", type=lambda n: int(n, 0))
    send.add_argument("hex_data", nargs="?", default="")
    send.add_argument("--extended", action="store_true")
    send.add_argument("--fd", action="store_true")
    send.add_argument("--brs", action="store_true")
    send.add_argument("--remote-dlc", type=int, default=None)
    args = parser.parse_args()
    request = make_request(args)
    with port(args.port) as fd:
        reply = exchange(fd, request)
    if args.command == "receive":
        flags, dlc = reply[3:5]
        count = 0 if flags & 8 else (LENGTHS[dlc] if flags & 2 else min(dlc, 8))
        fields = ("extended", "FD", "BRS", "RTR", "ESI")
        fmt = " ".join(name for i, name in enumerate(fields) if flags & (1 << i))
        print(f"ID 0x{int.from_bytes(reply[5:9], 'big'):X}  DLC {dlc}  {fmt}  DATA {reply[9:9+count].hex(' ')}")
    elif args.command == "send":
        print("TX request accepted")
    else:
        fields = ("bus_off", "error_passive", "error_seen", "rx_overrun", "tx_ready", "rx_pending", "tx_done_seen")
        flags = " ".join(f"{name}={(reply[2] >> i) & 1}" for i, name in enumerate(fields))
        image_id = status_image_id(reply) or "unavailable"
        print(f"{flags} TEC={int.from_bytes(reply[9:11], 'little')} REC={reply[11]} image_id={image_id}")


if __name__ == "__main__":
    try:
        main()
    except (ValueError, OSError, termios.error) as exc:
        sys.exit(str(exc))
