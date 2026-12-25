// farm/farmRecords.js — Print Farm Manager additions for Peter's farm (U1, U2, K1 Max).
//
// Local work copy only. Not wired into server.js, not pushed, not installed on any printer.
//
// What it keeps, from Peter's requests on 2026-12-23 and 2026-12-24:
//   1. An approved tuning record for each printer, carried across the whole project.
//      A record is approved by a named person. A plate cannot pass its setup check
//      unless its printer has an approved record, and the check stores which record
//      version it used, so a later change of tuning is visible.
//   2. Primary filament and slot colors set before each plate.
//   3. A setup check for each plate: tuning approved, filament set, every required slot
//      loaded with the planned color, and the bed marked clear.
//   4. Plate tracking for a multi-plate job (for example the U1 drawer, 8 plates),
//      with the printer state of each plate: queued, printing, complete, error.
//   5. Alerts as plain messages for Home Assistant or another notifier:
//      plate complete (start the next plate), printer stopped by error (alarm).
//   6. Filament estimate for a job, per material and color, from slicer grams.
//
// Storage: one JSON file, written to a temp file and renamed, mode 600.

"use strict";

const fs = require("fs");
const path = require("path");

const PLATE_STATES = ["queued", "printing", "complete", "error"];
const COLOR_RE = /^#?[0-9a-fA-F]{6}$/;

function nowIso(clock) {
  return (clock ? clock() : new Date()).toISOString();
}

function normColor(c) {
  const s = String(c || "").trim();
  if (!COLOR_RE.test(s)) throw new Error("color must be a 6-digit hex value, for example #FFFFFF");
  return (s.startsWith("#") ? s : "#" + s).toUpperCase();
}

function reqText(v, name) {
  const s = String(v == null ? "" : v).trim();
  if (!s) throw new Error(name + " is required");
  if (s.length > 200) throw new Error(name + " is too long");
  return s;
}

function emptyData() {
  return { version: 1, tuning: {}, projects: {} };
}

class FarmRecords {
  constructor({ file, clock } = {}) {
    if (!file) throw new Error("file is required");
    this.file = file;
    this.clock = clock;
    this.data = emptyData();
    this.load();
  }

  load() {
    if (!fs.existsSync(this.file)) return;
    const raw = fs.readFileSync(this.file, "utf8");
    const parsed = JSON.parse(raw);
    if (!parsed || typeof parsed !== "object") throw new Error("farm records file is not an object");
    this.data = Object.assign(emptyData(), parsed);
  }

  save() {
    fs.mkdirSync(path.dirname(this.file), { recursive: true, mode: 0o700 });
    const tmp = this.file + ".tmp";
    fs.writeFileSync(tmp, JSON.stringify(this.data, null, 1), { mode: 0o600 });
    fs.renameSync(tmp, this.file);
    fs.chmodSync(this.file, 0o600);
  }

  // ---- tuning records -------------------------------------------------
  // A new version is saved as "draft". Only approveTuning makes it the approved record.
  saveTuningDraft(printerId, record) {
    printerId = reqText(printerId, "printerId");
    if (!record || typeof record !== "object") throw new Error("record is required");
    const t = this.data.tuning[printerId] || { versions: [], approvedVersion: null };
    const version = t.versions.length + 1;
    t.versions.push({
      version,
      state: "draft",
      savedAt: nowIso(this.clock),
      profile: reqText(record.profile, "profile"),
      nozzleMm: record.nozzleMm == null ? null : Number(record.nozzleMm),
      settings: record.settings && typeof record.settings === "object" ? record.settings : {},
      note: String(record.note || "").slice(0, 500),
    });
    this.data.tuning[printerId] = t;
    this.save();
    return version;
  }

