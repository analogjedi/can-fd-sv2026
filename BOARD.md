# Cmod S7-25 bench setup

The board design connects the digital CAN controller to an external CAN FD transceiver. The on-board USB UART accepts individual frame requests and reads the RX mailbox. It powers up without a queued transmit request. The controller can acknowledge valid traffic, participate in error handling, and retry a requested transmission.

## Ubuntu build

Use a Vivado installation with Spartan-7 support. Source that installation's `settings64.sh` and start the build from the repository root.

```sh
canfd_board_dir="$PWD/board"
mkdir -p build/canfd-cmod
cd build/canfd-cmod
vivado -mode batch -source "$canfd_board_dir/build.tcl"
```

The script targets **xc7s25csga225-1**, uses one Vivado worker thread, and runs synthesis, place, and route sequentially. It checks the worst constrained setup and hold slacks before writing `cmod_s7_canfd.bit`. The build embeds a random nonzero 32-bit image ID in the Spartan-7 user-access register and records it alongside the bitstream SHA-256 in `routed.json`. Review `timing.rpt`, `check_timing.rpt`, `utilization.rpt`, `route.rpt`, and `drc.rpt`. The CAN and serial interfaces are asynchronous to the FPGA clock. The implementation reports cover the clocked FPGA paths. Bus sampling margin also depends on the transceiver, cable, and peer clock.

In Vivado Hardware Manager, open the Cmod's USB JTAG target, select the XC7S25, and use **Program Device** with the generated bitstream. Programming the volatile FPGA is sufficient for these tests. The 12 MHz oscillator on M9 feeds an MMCM generating 48 MHz for the controller and UART. The default CAN profile is 500 kbit/s nominal and 2 Mbit/s data. [Digilent master XDC](https://github.com/Digilent/digilent-xdc/blob/master/Cmod-S7-25-Master.xdc) · [Cmod S7 reference manual](https://digilent.com/reference/programmable-logic/cmod-s7/reference-manual)

## Wiring

| Board connection | External connection |
|---|---|
| JA1, J2 | Transceiver TXD input |
| JA2, H2 | Transceiver RXD output |
| JA5 or JA11, GND | Transceiver logic ground |
| CANH and CANL at transceiver | CANH and CANL at the independent CAN FD peer |

