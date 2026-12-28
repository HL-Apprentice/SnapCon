// SnapCon Printers — macOS menu bar helper.
//
// Shows a "Printers" (or "Printers N") item in the upper menu bar. Hovering
// the item opens a panel of SnapCon fleet cards; moving the pointer away
// closes it. The helper is LSUIElement: menu bar only, no Dock icon.
//
// Status comes from the local SnapCon dashboard API on 127.0.0.1.
// The helper does not use printer addresses, tokens, or config.json. The panel is display
// only: it has no Pause, Cancel, E-Stop, Print, Upload or Preheat controls.

import AppKit
import Darwin

struct HeadSlot {
    var loaded: Bool
    var hex: String
    var material: String
    var active: Bool
}

struct PrinterRow {
    var name: String
    var brand: String
    var state: String
    var online: Bool
    var filename: String
    var progress: Double
    var layer: String
    var nozzle: String
    var bed: String
    var filament: String
    var remaining: String
    var elapsed: String
    var done: String
    var printerId: Int
    var thumb: NSImage?
    var heads: [HeadSlot]
}

enum SnapConAPI {
    static let host = "127.0.0.1"

    static var port: Int {
        if let raw = ProcessInfo.processInfo.environment["SNAPCON_PORT"],
           let value = Int(raw), (1...65535).contains(value) {
            return value
        }
        return 4545
    }

    static func url(path: String, query: [URLQueryItem] = []) -> URL? {
        var parts = URLComponents()
        parts.scheme = "http"
        parts.host = host
        parts.port = port
        parts.path = path
        if !query.isEmpty { parts.queryItems = query }
        return parts.url
    }
}

func jsonNumber(_ value: Any?) -> Double? {
    if let n = value as? NSNumber { return n.doubleValue }
    if let d = value as? Double { return d }
    if let i = value as? Int { return Double(i) }
    return nil
}

func jsonInt(_ value: Any?) -> Int? {
    if let n = value as? NSNumber { return n.intValue }
    if let i = value as? Int { return i }
    return nil
}