  approveTuning(printerId, version, approvedBy) {
    printerId = reqText(printerId, "printerId");
    approvedBy = reqText(approvedBy, "approvedBy");
    const t = this.data.tuning[printerId];
    const v = t && t.versions.find((x) => x.version === Number(version));
    if (!v) throw new Error("no tuning version " + version + " for printer " + printerId);
    v.state = "approved";
    v.approvedBy = approvedBy;
    v.approvedAt = nowIso(this.clock);
    t.approvedVersion = v.version;
    this.save();
    return v;
  }

  approvedTuning(printerId) {
    const t = this.data.tuning[printerId];
    if (!t || t.approvedVersion == null) return null;
    return t.versions.find((x) => x.version === t.approvedVersion) || null;
  }

  // ---- projects and plates -------------------------------------------
  createProject(projectId, { name, printers } = {}) {
    projectId = reqText(projectId, "projectId");
    if (this.data.projects[projectId]) throw new Error("project " + projectId + " already exists");
    this.data.projects[projectId] = {
      name: reqText(name || projectId, "name"),
      printers: Array.isArray(printers) ? printers.map((p) => reqText(p, "printer")) : [],
      createdAt: nowIso(this.clock),
      plates: [],
    };
    this.save();
    return this.data.projects[projectId];
  }

  _project(projectId) {
    const p = this.data.projects[projectId];
    if (!p) throw new Error("unknown project " + projectId);
    return p;
  }

  _plate(projectId, plateNo) {
    const p = this._project(projectId);
    const pl = p.plates.find((x) => x.plateNo === Number(plateNo));
    if (!pl) throw new Error("unknown plate " + plateNo + " in project " + projectId);
    return pl;
  }

  addPlate(projectId, { plateNo, printerId, file, requiredSlots } = {}) {
    const p = this._project(projectId);
    plateNo = Number(plateNo);
    if (!Number.isInteger(plateNo) || plateNo < 1) throw new Error("plateNo must be a positive integer");
    if (p.plates.some((x) => x.plateNo === plateNo)) throw new Error("plate " + plateNo + " already exists");
    const slots = {};
    for (const [slot, c] of Object.entries(requiredSlots || {})) {
      if (!/^\d+$/.test(slot)) throw new Error("slot must be a number");
      slots[slot] = normColor(c);
    }
    p.plates.push({
      plateNo,
      printerId: reqText(printerId, "printerId"),
      file: reqText(file, "file"),
      requiredSlots: slots,
      primaryFilament: null,
      slotColors: {},
      bedClear: false,
      setup: null,
      state: "queued",
      history: [{ state: "queued", at: nowIso(this.clock) }],
      filamentEstimateG: {},
    });
    p.plates.sort((a, b) => a.plateNo - b.plateNo);
    this.save();
    return this._plate(projectId, plateNo);
  }

  // Primary filament and slot colors, set before the plate starts.
  setPlateFilament(projectId, plateNo, { primaryFilament, slotColors } = {}) {
    const pl = this._plate(projectId, plateNo);
    if (pl.state !== "queued") throw new Error("filament can be set only while the plate is queued");
    if (primaryFilament != null) pl.primaryFilament = reqText(primaryFilament, "primaryFilament");
    for (const [slot, c] of Object.entries(slotColors || {})) {
      if (!/^\d+$/.test(slot)) throw new Error("slot must be a number");
      pl.slotColors[slot] = normColor(c);
    }
    pl.setup = null; // a filament change voids an earlier setup check
    this.save();
    return pl;
  }

  setBedClear(projectId, plateNo, clear) {
    const pl = this._plate(projectId, plateNo);
    pl.bedClear = clear === true;
    if (!pl.bedClear) pl.setup = null;
    this.save();
    return pl;
  }

