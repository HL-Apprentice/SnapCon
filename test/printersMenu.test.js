// test/printersMenu.test.js — the macOS Printers menu-bar helper.
//
// The helper is AppKit, so this Linux/Windows suite cannot launch it. These
// checks pin the contract the Mac build must keep: loopback-only dashboard
// reads, no printer addresses or secrets, no print-control actions, LSUIElement
// (menu bar, no Dock icon), and SnapCon starting the helper only on macOS.
const test = require("node:test");
const assert = require("node:assert/strict");
const fs = require("fs");
const path = require("path");
const { spawnSync } = require("child_process");

const ROOT = path.join(__dirname, "..");
const read = rel => fs.readFileSync(path.join(ROOT, rel), "utf8");

const swift = read("macos/PrintersMenu.swift");
const plist = read("macos/Info.plist");
const menuBuild = read("macos/build-printers-menu.sh");
const dmgBuild = read("macos/build-dmg.sh");
const server = read("server.js");
const workflow = read(".github/workflows/release.yml");

test("the helper is a menu-bar app with no Dock icon", () => {
  assert.match(plist, /<key>LSUIElement<\/key>\s*<true\/>/);
  assert.match(swift, /setActivationPolicy\(\.accessory\)/);
  assert.match(swift, /statusItem\.button\?\.title = printing > 0 \? "Printers \\\(printing\)" : "Printers"/);
  assert.ok(swift.includes('printing > 0 ? "Printers \\(printing)" : "Printers"'));
});

test("hover shows the panel and moving away closes it", () => {
  assert.match(swift, /hover\.onEnter/);
  assert.match(swift, /showPanel\(\)/);
  assert.match(swift, /scheduleHide\(\)/);
  assert.match(swift, /panel\.orderOut\(nil\)/);
});

test("the panel shows the SnapCon all-printer card fields and no print controls", () => {
  for (const label of ["Hotend", "Bed", "Layer", "Filament", "Elapsed", "Est. done", "No preview"]) {
    assert.ok(swift.includes(`"${label}"`) || swift.includes(label), "missing card field: " + label);
  }
  assert.match(swift, /row\.brand/);
  assert.match(swift, /row\.name/);
  assert.match(swift, /row\.filename/);
  assert.match(swift, /row\.heads/);
  assert.match(swift, /progressBar/);
  for (const banned of ["/api/pause", "/api/resume", "/api/cancel", "/api/estop", "/api/print", "/api/upload", "/api/bedtemp", "/api/preheat"]) {
    assert.equal(swift.includes(banned), false, "helper must not call " + banned);
  }
  assert.doesNotMatch(swift, /NSButton/);
  for (const word of ["Pause", "Cancel", "E-Stop", "Preheat", "Upload"]) {
    assert.equal(swift.includes(`"${word}"`), false, "helper must not show a " + word + " control");
  }
});

test("status is read from the local SnapCon dashboard, never from printer addresses", () => {
  assert.match(swift, /static let host = "127\.0\.0\.1"/);
  assert.match(swift, /\/api\/fleet/);
  assert.match(swift, /\/api\/thumbnail/);
  assert.match(swift, /SNAPCON_PORT/);
  assert.equal(swift.includes("0.0.0.0"), false);
  assert.doesNotMatch(swift, /https?:\/\/(?!127\.0\.0\.1)/);
  const ips = swift.match(/\b(?:\d{1,3}\.){3}\d{1,3}\b/g) || [];
  assert.deepEqual([...new Set(ips)], ["127.0.0.1"], "the only address is loopback");
  assert.doesNotMatch(swift, /contentsOf(?:File)?:.*config\.json|FileManager.*config\.json/);
  assert.equal(swift.includes("notify-token"), false);
  assert.equal(swift.includes("p[\"url\"]"), false);
  assert.equal(swift.includes("p.url"), false);
});

test("a printer-reported remaining time is used when the fleet row carries one", () => {
  assert.match(swift, /p\["remaining"\]/);
  assert.match(swift, /elapsed \/ progress - elapsed/);
});

