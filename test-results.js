window.canfdResults = {
  "utc": "2026-11-28T16:20:44+00:00",
  "fingerprint": "78b7b540762d30d019acdcfc5d1ee079df481d46710a56fffb77a6f5af1a57df",
  "suites": {
    "wire": {
      "status": "Passed",
      "evidence": [
        "PASS: 96 independent Classical/ISO FD wire vectors, TX and RX"
      ],
      "seconds": 0.11
    },
    "parser": {
      "status": "Passed",
      "evidence": [
        "PASS RX parser: 202 bitstream vectors"
      ],
      "seconds": 0.19
    },
    "bench_client": {
      "status": "Passed",
      "evidence": [
        "PASS offline SocketCAN client and synthetic peer checks"
      ],
      "seconds": 0.08
    },
    "ack_window": {
      "status": "Passed",
      "evidence": [
        "PASS: pin-timed ACK, late/overlapping FD ACKs, Classical limits and active error flags"
      ],
      "seconds": 0.22
    },
    "bus": {
      "status": "Passed",
      "evidence": [
        "PASS two-node arbitration/retry, 64-byte BRS, offset clocks, RX overrun and extended remote frame (TXD delay 42 ns)"
      ],
      "seconds": 0.5
    },
    "long_loop": {
      "status": "Passed",
      "evidence": [
        "PASS two-node arbitration/retry, 64-byte BRS, offset clocks, RX overrun and extended remote frame (TXD delay 630 ns)"
      ],
      "seconds": 0.51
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
      "seconds": 0.32
    },
    "confinement": {
      "status": "Passed",
      "evidence": [
        "PASS 16 active no-ACK faults and 6 passive no-ACK retries at TEC=128",
        "PASS successful retry, passive bit faults to bus off, 128x11 recovery and new TX",
        "PASS FD=0 external bad CRC suppresses ACK, exact active flag and valid recovery"
      ],
      "seconds": 0.29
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
      "seconds": 9.77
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
        "PASS Cmod USB UART bridge and frame mailbox"
      ],
      "seconds": 0.21
    }
  }
};
