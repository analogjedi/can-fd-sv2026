"""Exercise the serial RX parser against batch-generated bit streams using Icarus.

Run with python3 test/test_rx.py. Requires iverilog and vvp in PATH.
The oracle uses polynomial long division on complete Python integers. It
shares no CRC or framing code with the RTL transmitter or receiver. Reserved-bit
tests exercise the selected implementation profile, including disabled protocol
exception handling. They are directed regression cases, not ISO sign-off.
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
           overlap=False, fault="", *, srr=1, rrs=0, classic_r0=0, other_ack=False):
    # Build the wire header first, so a varied reserved bit is covered by the
    # normal stuffing and CRC calculations. FD descriptors never report RTR.
    request_bit = rrs if fd else remote
    reserved_bit = int(fault == "fd_res") if fd else classic_r0
    if extended:
        header = ([0] + bits(identifier >> 18, 11) + [srr, 1]
                  + bits(identifier & 0x3FFFF, 18) + [request_bit, fd, reserved_bit])
    else:
        header = [0] + bits(identifier, 11) + [request_bit, 0, fd]
        if fd:
            header.append(reserved_bit)

    control = ([brs, esi] if fd else []) + bits(dlc, 4)
    body = header + control + [bit for byte in payload for bit in bits(byte, 8)]
    error_position = -1
    if fault == "fd_res":
        assert fd
        # res is the last logical bit in this header. Count any preceding
        # dynamic stuff bits, even when the identifier forces insertions.
        error_position = len(dynamic_stuff(header, False)[0]) - 1

    if fd:
        stream, stuff_count = dynamic_stuff(body, False)
        modulo_count = stuff_count % 8
        if fault == "gray_count":
            # Encode a different valid Gray number. Its parity and the CRC
            # below both match the count sent, isolating the count mismatch.
            modulo_count = (modulo_count + 1) % 8
        gray = bits(modulo_count ^ (modulo_count >> 1), 3)
        count = gray + [(sum(gray) % 2) ^ (fault == "sbc")]
        width, polynomial = (17, 0x1685B) if len(payload) <= 16 else (21, 0x102899)
        sequence = crc(stream + count, width, polynomial, 1 << (width - 1))
        sequence[-1] ^= fault == "crc"
        for index, bit in enumerate(count + sequence):
            if index % 4 == 0:
                complement = 1 - stream[-1]
                if ((fault == "fixed" and index == 0) or
                        (fault == "later_fixed" and index == 8)):
                    error_position = len(stream)
                    complement ^= 1
                stream.append(complement)
            stream.append(bit)
    else:
        sequence = crc(body, 15, 0x4599, 0)
        sequence[-1] ^= fault == "crc"
        stream, _ = dynamic_stuff(body + sequence, True)

    if fault == "stuff":
        # These tests use identifier zero, which forces a stuff bit at index 5.
        error_position = 5
        stream[5] = stream[4]

    crc_delimiter = len(stream)
    ack_position = crc_delimiter + 1
    expect_ack = fault in ("", "last", "eof", "ack_delimiter")
    stream += [1, int(not (expect_ack or other_ack))] + ([0] if overlap else []) + [1] + [1] * 7
    if fault == "crc_delimiter":
        error_position = crc_delimiter
        stream[error_position] = 0
    elif fault == "ack_delimiter":
        # FD permits two overlapping dominant ACK bits. Corrupt the delimiter
        # AFTER both slots for FD and immediately after the single slot for CC.
        assert bool(overlap) == bool(fd)
        error_position = ack_position + 1 + int(overlap)
        stream[error_position] = 0
    elif fault in ("crc", "sbc", "gray_count"):
        # RX completes a fixed two-bit (CC) or three-bit (FD) delay before
        # reporting the error, irrespective of the observed ACK bus level.
        error_position = crc_delimiter + (3 if fd else 2)
    elif fault == "eof":
        error_position = len(stream) - 2
        stream[error_position] = 0
    elif fault == "last":
        # A receiver accepts a dominant seventh EOF bit.
        stream[-1] = 0

    accept = fault in ("", "last")
    assert accept == (error_position == -1), f"missing error expectation for {fault}"
    flags = (extended << 4) | (fd << 3) | (brs << 2) | (esi << 1) | remote
    packed = int("".join(map(str, stream)), 2)
    return (f"{len(stream)} {packed:x} {identifier:x} {flags:x} {dlc:x} "
            f"{int.from_bytes(payload, 'little'):x} {int(accept)} "
            f"{ack_position if expect_ack else -1} {error_position}")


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

    # FD reserved res high is a form error with exception handling disabled.
    # RRS and SRR acceptance here describes receiver behavior only.
    for extended, identifier in ((False, 0x25A), (True, 0x18DA0123)):
        yield vector(identifier, extended, 1, 1, b"U", fault="fd_res")
        yield vector(identifier, extended, 1, 1, b"U", rrs=1)
    yield vector(0x18DA0123, True, 1, 1, b"U", srr=0)
    yield vector(0x18DA0123, True, 0, 1, b"U", srr=0)
    yield vector(0x18DA0123, True, 0, 1, b"U", classic_r0=1)

    for dlc in (10, 11):
        for fault in ("gray_count", "later_fixed", "crc_delimiter", "ack_delimiter"):
            yield vector(0x348, False, 1, dlc, bytes(range(FD_LENGTHS[dlc])),
                         brs=1, fault=fault, overlap=(fault == "ack_delimiter"))
    # A peer may still drive dominant during the ACK interval of a frame this
    # receiver rejects. The CRC error deadline and local ACK eligibility hold.
    for fd in (0, 1):
        yield vector(0x348, False, fd, 2, b"AB", fault="crc", other_ack=True)
    for fault in ("crc_delimiter", "ack_delimiter"):
        yield vector(0x348, False, 0, 2, b"AB", fault=fault)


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