  // Setup check for one plate. Returns { ok, problems }.
  checkPlateSetup(projectId, plateNo) {
    const pl = this._plate(projectId, plateNo);
    const problems = [];
    const tuning = this.approvedTuning(pl.printerId);
    if (!tuning) problems.push("printer " + pl.printerId + " has no approved tuning record");
    if (!pl.primaryFilament) problems.push("primary filament is not set");
    for (const [slot, want] of Object.entries(pl.requiredSlots)) {
      const got = pl.slotColors[slot];
      if (!got) problems.push("slot " + slot + " color is not set (planned " + want + ")");
      else if (got !== want) problems.push("slot " + slot + " has " + got + ", planned " + want);
    }
    if (!pl.bedClear) problems.push("bed is not marked clear");
    const ok = problems.length === 0;
    pl.setup = { ok, problems, checkedAt: nowIso(this.clock), tuningVersion: tuning ? tuning.version : null };
    this.save();
    return pl.setup;
  }

  // ---- plate state and alerts ----------------------------------------
  setPlateState(projectId, plateNo, state, detail) {
    if (!PLATE_STATES.includes(state)) throw new Error("state must be one of " + PLATE_STATES.join(", "));
    const pl = this._plate(projectId, plateNo);
    if (state === "printing" && !(pl.setup && pl.setup.ok)) {
      throw new Error("plate " + plateNo + " has not passed its setup check");
    }
    pl.state = state;
    pl.history.push({ state, at: nowIso(this.clock), detail: detail ? String(detail).slice(0, 300) : undefined });
    this.save();
    return this.alertFor(projectId, plateNo);
  }

  nextPlate(projectId) {
    const p = this._project(projectId);
    return p.plates.find((x) => x.state === "queued") || null;
  }

  // Plain alert text. Nothing is sent from here.
  alertFor(projectId, plateNo) {
    const p = this._project(projectId);
    const pl = this._plate(projectId, plateNo);
    if (pl.state === "complete") {
      const next = this.nextPlate(projectId);
      return {
        level: "info",
        printerId: pl.printerId,
        message: next
          ? p.name + ": plate " + pl.plateNo + " is complete on " + pl.printerId + ". Start plate " + next.plateNo + " next."
          : p.name + ": plate " + pl.plateNo + " is complete on " + pl.printerId + ". All plates are done.",
      };
    }
    if (pl.state === "error") {
      const last = pl.history[pl.history.length - 1] || {};
      return {
        level: "alarm",
        printerId: pl.printerId,
        message: "Alarm: " + pl.printerId + " stopped with an error on " + p.name + " plate " + pl.plateNo + (last.detail ? " (" + last.detail + ")" : "") + ".",
      };
    }
    return null;
  }

  progress(projectId) {
    const p = this._project(projectId);
    const count = (s) => p.plates.filter((x) => x.state === s).length;
    return {
      plates: p.plates.length,
      queued: count("queued"),
      printing: count("printing"),
      complete: count("complete"),
      error: count("error"),
    };
  }

  // ---- filament estimate ---------------------------------------------
  setPlateFilamentEstimate(projectId, plateNo, estimate) {
    const pl = this._plate(projectId, plateNo);
    const out = {};
    for (const [k, g] of Object.entries(estimate || {})) {
      const n = Number(g);
      if (!Number.isFinite(n) || n < 0) throw new Error("filament grams must be a number >= 0 for " + k);
      out[reqText(k, "filament")] = Math.round(n * 100) / 100;
    }
    pl.filamentEstimateG = out;
    this.save();
    return out;
  }

  filamentEstimate(projectId, { sets = 1 } = {}) {
    const p = this._project(projectId);
    sets = Number(sets);
    if (!Number.isFinite(sets) || sets <= 0) throw new Error("sets must be > 0");
    const total = {};
    for (const pl of p.plates) {
      for (const [k, g] of Object.entries(pl.filamentEstimateG || {})) total[k] = (total[k] || 0) + g;
    }
    for (const k of Object.keys(total)) total[k] = Math.round(total[k] * sets * 100) / 100;
    return total;
  }
}

module.exports = { FarmRecords, PLATE_STATES };
