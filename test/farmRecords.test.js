"use strict";
const test = require("node:test");
const assert = require("node:assert");
const fs = require("fs");
const os = require("os");
const path = require("path");
const { FarmRecords } = require("../farm/farmRecords");

function fresh() {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), "farm-records-"));
  return { dir, file: path.join(dir, "farm-records.json") };
}

test("tuning: a draft is not approved until a named person approves it", () => {
  const { file } = fresh();
  const f = new FarmRecords({ file });
  const v = f.saveTuningDraft("U1", { profile: "0.20 Standard @Snapmaker U1 (0.4 nozzle)", nozzleMm: 0.4 });
  assert.equal(v, 1);
  assert.equal(f.approvedTuning("U1"), null);
  assert.throws(() => f.approveTuning("U1", 1, ""), /approvedBy/);
  f.approveTuning("U1", 1, "Peter");
  assert.equal(f.approvedTuning("U1").version, 1);
});

test("tuning: the approved record carries across plates and survives reload", () => {
  const { file } = fresh();
  const f = new FarmRecords({ file });
  f.saveTuningDraft("U1", { profile: "p1" });
  f.approveTuning("U1", 1, "Peter");
  const g = new FarmRecords({ file });
  assert.equal(g.approvedTuning("U1").profile, "p1");
  // a newer draft does not replace the approved record
  g.saveTuningDraft("U1", { profile: "p2" });
  assert.equal(g.approvedTuning("U1").profile, "p1");
});

test("records file is owner-only (mode 600)", { skip: process.platform === "win32" }, () => {
  const { file } = fresh();
  const f = new FarmRecords({ file });
  f.saveTuningDraft("U2", { profile: "p" });
  assert.equal(fs.statSync(file).mode & 0o777, 0o600);
});

function drawer(f) {
  f.saveTuningDraft("U1", { profile: "0.20 Standard @Snapmaker U1 (0.4 nozzle)" });
  f.approveTuning("U1", 1, "Peter");
  f.createProject("drawer", { name: "U1 drawer", printers: ["U1"] });
  for (let i = 1; i <= 8; i++) {
    f.addPlate("drawer", {
      plateNo: i,
      printerId: "U1",
      file: "drawer-plate-" + i + ".3mf",
      requiredSlots: { 1: "#FFFFFF", 2: "808080", 3: "#00FF00" },
    });
  }
}

test("setup check fails until tuning, filament, slot colors and bed are right", () => {
  const f = new FarmRecords({ file: fresh().file });
  drawer(f);
  let r = f.checkPlateSetup("drawer", 1);
  assert.equal(r.ok, false);
  assert.ok(r.problems.some((p) => /primary filament/.test(p)));
  assert.ok(r.problems.some((p) => /slot 1 color is not set/.test(p)));
  assert.ok(r.problems.some((p) => /bed/.test(p)));
  f.setPlateFilament("drawer", 1, { primaryFilament: "PETG white", slotColors: { 1: "#ffffff", 2: "#808080", 3: "#0000FF" } });
  f.setBedClear("drawer", 1, true);
  r = f.checkPlateSetup("drawer", 1);
  assert.equal(r.ok, false);
  assert.deepEqual(r.problems, ["slot 3 has #0000FF, planned #00FF00"]);
  f.setPlateFilament("drawer", 1, { slotColors: { 3: "#00ff00" } });
  r = f.checkPlateSetup("drawer", 1);
  assert.equal(r.ok, true);
  assert.equal(r.tuningVersion, 1);
});

test("setup check fails when the printer has no approved tuning record", () => {
  const f = new FarmRecords({ file: fresh().file });
  f.createProject("k", { name: "K1 job", printers: ["K1 Max"] });
  f.addPlate("k", { plateNo: 1, printerId: "K1 Max", file: "a.3mf" });
  f.setPlateFilament("k", 1, { primaryFilament: "PETG white" });
  f.setBedClear("k", 1, true);
  const r = f.checkPlateSetup("k", 1);
  assert.equal(r.ok, false);
  assert.ok(r.problems.some((p) => /no approved tuning record/.test(p)));
});

test("a plate cannot start printing before it passes the setup check", () => {
  const f = new FarmRecords({ file: fresh().file });
  drawer(f);
  assert.throws(() => f.setPlateState("drawer", 1, "printing"), /setup check/);
});

test("plate tracking: complete gives a 'start next plate' message, error gives an alarm", () => {
  const f = new FarmRecords({ file: fresh().file });
  drawer(f);
  f.setPlateFilament("drawer", 1, { primaryFilament: "PETG white", slotColors: { 1: "#FFFFFF", 2: "#808080", 3: "#00FF00" } });
  f.setBedClear("drawer", 1, true);
  f.checkPlateSetup("drawer", 1);
  assert.equal(f.setPlateState("drawer", 1, "printing"), null);
  const done = f.setPlateState("drawer", 1, "complete");
  assert.equal(done.level, "info");
  assert.match(done.message, /plate 1 is complete on U1\. Start plate 2 next\./);
  const alarm = f.setPlateState("drawer", 2, "error", "filament runout");
  assert.equal(alarm.level, "alarm");
  assert.match(alarm.message, /^Alarm: U1 stopped with an error on U1 drawer plate 2 \(filament runout\)\./);
  const p = f.progress("drawer");
  assert.deepEqual(p, { plates: 8, queued: 6, printing: 0, complete: 1, error: 1 });
});

test("filament estimate sums plates and multiplies by sets", () => {
  const f = new FarmRecords({ file: fresh().file });
  f.createProject("sb", { name: "Spool box", printers: ["U1"] });
  f.addPlate("sb", { plateNo: 1, printerId: "U1", file: "RH.3mf" });
  f.addPlate("sb", { plateNo: 2, printerId: "U1", file: "LH.3mf" });
  f.setPlateFilamentEstimate("sb", 1, { "PETG white": 1396.37, "PETG green": 541.17 });
  f.setPlateFilamentEstimate("sb", 2, { "PETG white": 1421.73, "PETG green": 518.13 });
  assert.deepEqual(f.filamentEstimate("sb"), { "PETG white": 2818.1, "PETG green": 1059.3 });
  assert.deepEqual(f.filamentEstimate("sb", { sets: 2 }), { "PETG white": 5636.2, "PETG green": 2118.6 });
});