test("SnapCon starts the helper only on macOS, and only when the built app is present", () => {
  assert.match(server, /function launchMacPrintersMenu\(\)/);
  assert.match(server, /process\.platform !== "darwin"/);
  assert.match(server, /SNAPCON_NO_PRINTERS_MENU/);
  assert.match(server, /SnapCon Printers\.app/);
  assert.match(server, /execFile\("open", \["--env", "SNAPCON_PORT="/);
  const listen = server.slice(server.indexOf("const httpServer = app.listen"));
  assert.match(listen, /launchMacPrintersMenu\(\)/);
  const cli = server.slice(0, server.indexOf("Genuine server startup"));
  assert.equal(cli.includes("launchMacPrintersMenu"), false, "CLI --load must not start the helper");
});

test("SnapCon records its pid for the helper and stops the helper on shutdown", () => {
  assert.match(server, /\.snapcon-server\.pid/);
  assert.match(server, /function stopMacPrintersMenu\(\)/);
  assert.match(server, /\.snapcon-printers\.pid/);
  assert.doesNotMatch(server, /pkill", \["-x", "SnapConPrinters"/);
  assert.match(server, /function isSnapConPrintersPid/);
  assert.match(server, /SnapConPrinters\$/);
  const shutdown = server.slice(server.indexOf("function shutdown"));
  assert.match(shutdown, /stopMacPrintersMenu\(\)/);
  assert.match(swift, /watchSnapCon\(\)/);
  assert.match(swift, /\.snapcon-server\.pid/);
  assert.match(swift, /removeHelperPid\(\)/);
  const ignore = read(".gitignore");
  assert.match(ignore, /^\.snapcon-server\.pid$/m);
  assert.match(ignore, /^\.snapcon-printers\.pid$/m);
});

test("only one fleet refresh runs at a time, and the in-flight flag is cleared on the main thread", () => {
  assert.match(swift, /if refreshInFlight \{ return \}/);
  assert.match(swift, /DispatchQueue\.main\.async/);
  assert.match(swift, /self\.refreshInFlight = false/);
  assert.match(swift, /if !self\.panelShown/);
  assert.match(swift, /updateTitle\(rows\)/);
});

test("macOS build scripts refuse to run off a Mac, and the DMG script uses hdiutil", () => {
  assert.match(menuBuild, /uname -s.*Darwin/);
  assert.match(dmgBuild, /uname -s.*Darwin/);
  assert.match(dmgBuild, /hdiutil create/);
  assert.match(menuBuild, /swiftc -O -framework AppKit/);
  if (process.platform !== "darwin") {
    const menu = spawnSync("bash", [path.join(ROOT, "macos/build-printers-menu.sh")], { encoding: "utf8" });
    assert.notEqual(menu.status, 0);
    assert.match(menu.stderr, /only on macOS/);
    const dmg = spawnSync("bash", [path.join(ROOT, "macos/build-dmg.sh")], { encoding: "utf8" });
    assert.notEqual(dmg.status, 0);
    assert.match(dmg.stderr, /only on macOS/);
  }
});

test("the release workflow builds the menu helper and DMG on the macOS jobs", () => {
  assert.match(workflow, /bash macos\/build-dmg\.sh/);
  assert.match(workflow, /SnapCon-macOS-AppleSilicon\.dmg/);
  assert.match(workflow, /SnapCon-macOS-Intel\.dmg/);
  assert.match(workflow, /draft:\s*true/);
});

test("helper sources contain no personal paths, LAN addresses, or tokens", () => {
  const files = [
    "macos/PrintersMenu.swift",
    "macos/Info.plist",
    "macos/build-printers-menu.sh",
    "macos/build-dmg.sh",
    "macos/README.md"
  ];
  for (const file of files) {
    const text = read(file);
    assert.doesNotMatch(text, /\/Users\//, file);
    assert.doesNotMatch(text, /192\.168\./, file);
    assert.doesNotMatch(text, /notify-token/, file);
    assert.doesNotMatch(text, /HL-Apprentice/, file);
  }
});
