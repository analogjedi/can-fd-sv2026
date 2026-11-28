window.canfdResults = {
  "utc": "2026-11-28T17:17:16+00:00",
  "fingerprint": "235861e8889eee39cf949e5e74cfd4277c0412d8baca9ab12021c2b9d12e423c",
  "suites": {
    "wire": {
      "status": "Passed",
      "evidence": [
        "PASS: 96 independent Classical/ISO FD wire vectors, TX and RX"
      ],
      "seconds": 0.12
    },
    "parser": {
      "status": "Passed",
      "evidence": [
        "PASS RX parser: 221 bitstream vectors"
      ],
      "seconds": 0.31
    },
    "bench_client": {
      "status": "Passed",
      "evidence": [
        "PASS offline SocketCAN client and synthetic peer checks"
      ],
      "seconds": 0.28
    },
    "ack_window": {
      "status": "Passed",
      "evidence": [
        "PASS: pin-timed ACK, late/overlapping FD ACKs, Classical limits and active error flags"
      ],
      "seconds": 0.23
    },
    "bus": {
      "status": "Passed",
      "evidence": [
        "PASS two-node arbitration/retry, 64-byte BRS, offset clocks, RX overrun and extended remote frame (TXD delay 42 ns)"
      ],
      "seconds": 0.55
    },
    "long_loop": {
      "status": "Passed",
      "evidence": [
        "PASS two-node arbitration/retry, 64-byte BRS, offset clocks, RX overrun and extended remote frame (TXD delay 630 ns)"
      ],
      "seconds": 0.53
    },
    "uncompensated": {
      "status": "Passed",
      "evidence": [
        "PASS uncompensated transmitter detected long loop delay"
      ],
      "seconds": 0.06
    },
    "confinement_fd": {
      "status": "Passed",
      "evidence": [
        "PASS 16 active no-ACK faults and 6 passive no-ACK retries at TEC=128",
        "PASS successful retry, passive bit faults to bus off, 128x11 recovery and new TX",
        "PASS FD=1 external bad CRC suppresses ACK, exact active flag and valid recovery"
      ],
      "seconds": 0.31
    },
    "confinement": {
      "status": "Passed",
      "evidence": [
        "PASS 16 active no-ACK faults and 6 passive no-ACK retries at TEC=128",
        "PASS successful retry, passive bit faults to bus off, 128x11 recovery and new TX",
        "PASS FD=0 external bad CRC suppresses ACK, exact active flag and valid recovery"
      ],
      "seconds": 0.28
    },
    "arbitration": {
      "status": "Passed",
      "evidence": [
        "PASS five matched-ID arbitration cases at RTR/RRS, SRR, IDE and the final extended identifier bit; loser ACK and retry"
      ],
      "seconds": 0.22
    },
    "overload": {
      "status": "Passed",
      "evidence": [
        "PASS: Classical and ISO FD overload at EOF7, intermission 1/2, delimiter 8, chained flags and retry"
      ],
      "seconds": 0.58
    },
    "passive": {
      "status": "Passed",
      "evidence": [
        "PASS RX-driven passive recovery, interrupted passive flags, no-ACK exception and eight-bit TX suspend"
      ],
      "seconds": 0.73
    },
    "edges": {
      "status": "Passed",
      "evidence": [
        "PASS: ACK drive, prolonged flag, arbitration-stuff TEC, third-intermission TX"
      ],
      "seconds": 0.19
    },
    "timing": {
      "status": "Passed",
      "evidence": [
        "PASS bit timing early/late/coincident edges, SJW, sample-to-sample lock, BRS and error return"
      ],
      "seconds": 0.02
    },
    "board": {
      "status": "Passed",
      "evidence": [
        "PASS actual Cmod top, 115200-baud UART and two-node CAN FD in both directions; LEDs and reset TXD release"
      ],
      "seconds": 15.33
    },
    "tdc_cutoff": {
      "status": "Passed",
      "evidence": [
        "PASS: six FD+BRS last-CRC-bit SSP cutoff cases, nominal active flag and ACK"
      ],
      "seconds": 0.13
    },
    "tdc": {
      "status": "Passed",
      "evidence": [
        "PASS: measured TX loop delay, multi-bit SSP, fault alignment and fallback"
      ],
      "seconds": 0.02
    },
    "uart": {
      "status": "Passed",
      "evidence": [
        "PASS Cmod USB UART bridge, image identifier and frame mailbox"
      ],
      "seconds": 0.23
    }
  }
};