Use 3.3 V compatible TXD/RXD levels. Power the transceiver from its specified supplies and set its mode pins for normal operation. Use a common bus reference where the modules are non-isolated and terminate the two physical ends of the bench bus with 120 Ω each. Check for termination already fitted on the modules. During FPGA configuration TXD is high impedance. Use a transceiver with a recessive input bias or fit the bias specified for that device. [TI transceiver interface and termination example](https://www.ti.com/lit/ds/symlink/tcan1044v.pdf)

BTN0 resets the core and the UART bridge. The four discrete LEDs, in the order used by Digilent's `led[0:3]` pin mapping, show TX completed since reset, RX frame seen since reset, error or overrun seen since reset, and current bus-off.

## Two-node acceptance test

Use a dedicated two-node bus with the actuator disconnected during the first exchange. Identify the independent controller's interface and the Cmod's serial port. The examples assume a SocketCAN interface `can0` and the Cmod UART `/dev/ttyUSB1`. Verify both identities on the bench. Configure the peer for active ISO CAN FD, 500 kbit/s nominal and 2 Mbit/s data. For a spare Linux CAN FD interface, the following commands start the capture.

```sh
sudo ip link set can0 down
sudo ip link set can0 type can bitrate 500000 sample-point 0.750 dbitrate 2000000 dsample-point 0.750 fd on
sudo ip link set can0 up
ip -details link show can0
candump -x can0
```

Check that the peer reports both 75% sample points or record its actual timing. From the repository root in a second terminal, read status and request a 12-byte FD frame with bit-rate switching.

```sh
python3 board/bench.py /dev/ttyUSB1 status
python3 board/bench.py /dev/ttyUSB1 send 0x321 000102030405060708090a0b --fd --brs
python3 board/bench.py /dev/ttyUSB1 status
```

Expect ID 0x321, FD+BRS, length 12, and matching bytes on the independent peer. `TX request accepted` acknowledges the local mailbox. The peer capture and `tx_done_seen=1` check completion. For the reverse direction, issue one frame on the peer and consume the FPGA mailbox.

```sh
cansend can0 '18DA0012##10102030405060708090A0B0C'
python3 board/bench.py /dev/ttyUSB1 receive
```

Expect extended ID 0x18DA0012, FD+BRS, DLC 9, and payload bytes 01 through 0C. The UART is 115200 baud, 8-N-1, and intended for paced bench traffic. Drain the RX mailbox between test cases. Repeat in both directions with classical frames, FD without BRS, both identifier widths, and the 16/20/64-byte boundaries. Record the bitstream revision, transceiver model, timing report, peer captures, and FPGA status. The two example IDs and payloads are bench data. Use the motor vendor's frame definitions and test limits when integrating the actuator.

## Automated two-node evidence

On the isolated bench described above, program the Cmod with the routed bitstream and configure the physical SocketCAN adapter. Reset the FPGA with BTN0 to clear sticky errors, wait for the bus to settle, and stop other frame generators. Run this command from the repository root with the actual device names and models:

```sh
python3 board/interop.py --tty /dev/ttyUSB1 --iface can0 \
  --peer 'adapter model and serial' --transceiver 'FPGA transceiver model' \
  --bitstream build/canfd-cmod/cmod_s7_canfd.bit \
  --output build/canfd-cmod/physical-results.json
```

The runner sends 28 frames in each direction. Both identifier widths use Classical payload lengths 0 and 8 and FD lengths 0, 8, 12, 16, 20 and 64 with BRS on and off. Each case compares the received ID, format, BRS, length and bytes. The runner records mailbox status, error counters, peer link details, the operator-supplied hardware identities and the bitstream file SHA-256. A mismatch or timeout stops transmission and leaves a partial report. Use a new output filename for another run. With the normal build-directory layout, the runner reads `routed.json` beside the selected bitstream. For a tagged build it checks the file SHA-256, compares the ID reported over UART before the first CAN request, and checks that ID again after each exchange and at completion. A mismatch fails the run. If the routed report was moved, pass `--routed /path/to/routed.json`. With an older image or when the manifest is unavailable, the report records the operator-selected bitstream and any available UART readback.

After a successful Vivado build, `routed.json` sits beside the bitstream. It records the target, Vivado version, checkout, routed slacks, image ID and file digest. In `dashboard.html`, select this JSON and the bench JSON together. For a tagged build, the dashboard requires both a matching bitstream hash and matching FPGA status IDs throughout the run to mark the 56 exchanges as bench tested. Earlier untagged reports retain their operator-identified result. Reports are read locally for the current page view. Preserve both JSON files with the timing and utilization reports for handoff.

## UART interface

The bundled `bench.py` needs Python 3 on Linux or macOS. Run `send --help` for extended identifiers, FD, BRS, and classical remote requests. Payloads use hexadecimal bytes in wire order. Each transaction consists of one 74-byte request and one 74-byte response. Allow only one host command at a time.

| Offset | Request | Response |
|---|---|---|
| 0 | 0xA5 | 0x5A |
| 1 | 0 = status, 1 = send, 2 = receive | 0 = OK, 1 = busy/bus-off, 2 = empty, 3 = invalid, 4 = CRC mismatch |
| 2 | Reserved, zero | Bits 0–6 are bus-off, error-passive, error seen, overrun seen, TX ready, RX pending, TX done seen |
| 3 | Bits 0–3 are IDE, FDF, BRS, RTR | Received flags use the same bits, plus ESI in bit 4 |
| 4 | DLC | Received DLC |
| 5–8 | Identifier, unsigned big-endian | Received identifier |
| 9–72 | Payload, first byte at offset 9, zero pad | Received payload, use only the indicated length |
| 73 | CRC-8 over bytes 1–72 | Same CRC coverage |

Status replies also report TEC in bytes 9–10 (least significant byte first) and REC in byte 11. Bytes 12–15 hold the 32-bit image ID, least significant byte first. Zero means the image has no tag. Run `python3 board/bench.py /dev/ttyUSB1 status` to read the ID without requesting a CAN transmission. [AMD XAPP1232 on user-access register identification](https://docs.amd.com/api/khub/documents/11iI3ZKQ3Er2IVcsrtNzfQ/content)

CRC-8 uses polynomial 0x07, initial value zero, MSB first, and final XOR zero. A partial request expires after 10 ms between bytes. After a host timeout during a send, check the peer capture before retrying. Only a successful receive transaction consumes a pending frame.

The following lightweight test exercises the byte protocol over simulated serial wires, including a 64-byte send, a 64-byte read, busy, empty, invalid fields, and corrupt CRC. It creates no waveforms.

```sh
iverilog -g2012 -s tb_bench_bridge -o /tmp/canfd-bench.vvp board/uart_8n1.sv board/bench_bridge.sv board/tb_bench_bridge.sv
vvp /tmp/canfd-bench.vvp
```
