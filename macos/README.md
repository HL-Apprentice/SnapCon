# SnapCon Printers menu bar helper (macOS)

This folder holds the macOS menu-bar helper that ships with the SnapCon Mac
build. It is a small AppKit app (`LSUIElement`): it puts **Printers** in the
upper menu bar and never appears in the Dock.

Hovering **Printers** opens a panel of the same all-printer cards as the
SnapCon dashboard: brand, printer name, status, hotend, bed, layer, filament
used, model preview, file name, time left, progress, elapsed, estimated
finish, and filament slots. Moving the pointer away closes the panel. When
one or more printers are printing, the item reads **Printers N**.

The panel is display only. It has no Pause, Cancel, E-Stop, Print, Upload, or
Preheat controls.

## What it talks to

The helper reads printer status from the SnapCon dashboard already running on
the same Mac:

- `GET http://127.0.0.1:<port>/api/fleet`
- `GET http://127.0.0.1:<port>/api/thumbnail`

The default port is 4545. SnapCon passes `SNAPCON_PORT` when it starts the
helper, so a non-default `config.json` port still works. The helper does not use printer addresses, `config.json`, notify tokens, or other secrets.
The fleet response can include a printer address, and the helper does not display it.

If User Access Management is on, `/api/fleet` requires a browser session. The
helper then shows that sign-in is required; it does not bypass login.

## Build on a Mac

Xcode command-line tools are required (`swiftc`, and `hdiutil` for a DMG).

```bash
# Menu helper only → macos/dist/SnapCon Printers.app
bash macos/build-printers-menu.sh

# SnapCon binary + helper in a DMG → dist/SnapCon-macOS-AppleSilicon.dmg
# (or SnapCon-macOS-Intel.dmg on an Intel Mac)
bash macos/build-dmg.sh
```

Put `SnapCon Printers.app` in the same folder as the SnapCon executable.
Starting SnapCon on macOS opens the helper when that `.app` is present.
SnapCon writes `.snapcon-server.pid` beside itself so the helper can quit
when SnapCon exits. Right-click the menu item to quit the helper. Set
`SNAPCON_NO_PRINTERS_MENU=1` to skip launching it.

A Linux or Windows machine cannot compile this AppKit helper or write a DMG.

## First launch

The helper is ad-hoc signed, not notarized, like the rest of the Mac build. If Gatekeeper blocks
it: right-click **SnapCon Printers.app** → **Open**, or
`xattr -dr com.apple.quarantine "SnapCon Printers.app"`.
