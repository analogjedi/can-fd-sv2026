// Imported reports apply to this page view and the identified bitstream.
// Simulated fixtures always remain separate from Ubuntu hardware evidence.
const hexDigest = value => typeof value === "string" && /^[a-f0-9]{64}$/.test(value);
const routeRow = records.find(row => row.requirement === "FPGA timing and fit");
const peerRow = records.find(row => row.requirement === "Physical CAN FD interoperability");
const defaultRoute = routeRow.note;
const defaultPeer = peerRow.note;

function imageReadbackIssue(imageId, bench) {
  const snapshots = [["initial status", bench.status_before],
    ...bench.checks.map((row, index) => ["exchange " + (index + 1), row?.status]),
    ["final status", bench.status_after]];
  let missingAt;
  for (const [where, status] of snapshots) {
    if (status?.image_id == null) {
      if (bench.result === "pass" || (bench.result === "fail" && where === "initial status"))
        missingAt ??= where;
    } else if (status.image_id !== imageId) {
      return "UART image ID mismatch at " + where + ". The FPGA reported " + status.image_id +
        " and the routed image ID is " + imageId + ".";
    }
  }
  if (missingAt) return "Missing UART image ID at " + missingAt + ". The routed image ID is " + imageId +
    ". Older bench reports may omit this readback.";
  return "";
}

function summarizeHardware(route, bench) {
  const details = [];
  byId("hardware").className = "";
  routeRow.stage = peerRow.stage = "Pending";
  routeRow.note = defaultRoute;
  peerRow.note = defaultPeer;
  if (route) {
    if (route.part !== "xc7s25csga225-1" || !hexDigest(route.bitstream_sha256) ||
        ![route.setup_slack_ns, route.hold_slack_ns].every(v => Number.isFinite(v) && v >= 0)) {
      throw new Error("Invalid Cmod S7 routed timing record");
    }
    if (Object.hasOwn(route, "image_id") && (typeof route.image_id !== "string" ||
        !/^[a-f0-9]{8}$/.test(route.image_id) || route.image_id === "00000000"))
      throw new Error("Invalid image ID in Cmod S7 routed timing record");
    routeRow.stage = "Routed";
    routeRow.note = "Routed setup slack " + route.setup_slack_ns + " ns, hold slack " +
      route.hold_slack_ns + " ns. Inspect utilization, constraints and DRC in the Vivado reports.";
    details.push("Vivado " + route.vivado + " · " + route.finished_utc + " · checkout " +
      route.checkout + " (" + route.source_state + ") · bitstream " + route.bitstream_sha256 +
      (route.image_id ? " · routed image ID " + route.image_id : ""));
  }
  if (bench) {
    if (!["running", "fail", "pass"].includes(bench.result) || !Array.isArray(bench.checks))
      throw new Error("Invalid two-node bench report");
    const completed = bench.checks.filter(check => check.passed === true).length;
    details.push("Bench " + bench.result + " · " + completed + "/56 exchanges · " +
      bench.peer + " · " + bench.transceiver);
    if (bench.result === "fail") details.push("Bench failure. " + (bench.error || "See failure in bench report."));
    let issue = "";
    if (!route) {
      issue = "Open the matching routed report to associate this bench run with its build.";
    } else if (route.bitstream_sha256 !== bench.bitstream?.sha256) {
      issue = "Bitstream hashes differ. Bench file SHA-256 " + (bench.bitstream?.sha256 || "missing") + ".";
    } else if (route.image_id) {
      issue = imageReadbackIssue(route.image_id, bench);
    }
    if (issue) {
      byId("hardware").className = "review-status";
      details.push(issue);
      peerRow.note = (bench.result === "fail" ? "Bench failure. " + (bench.error || "") + " " : "") + issue;
    } else if (bench.result === "pass") {
      const fields = ["identifier", "extended", "fd", "brs", "data_hex"];
      if (!bench.peer || !bench.transceiver || !bench.finished_utc || !bench.link_after ||
          !bench.status_after || bench.checks.some(check =>
            !check.observed || fields.some(key => check.expected?.[key] !== check.observed[key]))) {
        throw new Error("Passing report lacks corroborating bench observations");
      }
      for (const direction of ["peer_to_fpga", "fpga_to_peer"]) {
        const frames = bench.checks.filter(check => check.direction === direction && check.passed);
        const shapes = new Set(frames.map(({expected: f}) => [f.extended, f.fd, f.brs, f.data_hex.length / 2].join("/")));
        for (const ext of [false, true]) for (const fd of [false, true])
          for (const brs of (fd ? [false, true] : [false]))
            for (const length of (fd ? [0, 8, 12, 16, 20, 64] : [0, 8]))
              if (!shapes.has([ext, fd, brs, length].join("/")))
                throw new Error("Passing report is missing a required frame shape");
      }
      if (completed !== 56 || bench.checks.length !== 56)
        throw new Error("Incomplete bidirectional matrix");
      peerRow.stage = "Bench tested";
      peerRow.note = route.image_id
        ? "56 exchanges passed. The file hash matched the routed bitstream and all 58 UART status readings reported image ID " + route.image_id + "."
        : "56 exchanges passed for the operator-identified bitstream and peer.";
    } else if (bench.result === "fail") {
      peerRow.stage = "Failed";
      peerRow.note = bench.error || "See failure in bench report.";
    }
  }
  return details.join(" ");
}
byId("reports").onchange = async event => {
  const files = [...event.target.files];
  try {
    const loaded = await Promise.all(files.map(file => file.text().then(JSON.parse)));
    const route = loaded.filter(r => r.schema === "canfd-route-v1");
    const bench = loaded.filter(r => r.schema === "canfd-interop-v1");
    if (route.length > 1 || bench.length > 1 || loaded.length !== route.length + bench.length)
      throw new Error("Select one routed report and/or one CAN FD bench report");
    byId("hardware").textContent = summarizeHardware(route[0], bench[0]) || "Awaiting hardware reports.";
  } catch (error) {
    summarizeHardware();
    byId("hardware").textContent = error.message;
  }
  updateCounts();
  render();
};
