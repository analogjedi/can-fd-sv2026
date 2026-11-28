"""Exercise the serial RX parser against batch-generated bit streams using Icarus.

Run with python3 test/test_rx.py. Requires iverilog and vvp in PATH.
The oracle uses polynomial long division on complete Python integers. It
shares no CRC or framing code with the RTL transmitter or receiver.
"""
import random
import subprocess
import tempfile
from pathlib import Path

TEST_DIR = Path(__file__).resolve().parent
RTL_DIR = TEST_DIR.parent / "rtl"
FD_LENGTHS = (*range(9), 12, 16, 20, 24, 32, 48, 64)


def bits(value, width):
    return [(value >> bit) & 1 for bit in reversed(range(width))]


def crc(message_bits, width, polynomial, initial):
    message = int("".join(map(str, message_bits)), 2)
    dividend = (message << width) ^ (initial << len(message_bits))
    divisor = (1 << width) | polynomial
    while dividend.bit_length() >= divisor.bit_length():
        dividend ^= divisor << (dividend.bit_length() - divisor.bit_length())
    return bits(dividend, width)


def dynamic_stuff(message, include_final):
    stream = []
    inserted = 0
    for bit in message:
        if len(stream) >= 5 and len(set(stream[-5:])) == 1:
            stream.append(1 - stream[-1])
            inserted += 1
        stream.append(bit)
    if include_final and len(set(stream[-5:])) == 1:
        stream.append(1 - stream[-1])
        inserted += 1
    return stream, inserted


def vector(identifier, extended, fd, dlc, payload, brs=0, esi=0, remote=0,
           overlap=False, fault=""):
    if extended:
        header = ([0] + bits(identifier >> 18, 11) + [1, 1]
                  + bits(identifier & 0x3FFFF, 18) + [remote, fd, 0])
    else:
        header = [0] + bits(identifier, 11) + [remote, 0, fd]
        if fd:
            header += [0]

    control = ([brs, esi] if fd else []) + bits(dlc, 4)
    body = header + control + [bit for byte in payload for bit in bits(byte, 8)]

    if fd:
        stream, stuff_count = dynamic_stuff(body, False)
        modulo_count = stuff_count % 8
        gray = bits(modulo_count ^ (modulo_count >> 1), 3)
        count = gray + [(sum(gray) % 2) ^ (fault == "sbc")]
        width, polynomial = (17, 0x1685B) if len(payload) <= 16 else (21, 0x102899)
        sequence = crc(stream + count, width, polynomial, 1 << (width - 1))
        sequence[-1] ^= fault == "crc"
        for index, bit in enumerate(count + sequence):
            if index % 4 == 0:
                complement = 1 - stream[-1]
                stream.append(complement ^ (fault == "fixed" and index == 0))
            stream.append(bit)
    else:
        sequence = crc(body, 15, 0x4599, 0)
        sequence[-1] ^= fault == "crc"
        stream, _ = dynamic_stuff(body + sequence, True)

    if fault == "stuff":
        # These tests use identifier zero, which forces a stuff bit at index 5.
        stream[5] = stream[4]
    ack_position = len(stream) + 1
    stream += [1, 0] + ([0] if overlap else []) + [1] + [1] * 7
    if fault == "eof":
        stream[-2] = 0
    if fault == "last":
        # A receiver accepts a dominant seventh EOF bit.
        stream[-1] = 0

    accept = fault in ("", "last")
    expect_ack = accept or fault == "eof"
    defer_error = fault in ("crc", "sbc")
    flags = (extended << 4) | (fd << 3) | (brs << 2) | (esi << 1) | remote
    packed = int("".join(map(str, stream)), 2)
    return (f"{len(stream)} {packed:x} {identifier:x} {flags:x} {dlc:x} "
            f"{int.from_bytes(payload, 'little'):x} {int(accept)} "
            f"{ack_position if expect_ack else -1} {int(defer_error)}")


def cases():
    rng = random.Random(1991)
    for fd in range(2):
        for extended in range(2):
            for dlc in range(16):
                for pattern in (None, 255, 0):
                    remote = rng.randrange(2) if not fd else 0
                    length = FD_LENGTHS[dlc] if fd else min(dlc, 8)
                    payload = bytes((rng.randrange(256) if pattern is None else pattern)
                                    for _ in range(length if not remote else 0))
                    yield vector(
                        rng.getrandbits(29 if extended else 11),
                        extended, fd, dlc, payload, rng.randrange(2) * fd,
                        rng.randrange(2) * fd, remote, overlap=fd and dlc == 1)
    for fault in ("stuff", "fixed", "sbc", "crc", "eof", "last"):
        yield vector(0, 0, 1, 15, bytes(range(64)), fault=fault)
    for fault in ("stuff", "crc", "eof", "last"):
        yield vector(0, 0, 0, 8, bytes(range(8)), fault=fault)


def main():
    with tempfile.TemporaryDirectory(prefix="canfd_rx_") as temp:
        work = Path(temp)
        vectors = list(cases())
        (work / "vectors.txt").write_text("\n".join(vectors) + "\n")
        subprocess.run(["iverilog", "-g2012", "-Wall", "-s", "test_rx",
                        "-o", "sim", str(RTL_DIR / "canfd_rx.sv"),
                        str(TEST_DIR / "test_rx.sv")], cwd=work, check=True)
        subprocess.run(["vvp", "sim", f"+cases={len(vectors)}"], cwd=work, check=True)


if __name__ == "__main__":
    main()