final class HoverView: NSView {
    var onEnter: (() -> Void)?
    var onExit: (() -> Void)?
    var onRightClick: ((NSEvent) -> Void)?
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach { removeTrackingArea($0) }
        let opts: NSTrackingArea.Options = [.mouseEnteredAndExited, .activeAlways, .inVisibleRect]
        addTrackingArea(NSTrackingArea(rect: bounds, options: opts, owner: self, userInfo: nil))
    }
    override func mouseEntered(with event: NSEvent) { onEnter?() }
    override func mouseExited(with event: NSEvent) { onExit?() }
    override func rightMouseDown(with event: NSEvent) { onRightClick?(event) }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    var statusItem: NSStatusItem!
    var panel: NSPanel!
    var stack: NSStackView!
    var hideWork: DispatchWorkItem?
    var timer: Timer?
    var overButton = false
    var overPanel = false

    func applicationWillTerminate(_ notification: Notification) {
        let parent = Bundle.main.bundleURL.deletingLastPathComponent()
        try? FileManager.default.removeItem(at: parent.appendingPathComponent(".snapcon-printers.pid"))
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = statusItem.button {
            button.title = "Printers"
            button.toolTip = "Hover to see all printers"
            let hover = HoverView(frame: button.bounds)
            hover.autoresizingMask = [.width, .height]
            hover.onEnter = { [weak self] in
                self?.overButton = true
                self?.cancelHide()
                self?.showPanel()
            }
            hover.onExit = { [weak self] in
                self?.overButton = false
                self?.scheduleHide()
            }
            hover.onRightClick = { [weak self] event in
                self?.showQuitMenu(with: event)
            }
            button.addSubview(hover)
        }
        buildPanel()
        refresh()
        startTimer(interval: 15)
        watchSnapCon()
        writeHelperPid()
        NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { [weak self] _ in
            self?.removeHelperPid()
        }
        if ProcessInfo.processInfo.environment["SHOW_PRINTERS_PANEL"] == "1" {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
                self?.showPanel()
            }
        }
    }

    func showQuitMenu(with event: NSEvent) {
        let menu = NSMenu()
        menu.addItem(NSMenuItem(title: "Quit SnapCon Printers", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
        if let button = statusItem.button {
            NSMenu.popUpContextMenu(menu, with: event, for: button)
        }
    }

    func buildPanel() {
        panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 980, height: 360),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.isFloatingPanel = true
        panel.level = .statusBar
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]

        let root = HoverView(frame: NSRect(x: 0, y: 0, width: 980, height: 360))
        root.wantsLayer = true
        root.layer?.backgroundColor = NSColor(calibratedWhite: 0.08, alpha: 0.97).cgColor
        root.layer?.cornerRadius = 12
        root.onEnter = { [weak self] in
            self?.overPanel = true
            self?.cancelHide()
        }
        root.onExit = { [weak self] in
            self?.overPanel = false
            self?.scheduleHide()
        }

        stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 8
        stack.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 12),
            stack.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -12),
            stack.topAnchor.constraint(equalTo: root.topAnchor, constant: 10),
            stack.bottomAnchor.constraint(lessThanOrEqualTo: root.bottomAnchor, constant: -12)
        ])
        panel.contentView = root
    }

    func showPanel() {
        panelShown = true
        thumbLock.lock()
        thumbCache.removeAll()
        thumbLock.unlock()
        refresh()
        startTimer(interval: 3)
        positionPanel()
        panel.orderFrontRegardless()
    }

    func positionPanel() {
        guard let button = statusItem.button, let win = button.window else { return }
        let rect = win.convertToScreen(button.convert(button.bounds, to: nil))
        let size = panel.frame.size
        var x = rect.maxX - size.width
        let screen = win.screen ?? NSScreen.main
        if let vis = screen?.visibleFrame {
            x = min(max(x, vis.minX + 8), vis.maxX - size.width - 8)
        }
        let y = rect.minY - size.height - 6
        panel.setFrameOrigin(NSPoint(x: x, y: y))
    }

    func scheduleHide() {
        cancelHide()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            if !self.overButton && !self.overPanel {
                self.panel.orderOut(nil)
                self.panelShown = false
                self.startTimer(interval: 15)
            }
        }
        hideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35, execute: work)
    }

    func cancelHide() {
        hideWork?.cancel()
        hideWork = nil
    }

    var refreshSeq = 0
    var refreshInFlight = false
    var panelShown = false

    func startTimer(interval: TimeInterval) {
        timer?.invalidate()
        let t = Timer(timeInterval: interval, repeats: true) { [weak self] _ in
            self?.refresh()
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    func snapConPidFiles() -> [URL] {
        let parent = Bundle.main.bundleURL.deletingLastPathComponent()
        return [
            parent.appendingPathComponent(".snapcon-server.pid"),
            parent.deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent(".snapcon-server.pid")
        ]
    }

    func helperPidURL() -> URL {
        Bundle.main.bundleURL.deletingLastPathComponent().appendingPathComponent(".snapcon-printers.pid")
    }

    func writeHelperPid() {
        let text = String(ProcessInfo.processInfo.processIdentifier)
        try? text.write(to: helperPidURL(), atomically: true, encoding: .utf8)
    }

    func removeHelperPid() {
        try? FileManager.default.removeItem(at: helperPidURL())
    }

    var sawSnapConPid = false

    func watchSnapCon() {
        Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            guard let self else { return }
            let files = self.snapConPidFiles()
            guard let file = files.first(where: { FileManager.default.fileExists(atPath: $0.path) }) else {
                if self.sawSnapConPid { NSApp.terminate(nil) }
                return
            }
            self.sawSnapConPid = true
            guard let text = try? String(contentsOf: file, encoding: .utf8),
                  let pid = Int32(text.trimmingCharacters(in: .whitespacesAndNewlines)),
                  pid > 1 else { return }
            if kill(pid, 0) != 0 && errno == ESRCH {
                NSApp.terminate(nil)
            }
        }
    }

    func refresh() {
        if !Thread.isMainThread {
            DispatchQueue.main.async { [weak self] in self?.refresh() }
            return
        }
        if refreshInFlight { return }
        guard let url = SnapConAPI.url(path: "/api/fleet") else { return }
        refreshInFlight = true
        refreshSeq += 1
        let seq = refreshSeq
        var req = URLRequest(url: url)
        req.timeoutInterval = 4
        req.cachePolicy = .reloadIgnoringLocalCacheData
        URLSession.shared.dataTask(with: req) { [weak self] data, response, error in
            guard let self else { return }
            DispatchQueue.main.async {
                if seq != self.refreshSeq { return }
                let code = (response as? HTTPURLResponse)?.statusCode ?? 0
                if code == 401 {
                    self.render([], note: "Sign in to SnapCon in the browser to show printers here.")
                    self.refreshInFlight = false
                    return
                }
                guard let data, error == nil, code == 200, var rows = Self.parse(data) else {
                    self.render([], note: "SnapCon is not answering on this Mac.")
                    self.refreshInFlight = false
                    return
                }
                if !self.panelShown {
                    self.updateTitle(rows)
                    self.refreshInFlight = false
                    return
                }
                let group = DispatchGroup()
                let lock = NSLock()
                for i in rows.indices {
                    let id = rows[i].printerId
                    let file = rows[i].filename
                    guard !file.isEmpty else { continue }
                    let key = "\(id)|\(file)"
                    if let cached = self.cachedThumb(key) {
                        rows[i].thumb = cached
                        continue
                    }
                    group.enter()
                    self.loadImage(self.thumbnailURL(id: id, file: file)) { image in
                        lock.lock(); rows[i].thumb = image; lock.unlock()
                        if let image { self.storeThumb(key, image) }
                        group.leave()
                    }
                }
                group.notify(queue: .main) {
                    if seq == self.refreshSeq { self.render(rows, note: nil) }
                    self.refreshInFlight = false
                }
            }
        }.resume()
    }

    func thumbnailURL(id: Int, file: String) -> URL? {
        SnapConAPI.url(path: "/api/thumbnail", query: [
            URLQueryItem(name: "printer", value: String(id)),
            URLQueryItem(name: "file", value: file)
        ])
    }

    func loadImage(_ url: URL?, done: @escaping (NSImage?) -> Void) {
        guard let url else { done(nil); return }
        var req = URLRequest(url: url)
        req.timeoutInterval = 6
        req.cachePolicy = .reloadIgnoringLocalCacheData
        URLSession.shared.dataTask(with: req) { data, response, _ in
            let code = (response as? HTTPURLResponse)?.statusCode ?? 0
            guard code == 200, let data, let image = NSImage(data: data) else {
                done(nil)
                return
            }
            done(image)
        }.resume()
    }

    static func parse(_ data: Data) -> [PrinterRow]? {
        guard let arr = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else { return nil }
        return arr.map { p in
            let progress = jsonNumber(p["progress"]) ?? 0
            let elapsed = jsonNumber(p["elapsed"]) ?? 0
            let state = (p["state"] as? String) ?? ""
            var remaining = "— left"
            var done = "—"
            var leftSeconds: Double = -1
            if let reported = jsonNumber(p["remaining"]), reported >= 0 {
                leftSeconds = reported
            } else if progress > 0 && elapsed > 0 {
                leftSeconds = max(0, elapsed / progress - elapsed)
            }
            if leftSeconds >= 0 {
                remaining = formatClock(leftSeconds) + " left"
                if state != "paused" {
                    let finish = Date().addingTimeInterval(leftSeconds)
                    let f = DateFormatter()
                    f.dateFormat = "h:mm a"
                    done = f.string(from: finish)
                }
            }
            var layer = "—"
            if let l = p["layer"] as? [String: Any],
               let cur = l["current"], !(cur is NSNull),
               let tot = l["total"], !(tot is NSNull) {
                if state == "complete" {
                    layer = "\(tot)/\(tot)"
                } else {
                    layer = "\(cur)/\(tot)"
                }
            }
            func temp(_ key: String) -> String {
                guard let t = p[key] as? [String: Any], let now = jsonNumber(t["temp"]) else { return "—" }
                let target = jsonNumber(t["target"]) ?? 0
                if target > 0 {
                    return "\(Int(now.rounded()))°/\(Int(target.rounded()))°"
                }
                return "\(Int(now.rounded()))°/—"
            }
            let filament: String
            if let used = jsonNumber(p["filamentUsed"]) {
                filament = String(format: "%.1f m", used / 1000.0)
            } else {
                filament = "—"
            }
            let active = jsonInt(p["activeExt"]) ?? -1
            var heads: [HeadSlot] = []
            if let arr = p["heads"] as? [[String: Any]] {
                for (i, h) in arr.enumerated() {
                    heads.append(HeadSlot(
                        loaded: (h["loaded"] as? Bool) ?? false,
                        hex: (h["hex"] as? String) ?? "#888888",
                        material: (h["material"] as? String) ?? "",
                        active: i == active
                    ))
                }
            }
            return PrinterRow(
                name: (p["name"] as? String) ?? "Printer",
                brand: ((p["brand"] as? String) ?? "").uppercased(),
                state: state,
                online: (p["online"] as? Bool) ?? false,
                filename: (p["filename"] as? String) ?? "",
                progress: progress,
                layer: layer,
                nozzle: temp("hotend"),
                bed: temp("bed"),
                filament: filament,
                remaining: remaining,
                elapsed: formatElapsed(elapsed),
                done: done,
                printerId: jsonInt(p["id"]) ?? -1,
                thumb: nil,
                heads: heads
            )
        }
    }

    static func formatClock(_ seconds: Double) -> String {
        let s = max(0, Int(seconds.rounded()))
        let h = s / 3600
        let m = (s % 3600) / 60
        let sec = s % 60
        if h > 0 { return "\(h)h \(String(format: "%02d", m))m" }
        return "\(m)m \(String(format: "%02d", sec))s"
    }

    static func formatElapsed(_ seconds: Double) -> String {
        let s = max(0, Int(seconds.rounded()))
        let h = s / 3600
        let m = (s % 3600) / 60
        let sec = s % 60
        if h > 0 { return "\(h)h \(m)m" }
        if m > 0 { return "\(m)m \(sec)s" }
        return "\(sec)s"
    }

    var thumbCache: [String: NSImage] = [:]
    let thumbLock = NSLock()

    func cachedThumb(_ key: String) -> NSImage? {
        thumbLock.lock(); defer { thumbLock.unlock() }
        return thumbCache[key]
    }

    func storeThumb(_ key: String, _ image: NSImage) {
        thumbLock.lock(); thumbCache[key] = image; thumbLock.unlock()
    }

    func updateTitle(_ rows: [PrinterRow]) {
        let printing = rows.filter { $0.state == "printing" }.count
        statusItem.button?.title = printing > 0 ? "Printers \(printing)" : "Printers"
    }

    func render(_ rows: [PrinterRow], note: String?) {
        stack.arrangedSubviews.forEach {
            stack.removeArrangedSubview($0)
            $0.removeFromSuperview()
        }
        if let note {
            stack.addArrangedSubview(label(note, size: 12, weight: .regular, color: NSColor(calibratedWhite: 0.8, alpha: 1)))
        }
        let cards = NSStackView()
        cards.orientation = .horizontal
        cards.alignment = .top
        cards.spacing = 10
        for row in rows {
            cards.addArrangedSubview(card(row))
        }
        stack.addArrangedSubview(cards)
        let printing = rows.filter { $0.state == "printing" }.count
        statusItem.button?.title = printing > 0 ? "Printers \(printing)" : "Printers"
        var frame = panel.frame
        let screenW = (statusItem.button?.window?.screen ?? NSScreen.main)?.visibleFrame.width ?? 1200
        frame.size.width = min(screenW - 16, CGFloat(max(340, rows.count * 320 + 24)))
        frame.size.height = 340
        panel.setFrame(frame, display: true)
        if panel.isVisible { positionPanel() }
    }

    func card(_ row: PrinterRow) -> NSView {
        let card = NSView()
        card.wantsLayer = true
        card.layer?.backgroundColor = NSColor(calibratedWhite: 0.13, alpha: 1).cgColor
        card.layer?.cornerRadius = 10
        card.translatesAutoresizingMaskIntoConstraints = false
        card.widthAnchor.constraint(equalToConstant: 308).isActive = true

        let col = NSStackView()
        col.orientation = .vertical
        col.alignment = .leading
        col.spacing = 6
        col.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(col)
        NSLayoutConstraint.activate([
            col.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 10),
            col.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -10),
            col.topAnchor.constraint(equalTo: card.topAnchor, constant: 10),
            col.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -10)
        ])

        let header = NSStackView()
        header.orientation = .horizontal
        header.alignment = .centerY
        header.spacing = 6
        let names = NSStackView()
        names.orientation = .vertical
        names.alignment = .leading
        names.spacing = 0
        names.addArrangedSubview(label(row.brand, size: 9, weight: .semibold, color: NSColor(calibratedWhite: 0.62, alpha: 1)))
        names.addArrangedSubview(label(row.name, size: 15, weight: .semibold, color: .white))
        header.addArrangedSubview(names)
        header.addArrangedSubview(NSView())
        header.addArrangedSubview(badge(statusLabel(row), color: statusColor(row)))
        col.addArrangedSubview(header)
        header.widthAnchor.constraint(equalTo: col.widthAnchor).isActive = true

        let stats = NSStackView()
        stats.orientation = .horizontal
        stats.distribution = .fillEqually
        stats.spacing = 4
        stats.addArrangedSubview(stat("Hotend", row.nozzle))
        stats.addArrangedSubview(stat("Bed", row.bed))
        stats.addArrangedSubview(stat("Layer", row.layer))
        stats.addArrangedSubview(stat("Filament", row.filament))
        col.addArrangedSubview(stats)
        stats.widthAnchor.constraint(equalTo: col.widthAnchor).isActive = true

        let mid = NSStackView()
        mid.orientation = .horizontal
        mid.alignment = .centerY
        mid.spacing = 8
        mid.addArrangedSubview(picture(row.thumb, width: 92, height: 92, empty: "No preview"))
        let right = NSStackView()
        right.orientation = .vertical
        right.alignment = .leading
        right.spacing = 3
        right.addArrangedSubview(label(row.filename.isEmpty ? "—" : row.filename, size: 10, weight: .regular, color: NSColor(calibratedWhite: 0.78, alpha: 1)))
        let pct = String(format: "%.1f%%", row.progress * 100)
        right.addArrangedSubview(label("\(row.remaining)    \(pct)", size: 13, weight: .semibold, color: .white))
        right.addArrangedSubview(progressBar(row.progress))
        right.addArrangedSubview(label("Elapsed  \(row.elapsed)", size: 10, weight: .regular, color: NSColor(calibratedWhite: 0.7, alpha: 1)))
        right.addArrangedSubview(label("Est. done  \(row.done)", size: 10, weight: .regular, color: NSColor(calibratedWhite: 0.7, alpha: 1)))
        mid.addArrangedSubview(right)
        col.addArrangedSubview(mid)

        if !row.heads.isEmpty {
            let slots = NSStackView()
            slots.orientation = .horizontal
            slots.spacing = 6
            slots.distribution = .fillEqually
            for (i, head) in row.heads.enumerated() {
                slots.addArrangedSubview(slotView(index: i + 1, head: head))
            }
            col.addArrangedSubview(slots)
            slots.widthAnchor.constraint(equalTo: col.widthAnchor).isActive = true
        }
        return card
    }

    func statusLabel(_ row: PrinterRow) -> String {
        if !row.online { return "OFFLINE" }
        switch row.state {
        case "printing": return "PRINTING"
        case "paused": return "PAUSED"
        case "standby", "idle": return "IDLE"
        case "complete": return "COMPLETE"
        case "cancelled": return "CANCELLED"
        case "error": return "ERROR"
        default:
            let text = row.state.uppercased()
            return text.isEmpty ? "IDLE" : text
        }
    }

    func statusColor(_ row: PrinterRow) -> NSColor {
        if !row.online { return NSColor(calibratedWhite: 0.35, alpha: 1) }
        switch row.state {
        case "printing": return NSColor(calibratedRed: 0.15, green: 0.62, blue: 0.55, alpha: 1)
        case "standby", "idle": return NSColor(calibratedRed: 0.25, green: 0.55, blue: 0.85, alpha: 1)
        case "paused": return NSColor(calibratedRed: 0.75, green: 0.55, blue: 0.15, alpha: 1)
        case "error", "cancelled": return NSColor(calibratedRed: 0.75, green: 0.25, blue: 0.25, alpha: 1)
        default: return NSColor(calibratedWhite: 0.35, alpha: 1)
        }
    }

    func stat(_ title: String, _ value: String) -> NSView {
        let box = NSStackView()
        box.orientation = .vertical
        box.alignment = .leading
        box.spacing = 1
        box.addArrangedSubview(label(title, size: 9, weight: .regular, color: NSColor(calibratedWhite: 0.55, alpha: 1)))
        box.addArrangedSubview(label(value, size: 12, weight: .semibold, color: .white))
        return box
    }

    func badge(_ text: String, color: NSColor) -> NSView {
        let f = label(text, size: 10, weight: .bold, color: .white)
        let wrap = NSView()
        wrap.wantsLayer = true
        wrap.layer?.backgroundColor = color.cgColor
        wrap.layer?.cornerRadius = 8
        f.translatesAutoresizingMaskIntoConstraints = false
        wrap.addSubview(f)
        NSLayoutConstraint.activate([
            f.leadingAnchor.constraint(equalTo: wrap.leadingAnchor, constant: 8),
            f.trailingAnchor.constraint(equalTo: wrap.trailingAnchor, constant: -8),
            f.topAnchor.constraint(equalTo: wrap.topAnchor, constant: 3),
            f.bottomAnchor.constraint(equalTo: wrap.bottomAnchor, constant: -3)
        ])
        return wrap
    }

    func progressBar(_ progress: Double) -> NSView {
        let bar = NSView()
        bar.wantsLayer = true
        bar.layer?.backgroundColor = NSColor(calibratedWhite: 0.22, alpha: 1).cgColor
        bar.layer?.cornerRadius = 3
        bar.translatesAutoresizingMaskIntoConstraints = false
        bar.heightAnchor.constraint(equalToConstant: 6).isActive = true
        bar.widthAnchor.constraint(equalToConstant: 170).isActive = true
        let fill = NSView()
        fill.wantsLayer = true
        fill.layer?.backgroundColor = NSColor(calibratedRed: 0.25, green: 0.75, blue: 0.55, alpha: 1).cgColor
        fill.layer?.cornerRadius = 3
        fill.translatesAutoresizingMaskIntoConstraints = false
        bar.addSubview(fill)
        let clamped = max(0, min(1, progress))
        NSLayoutConstraint.activate([
            fill.leadingAnchor.constraint(equalTo: bar.leadingAnchor),
            fill.topAnchor.constraint(equalTo: bar.topAnchor),
            fill.bottomAnchor.constraint(equalTo: bar.bottomAnchor),
            fill.widthAnchor.constraint(equalTo: bar.widthAnchor, multiplier: CGFloat(clamped))
        ])
        return bar
    }

    func slotView(index: Int, head: HeadSlot) -> NSView {
        let wrap = NSView()
        wrap.wantsLayer = true
        wrap.layer?.cornerRadius = 6
        wrap.layer?.borderWidth = head.active ? 1.5 : 0
        wrap.layer?.borderColor = NSColor.white.cgColor
        wrap.layer?.backgroundColor = NSColor(calibratedWhite: 0.17, alpha: 1).cgColor
        wrap.translatesAutoresizingMaskIntoConstraints = false
        wrap.heightAnchor.constraint(equalToConstant: 36).isActive = true

        let dot = NSView()
        dot.wantsLayer = true
        dot.layer?.cornerRadius = 8
        dot.layer?.backgroundColor = color(from: head.loaded ? head.hex : "#333333").cgColor
        dot.layer?.borderWidth = 1
        dot.layer?.borderColor = NSColor(calibratedWhite: 0.7, alpha: 1).cgColor
        dot.translatesAutoresizingMaskIntoConstraints = false

        let title = head.loaded ? "\(index) \(head.material)" : "\(index) Empty"
        let sub = head.active ? "Active" : (head.loaded ? "Loaded" : "")
        let text = NSStackView()
        text.orientation = .vertical
        text.alignment = .leading
        text.spacing = 0
        text.addArrangedSubview(label(title, size: 9, weight: .semibold, color: .white))
        if !sub.isEmpty {
            text.addArrangedSubview(label(sub, size: 8, weight: .regular, color: NSColor(calibratedWhite: 0.7, alpha: 1)))
        }
        text.translatesAutoresizingMaskIntoConstraints = false
        wrap.addSubview(dot)
        wrap.addSubview(text)
        NSLayoutConstraint.activate([
            dot.leadingAnchor.constraint(equalTo: wrap.leadingAnchor, constant: 5),
            dot.centerYAnchor.constraint(equalTo: wrap.centerYAnchor),
            dot.widthAnchor.constraint(equalToConstant: 16),
            dot.heightAnchor.constraint(equalToConstant: 16),
            text.leadingAnchor.constraint(equalTo: dot.trailingAnchor, constant: 4),
            text.centerYAnchor.constraint(equalTo: wrap.centerYAnchor),
            text.trailingAnchor.constraint(lessThanOrEqualTo: wrap.trailingAnchor, constant: -3)
        ])
        return wrap
    }

    func color(from hex: String) -> NSColor {
        let s = hex.trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
        if s.count == 6, let n = Int(s, radix: 16) {
            return NSColor(
                calibratedRed: CGFloat((n >> 16) & 0xff) / 255,
                green: CGFloat((n >> 8) & 0xff) / 255,
                blue: CGFloat(n & 0xff) / 255,
                alpha: 1
            )
        }
        return NSColor.gray
    }

    func picture(_ image: NSImage?, width: CGFloat, height: CGFloat, empty: String) -> NSView {
        let view = NSImageView(frame: NSRect(x: 0, y: 0, width: width, height: height))
        view.imageScaling = .scaleProportionallyUpOrDown
        view.wantsLayer = true
        view.layer?.backgroundColor = NSColor(calibratedWhite: 0.05, alpha: 1).cgColor
        view.layer?.cornerRadius = 6
        view.layer?.masksToBounds = true
        view.translatesAutoresizingMaskIntoConstraints = false
        view.widthAnchor.constraint(equalToConstant: width).isActive = true
        view.heightAnchor.constraint(equalToConstant: height).isActive = true
        if let image {
            view.image = image
        } else {
            let placeholder = label(empty, size: 10, weight: .regular, color: NSColor(calibratedWhite: 0.55, alpha: 1))
            placeholder.alignment = .center
            placeholder.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(placeholder)
            NSLayoutConstraint.activate([
                placeholder.centerXAnchor.constraint(equalTo: view.centerXAnchor),
                placeholder.centerYAnchor.constraint(equalTo: view.centerYAnchor)
            ])
        }
        return view
    }

    func label(_ text: String, size: CGFloat, weight: NSFont.Weight, color: NSColor) -> NSTextField {
        let f = NSTextField(labelWithString: text)
        f.font = NSFont.systemFont(ofSize: size, weight: weight)
        f.textColor = color
        f.lineBreakMode = .byTruncatingMiddle
        f.maximumNumberOfLines = 1
        return f
    }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.run()
