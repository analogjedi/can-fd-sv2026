"""Run each simulation sequentially and publish the results to the offline dashboard."""
import datetime as dt
import hashlib
import json
from pathlib import Path
import subprocess
import sys
import tempfile
import time

ROOT = Path(__file__).resolve().parents[1]
RTL = sorted((ROOT / "rtl").glob("*.sv"))
BRIDGE = [ROOT / "board" / f for f in ("uart_8n1.sv", "bench_bridge.sv", "tb_bench_bridge.sv")]
SUITES = {
    "wire": ("tb_wire_vectors", RTL, "test/tb_wire_vectors.sv"),
    "parser": "test/test_rx.py",
    "bench_client": "test/test_interop.py",
    "ack_window": ("tb_ack_window", RTL, "test/tb_ack_window.sv"),
    "bus": ("test_bus", RTL, "test/test_bus.sv"),
    "long_loop": ("test_bus", RTL, "test/test_bus.sv"),
    "uncompensated": ("test_bus", RTL, "test/test_bus.sv"),
    "confinement_fd": ("tb_confinement", RTL, "test/tb_confinement.sv"),
    "confinement": ("tb_confinement", RTL, "test/tb_confinement.sv"),
    "arbitration": ("tb_arbitration", RTL, "test/tb_arbitration.sv"),
    "overload": ("tb_overload", RTL, "test/tb_overload.sv"),
    "passive": ("tb_passive", RTL, "test/tb_passive.sv"),
    "edges": ("tb_edges", RTL, "test/tb_edges.sv"),
    "timing": ("tb_canfd_timing", RTL, "test/tb_canfd_timing.sv"),
    "board": ("tb_cmod_end_to_end", RTL + BRIDGE[:2] + [ROOT / "board/cmod_s7_canfd.sv"],
              "test/tb_cmod_end_to_end.sv"),
    "tdc_cutoff": ("tb_tdc_cutoff", RTL, "test/tb_tdc_cutoff.sv"),
    "tdc": ("tb_canfd_tdc", RTL, "test/tb_canfd_tdc.sv"),
    "uart": ("tb_bench_bridge", BRIDGE, None),
}


PARAMETERS = {
    "long_loop": ["-Ptest_bus.DELAY0_NS=630"],
    "uncompensated": ["-Ptest_bus.DELAY0_NS=430", "-Ptest_bus.ENABLE_TDC=0"],
    "confinement_fd": ["-Ptb_confinement.FD=1"],
}


def run_suite(name, suite, directory):
    if isinstance(suite, str):
        commands = [[sys.executable, "-B", ROOT / suite]]
    else:
        top, sources, bench = suite
        out = directory / top
        compile_command = ["iverilog", "-g2012", "-s", top, *PARAMETERS.get(name, []), "-o", out, *sources]
        if bench:
            compile_command.append(ROOT / bench)
        commands = [compile_command, ["vvp", out]]
    start = time.monotonic()
    output = ""
    print(f"Running {name}", flush=True)
    for command in commands:
        result = subprocess.run(command, cwd=ROOT, text=True, capture_output=True, timeout=90)
        output += result.stdout + result.stderr
        if result.returncode:
            print(output, file=sys.stderr)
            return {"status": "Failed", "output": output[-1200:]}
    # Icarus prints the source path at $finish, including names such as
    # tb_passive.sv. Require a result marker from the test itself.
    lines = [line for line in output.splitlines()
             if line == "PASS" or line.startswith(("PASS ", "PASS:"))]
    if name == "bench_client" and "OK" in output.splitlines():
        lines = ["PASS offline SocketCAN client and synthetic peer checks"]
    if not lines:
        raise ValueError(f"{name} ended without a passing check: {output}")
    print("\n".join(lines))
    return {"status": "Passed", "evidence": lines, "seconds": round(time.monotonic()-start, 2)}


def main():
    digest = hashlib.sha256()
    for directory in ("rtl", "board", "test"):
        for path in sorted((ROOT / directory).glob("*")):
            if path.is_file():
                digest.update(path.relative_to(ROOT).as_posix().encode())
                digest.update(path.read_bytes())
    results = {}
    with tempfile.TemporaryDirectory(prefix="canfd-") as temporary:
        for name, suite in SUITES.items():
            try:
                results[name] = run_suite(name, suite, Path(temporary))
            except (OSError, ValueError, subprocess.TimeoutExpired) as error:
                print(error, file=sys.stderr)
                results[name] = {"status": "Failed", "output": str(error)}
    report = {"utc": dt.datetime.now(dt.timezone.utc).isoformat(timespec="seconds"),
              "fingerprint": digest.hexdigest(), "suites": results}
    # Atomic replacement also permits a browser refresh during a test run.
    with tempfile.NamedTemporaryFile(mode="w", dir=ROOT, delete=False) as file:
        file.write("window.canfdResults = " + json.dumps(report, indent=2) + ";\n")
    Path(file.name).replace(ROOT / "test-results.js")
    return int(any(r["status"] != "Passed" for r in results.values()))


if __name__ == "__main__":
    sys.exit(main())
