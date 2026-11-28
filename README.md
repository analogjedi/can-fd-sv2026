# SystemVerilog CAN FD controller for the Cmod S7

An original single-clock RTL controller for Classical CAN and ISO CAN FD, with a Cmod S7-25 Rev B board top and an onboard USB UART interface for bench frames. The [offline progress dashboard](dashboard.html) shows which protocol behaviors have passing tests and what still needs review against ISO 11898-1. The [specification references](SPEC_REFERENCES.md) identify the design target, conformance test plan and sources behind the simulations. See the [board guide](BOARD.md) for implementation, wiring and interoperability checks.

## Ubuntu handoff

1. From the Ubuntu development directory, run `git clone git@github.com:analogjedi/can-fd-sv2026.git CAN_FD` and open `CAN_FD` in Codex. Use the same commit that produced the Mac handoff. Run `git rev-parse HEAD` and record the Vivado version with the implementation results.
2. Run `make test` with Python 3, Icarus Verilog and vvp on PATH. Each simulation runs sequentially, uses a temporary directory and has a timeout. The runner refreshes `test-results.js`. Open `dashboard.html` directly in a browser and refresh after each milestone.
3. Follow [BOARD.md](BOARD.md) to run `board/build.tcl` in Vivado with Spartan-7 device support. Inspect utilization, clock constraints, setup/hold slack, DRC and route status. Fix and retest any implementation failures. The primitive models in the simulation suite serve only the digital integration check.
4. Record the routed build results in the dashboard with the tested Git revision. With an external FD transceiver and independent, active CAN FD controller attached, run the two-node acceptance sequence in BOARD.md at 500 kbit/s nominal and 2 Mbit/s data. Run the automated 56-exchange test in BOARD.md and retain its per-frame observations and error counters.
5. Select the resulting routed and physical JSON reports together in the dashboard to review the tested bitstream. The build records a 32-bit ID that the bench runner reads from the configured FPGA over UART. Update the milestone history with the hardware revision and bench findings. Motor commands require the selected drive's identifier, payload format, units, enable and stop behavior. The supplied host tool sends an individual user-selected frame. There are no assigned motion commands.

## Core integration

Instantiate `canfd_core` from [rtl](rtl). The transceiver interface is active-low dominant TXD/RXD. RXD crosses a two-register synchronizer. The FPGA registers TXD. Assert synchronous active-high `rst` for at least one controller clock. After reset the controller observes bus integration before transmitting.

| Interface | Behavior |
|---|---|
| `tx_valid`, `tx_ready` | Capture one descriptor on a rising clock edge when both are high. The descriptor remains pending through arbitration loss and automatic retry. `tx_done` pulses on acknowledged frame completion. Reset or bus-off discards pending work. |
| `rx_valid`, `rx_ready` | One receive mailbox. ID, flags, DLC and data stay stable until accepted. A new valid frame arriving at a full mailbox is acknowledged on the wire and causes a one-clock `rx_overrun` pulse. |
| IDs and flags | IDs are right-justified. `ide` selects 11/29 bits. `fdf` selects Classical/FD. `brs` requests a data-rate switch for FD. `rtr` is a Classical remote request. FD ESI comes from local error state and is reported on receive. |
| Data | Byte 0 uses bits [7:0]. DLC is the four-bit wire code. For FD, codes 9–15 mean 12, 16, 20, 24, 32, 48 and 64 bytes. Classical data is limited to 8 bytes. |
| Diagnostics | TEC, REC, error-passive and bus-off are level outputs. `error_event` indicates a frame protocol error. After bus-off this profile automatically reintegrates after observing 128 groups of 11 recessive bits. |
| Timing | Parameters specify controller-clock counts. Bit rate = clock frequency / (PRE + POST). Sample point = PRE / (PRE + POST). Defaults at 48 MHz are nominal 72+24 and data 18+6, each at 75%. SJW defaults to 8 and 2 clocks. Use positive segment lengths with POST at least two clocks and SJW at most the smaller segment. Rebuild to change the timing profile. |
| Transmitter delay compensation | Enabled by default. Measures local loop delay at the FD FDF/res edge. The secondary sampling offset is DATA_PRE clocks. This implementation measures up to 63 clocks and uses primary sampling if it cannot calibrate. Verify actual TXD-to-RXD timing with the chosen PHY. |

## Design and verification scope

[Transmit](rtl/canfd_tx.sv) and [receive](rtl/canfd_rx.sv) independently process the serial bitstream. RX follows arbitration while TX is active, which allows a losing transmitter to finish receiving and ACK the winning frame. [Bit timing](rtl/canfd_timing.sv) changes rate at the sample points of BRS and CRC delimiter. [Delay compensation](rtl/canfd_tdc.sv) monitors the returning transmit data. [The node controller](rtl/canfd_core.sv) handles bus access, error flags, counters, recovery and host transfers.

The design targets the Classical plus ISO FD option in [ISO 11898-1:2024](https://www.iso.org/standard/86384.html). This bench configuration uses elaboration-time timing, one mailbox per direction and protocol-exception handling disabled. It accepts both identifier widths and all legal FD payload sizes. The regression includes independent serialized-frame fixtures, a separately written receiver oracle, physical-bit error injections, and a simulation of the board UART talking to the actual board top. The second simulated node uses the same RTL. Independent physical interoperability and [ISO 16845-1 conformance](https://www.iso.org/standard/59166.html) require separate evidence. The dashboard tracks engineering requirements and test outcomes, and gives no ISO clause coverage percentage.

Bosch describes its [CAN FD protocol license](https://www.bosch-semiconductors.com/products/ip-modules/can-ip-modules/can-ip-overview/canprotocllicense.html) as applicable to self-developed controllers. The reference vector source is identified in [the wire-vector test](test/tb_wire_vectors.sv).
