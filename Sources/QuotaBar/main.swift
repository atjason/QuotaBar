import AppKit
import ServiceManagement
import QuotaCore

private let panelWidth: CGFloat = 254

private func alertColor(for level: QuotaLevel) -> NSColor {
    switch level {
    case .healthy: return .systemGreen
    case .warning: return .systemOrange
    case .critical: return .systemRed
    case .unknown: return .secondaryLabelColor
    }
}

private let approachingResetColor = NSColor(name: nil) { appearance in
    var resolved: NSColor = .secondaryLabelColor
    appearance.performAsCurrentDrawingAppearance {
        let base = NSColor.secondaryLabelColor.usingColorSpace(.sRGB) ?? .secondaryLabelColor
        let green = NSColor.systemGreen.usingColorSpace(.sRGB) ?? .systemGreen
        resolved = base.blended(withFraction: 0.48, of: green) ?? .systemGreen
    }
    return resolved
}

private func resetTextColor(for proximity: ResetProximity) -> NSColor {
    switch proximity {
    case .imminent: return .systemGreen
    case .approaching: return approachingResetColor
    case .normal: return .secondaryLabelColor
    }
}

private func resetToolTip(for row: Quota, now: Date = Date()) -> String {
    guard let reset = row.reset else { return "Reset unknown" }
    guard reset.timeIntervalSince(now) > 0 else { return "Reset due" }
    let countdown = Parse.countdown(reset, now: now)
    if row.shortWindow == "1w" {
        return "Resets in \(countdown)"
    }
    return "Resets at \(Parse.resetTime(reset)) (\(countdown))"
}

private func makeGaugeImage(percent: Double?, level: QuotaLevel) -> NSImage {
    let size = NSSize(width: 21, height: 21)
    let image = NSImage(size: size, flipped: false) { rect in
        let center = CGPoint(x: rect.midX, y: rect.midY - 1.1)
        let radius: CGFloat = 7.9
        let startDeg: CGFloat = 210.0
        let sweepDeg: CGFloat = 240.0
        let deg2rad: (CGFloat) -> CGFloat = { $0 * .pi / 180.0 }

        guard let ctx = NSGraphicsContext.current?.cgContext else { return false }
        ctx.setAllowsAntialiasing(true)
        ctx.setShouldAntialias(true)

        // Track arc
        ctx.saveGState()
        ctx.setLineCap(.round)
        ctx.setLineWidth(1.5)
        ctx.setStrokeColor(NSColor.labelColor.withAlphaComponent(0.24).cgColor)
        ctx.addArc(center: center, radius: radius, startAngle: deg2rad(startDeg), endAngle: deg2rad(startDeg - sweepDeg), clockwise: true)
        ctx.strokePath()
        ctx.restoreGState()

        let color = alertColor(for: level)
        if let raw = percent {
            let clamped = min(100, max(0, raw))
            if clamped > 0 {
                let endDeg = startDeg - sweepDeg * CGFloat(clamped / 100.0)
                ctx.saveGState()
                ctx.setLineCap(.round)
                ctx.setLineWidth(1.65)
                ctx.setStrokeColor(color.cgColor)
                ctx.addArc(center: center, radius: radius, startAngle: deg2rad(startDeg), endAngle: deg2rad(endDeg), clockwise: true)
                ctx.strokePath()
                ctx.restoreGState()
            }
        }

        // Needle pointing to current quota position (or 50% when unknown)
        let needleFraction = percent.map { min(100, max(0, $0)) / 100.0 } ?? 0.5
        let needleAngle = deg2rad(startDeg - sweepDeg * CGFloat(needleFraction))
        let needleLen: CGFloat = radius - 1.6
        let tip = CGPoint(x: center.x + cos(needleAngle) * needleLen, y: center.y + sin(needleAngle) * needleLen)

        ctx.saveGState()
        ctx.setLineCap(.round)
        ctx.setLineWidth(1.45)
        ctx.setStrokeColor((percent != nil ? NSColor.labelColor : NSColor.secondaryLabelColor).cgColor)
        ctx.move(to: center)
        ctx.addLine(to: tip)
        ctx.strokePath()

        // Center hub
        let hubRadius: CGFloat = 1.6
        ctx.setFillColor((percent != nil ? color : NSColor.secondaryLabelColor).cgColor)
        ctx.fillEllipse(in: CGRect(x: center.x - hubRadius, y: center.y - hubRadius, width: hubRadius * 2, height: hubRadius * 2))
        ctx.restoreGState()

        return true
    }
    image.isTemplate = false
    return image
}

private final class ProgressBarView: NSView {
    let percent: Double?
    let fillColor: NSColor

    init(frame: NSRect, percent: Double?, fillColor: NSColor) {
        self.percent = percent
        self.fillColor = fillColor
        super.init(frame: frame)
    }
    required init?(coder: NSCoder) { nil }

    override func draw(_ dirtyRect: NSRect) {
        let radius = bounds.height / 2
        let track = NSBezierPath(roundedRect: bounds, xRadius: radius, yRadius: radius)
        NSColor.labelColor.withAlphaComponent(0.15).setFill()
        track.fill()

        guard let percent else { return }
        let clamped = min(100, max(0, percent))
        guard clamped > 0 else { return }
        let fillWidth = max(bounds.height, bounds.width * CGFloat(clamped / 100.0))
        let fillRect = NSRect(x: 0, y: 0, width: min(bounds.width, fillWidth), height: bounds.height)
        let fillPath = NSBezierPath(roundedRect: fillRect, xRadius: radius, yRadius: radius)
        fillColor.setFill()
        fillPath.fill()
    }
}

private final class SectionHeaderView: NSView {
    let rightLabel: NSTextField

    init(title: String, rightText: String, stale: Bool) {
        let right = NSTextField(labelWithString: rightText)
        self.rightLabel = right
        super.init(frame: NSRect(x: 0, y: 0, width: panelWidth, height: 22))

        let left = NSTextField(labelWithString: title)
        left.font = .systemFont(ofSize: 13, weight: .semibold)
        left.textColor = .labelColor
        left.frame = NSRect(x: 14, y: 2, width: 120, height: 18)
        addSubview(left)

        right.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        right.textColor = stale ? .systemOrange : .secondaryLabelColor
        right.alignment = .right
        right.frame = NSRect(x: 134, y: 3, width: panelWidth - 148, height: 16)
        addSubview(right)
    }
    required init?(coder: NSCoder) { nil }
}

private final class QuotaRowView: NSView {
    let resetLabel: NSTextField?

    init(row: Quota, config: Config, showReset: Bool, now: Date = Date()) {
        if showReset {
            let reset = NSTextField(labelWithString: "")
            reset.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
            reset.alignment = .right
            reset.frame = NSRect(x: 196, y: 3.5, width: 44, height: 15)
            self.resetLabel = reset
        } else {
            self.resetLabel = nil
        }
        super.init(frame: NSRect(x: 0, y: 0, width: panelWidth, height: 22))

        let level = QuotaLevel.forPercent(row.remaining, healthy: config.greenThreshold, warning: config.orangeThreshold)
        let color = alertColor(for: level)

        let win = NSTextField(labelWithString: row.shortWindow)
        win.font = .systemFont(ofSize: 12, weight: .medium)
        win.textColor = .labelColor
        win.frame = NSRect(x: 14, y: 3, width: 24, height: 16)
        addSubview(win)

        let bar = ProgressBarView(frame: NSRect(x: 44, y: 7.5, width: 106, height: 7), percent: row.remaining, fillColor: color)
        addSubview(bar)

        let pctText = row.remaining.map { String(format: "%.0f%%", $0) } ?? "N/A"
        let pct = NSTextField(labelWithString: pctText)
        pct.font = .monospacedDigitSystemFont(ofSize: 12, weight: .medium)
        pct.textColor = .labelColor
        pct.alignment = .right
        pct.frame = NSRect(x: 156, y: 3, width: 36, height: 16)
        addSubview(pct)

        if let resetLabel {
            updateReset(for: row, now: now)
            addSubview(resetLabel)
        }
    }
    required init?(coder: NSCoder) { nil }

    func updateReset(for row: Quota, now: Date = Date()) {
        guard let resetLabel else { return }
        resetLabel.stringValue = row.shortWindow == "1w" ? Parse.weeklyResetTime(row.reset, now: now) : Parse.resetTime(row.reset)
        resetLabel.textColor = resetTextColor(for: ResetProximity.forQuota(row, now: now))
        resetLabel.toolTip = resetToolTip(for: row, now: now)
    }
}

private final class StatusTextView: NSView {
    init(text: String, isError: Bool = false) {
        let label = NSTextField(wrappingLabelWithString: text)
        label.font = .systemFont(ofSize: 11)
        label.textColor = isError ? .systemOrange : .secondaryLabelColor
        label.preferredMaxLayoutWidth = panelWidth - 28
        let measured = label.fittingSize
        let height = max(18, ceil(measured.height) + 4)
        super.init(frame: NSRect(x: 0, y: 0, width: panelWidth, height: height))
        label.frame = NSRect(x: 14, y: 2, width: panelWidth - 28, height: height - 4)
        addSubview(label)
    }
    required init?(coder: NSCoder) { nil }
}

private final class SeparatorRowView: NSView {
    init() {
        super.init(frame: NSRect(x: 0, y: 0, width: panelWidth, height: 9))
        let line = NSBox(frame: NSRect(x: 14, y: 4, width: panelWidth - 28, height: 1))
        line.boxType = .separator
        addSubview(line)
    }
    required init?(coder: NSCoder) { nil }
}

private final class RefreshPillButton: NSButton {
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        isBordered = false
        wantsLayer = false
    }
    required init?(coder: NSCoder) { nil }

    override func draw(_ dirtyRect: NSRect) {
        let rect = bounds.insetBy(dx: 0.5, dy: 0.5)
        let path = NSBezierPath(roundedRect: rect, xRadius: 5.5, yRadius: 5.5)

        let fillAlpha: CGFloat = !isEnabled ? 0.03 : (isHighlighted ? 0.14 : 0.06)
        NSColor.labelColor.withAlphaComponent(fillAlpha).setFill()
        path.fill()

        let strokeAlpha: CGFloat = !isEnabled ? 0.14 : 0.24
        NSColor.labelColor.withAlphaComponent(strokeAlpha).setStroke()
        path.lineWidth = 1
        path.stroke()

        let textColor = isEnabled ? NSColor.labelColor : NSColor.secondaryLabelColor
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 11.5, weight: .medium),
            .foregroundColor: textColor
        ]
        let str = NSAttributedString(string: title, attributes: attrs)
        let size = str.size()
        let origin = CGPoint(x: (bounds.width - size.width) / 2, y: (bounds.height - size.height) / 2)
        str.draw(at: origin)
    }
}

private final class FooterRowView: NSView {
    let refreshButton: RefreshPillButton

    init(refreshing: Bool, target: AnyObject, refreshAction: Selector, settingsAction: Selector, quitAction: Selector) {
        let iconSize: CGFloat = 22
        let iconGap: CGFloat = 6
        let quitX = panelWidth - 14 - iconSize
        let settingsX = quitX - iconGap - iconSize
        let refreshWidth = settingsX - 10 - 14

        let refresh = RefreshPillButton(frame: NSRect(x: 14, y: 1, width: refreshWidth, height: 24))
        refresh.title = refreshing ? "Refreshing…" : "Refresh"
        refresh.target = target
        refresh.action = refreshAction
        refresh.toolTip = "Refresh Now (R)"
        refresh.isEnabled = !refreshing
        self.refreshButton = refresh

        let settings = NSButton(frame: NSRect(x: settingsX, y: 2, width: iconSize, height: iconSize))
        settings.title = ""
        settings.isBordered = false
        settings.target = target
        settings.action = settingsAction
        settings.image = NSImage(systemSymbolName: "gearshape", accessibilityDescription: "Settings")
        settings.imagePosition = .imageOnly
        settings.contentTintColor = .secondaryLabelColor
        settings.toolTip = "Settings (S)"

        let quit = NSButton(frame: NSRect(x: quitX, y: 2, width: iconSize, height: iconSize))
        quit.title = ""
        quit.isBordered = false
        quit.target = target
        quit.action = quitAction
        quit.image = NSImage(systemSymbolName: "power", accessibilityDescription: "Quit")
        quit.imagePosition = .imageOnly
        quit.contentTintColor = .secondaryLabelColor
        quit.toolTip = "Quit (⌘Q)"

        super.init(frame: NSRect(x: 0, y: 0, width: panelWidth, height: 28))
        addSubview(refresh)
        addSubview(settings)
        addSubview(quit)
    }
    required init?(coder: NSCoder) { nil }

    func setRefreshing(_ refreshing: Bool) {
        refreshButton.title = refreshing ? "Refreshing…" : "Refresh"
        refreshButton.isEnabled = !refreshing
        refreshButton.needsDisplay = true
    }
}

@MainActor final class App: NSObject, NSApplicationDelegate, NSPopoverDelegate, NSWindowDelegate {
    let directory = URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("quotabar", isDirectory: true)
    var config = Config()
    var http: HTTP!
    var snapshots: [String: Snapshot] = [:]
    var errors: [String: String] = [:]
    var lastCodexAttempt: Date?
    var lastAgyAttempt: Date?
    var refreshingCodex = false
    var refreshingGoogle = false
    var refreshing: Bool { refreshingCodex || refreshingGoogle }
    var status: NSStatusItem!
    var popover: NSPopover?
    var codexTimer: Timer?
    var agyTimer: Timer?
    var displayTimer: Timer?
    var window: NSWindow?
    var themeControl: NSSegmentedControl?
    var iconSourcePopup: NSPopUpButton?
    var advancedToggleButton: NSButton?
    var advancedStack: NSStackView?
    var agyPath: NSTextField?
    var authPath: NSTextField?
    var proxy: NSButton?
    var port: NSTextField?
    var startup: NSButton?
    var settingsMessage: NSTextField?
    private var headerUpdates: [(SectionHeaderView, String)] = []
    private var resetUpdates: [(QuotaRowView, Quota)] = []
    private var footerRowView: FooterRowView?
    private var keyMonitor: Any?
    var configURL: URL { directory.appendingPathComponent("config.json") }
    var cacheURL: URL { directory.appendingPathComponent("cache.json") }

    func applicationDidFinishLaunching(_ notification: Notification) {
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            if FileManager.default.fileExists(atPath: configURL.path) {
                config = try JSONDecoder().decode(Config.self, from: Data(contentsOf: configURL))
            } else {
                try write(config, to: configURL)
            }
        } catch {
            errors["Settings"] = "Could not read or create configuration. Check ~/quotabar/config.json."
        }
        config.normalize()
        http = HTTP(config)
        setupMainMenu()
        if let d = try? Data(contentsOf: cacheURL), let s = try? JSONDecoder().decode([String: Snapshot].self, from: d) {
            snapshots = s
            for key in s.keys { errors[key] = "Cached data; awaiting refresh" }
        }

        status = NSStatusBar.system.statusItem(withLength: 26)
        status.button?.target = self
        status.button?.action = #selector(togglePopover(_:))
        updateIcon()

        if config.launchAtLogin, SMAppService.mainApp.status == .notRegistered {
            do { try SMAppService.mainApp.register() }
            catch { errors["Startup"] = "Login item registration failed; check System Settings." }
        }

        let ct = Timer(timeInterval: TimeInterval(config.codexRefreshSeconds), target: self, selector: #selector(backgroundRefreshCodex(_:)), userInfo: nil, repeats: true)
        ct.tolerance = 30
        RunLoop.main.add(ct, forMode: .common)
        codexTimer = ct

        let at = Timer(timeInterval: TimeInterval(config.agyRefreshSeconds), target: self, selector: #selector(backgroundRefreshAgy(_:)), userInfo: nil, repeats: true)
        at.tolerance = 60
        RunLoop.main.add(at, forMode: .common)
        agyTimer = at

        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(woke(_:)), name: NSWorkspace.didWakeNotification, object: nil)
        refreshAll()
    }

    func write<T: Encodable>(_ value: T, to path: URL) throws {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        try e.encode(value).write(to: path, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: path.path)
    }

    @objc func backgroundRefreshCodex(_ timer: Timer) { refreshCodex() }
    @objc func backgroundRefreshAgy(_ timer: Timer) { refreshAntigravity() }

    @objc func woke(_ notification: Notification) {
        let now = Date()
        if lastCodexAttempt.map({ now.timeIntervalSince($0) >= TimeInterval(config.codexRefreshSeconds) }) ?? true {
            refreshCodex()
        }
        if lastAgyAttempt.map({ now.timeIntervalSince($0) >= TimeInterval(config.agyRefreshSeconds) }) ?? true {
            refreshAntigravity()
        }
    }

    @objc func refreshNow() { refreshAll() }

    func refreshAll() {
        refreshCodex()
        refreshAntigravity()
    }

    func refreshCodex() {
        guard !refreshingCodex else { return }
        refreshingCodex = true
        lastCodexAttempt = Date()
        footerRowView?.setRefreshing(true)
        let c = config, h = http!
        Task {
            let res = await result { try await CodexProvider.fetch(c, h) }
            apply(res, name: "Codex")
            persistCache()
            refreshingCodex = false
            updateIcon()
            refreshPopoverContent()
        }
    }

    func refreshAntigravity() {
        guard !refreshingGoogle else { return }
        refreshingGoogle = true
        lastAgyAttempt = Date()
        footerRowView?.setRefreshing(true)
        let c = config
        Task {
            let res = await result { try await AntigravityProvider.fetch(c) }
            apply(res, name: "Google")
            persistCache()
            refreshingGoogle = false
            updateIcon()
            refreshPopoverContent()
        }
    }

    private func persistCache() {
        do {
            try write(snapshots, to: cacheURL)
            errors.removeValue(forKey: "Cache")
        } catch {
            errors["Cache"] = "Could not save last known quota"
        }
    }

    private func result(_ block: () async throws -> Snapshot) async -> Result<Snapshot, Error> {
        do { return .success(try await block()) } catch { return .failure(error) }
    }

    private func apply(_ result: Result<Snapshot, Error>, name: String) {
        switch result {
        case .success(let s):
            snapshots[name] = s
            errors.removeValue(forKey: name)
        case .failure(let e):
            errors[name] = safe(e)
        }
    }

    private func safe(_ e: Error) -> String {
        if let e = e as? Failure { return e.localizedDescription }
        if let e = e as? URLError { return "Network error (\(e.errorCode))" }
        return "Request or configuration error (\((e as NSError).code))"
    }

    func updateIcon() {
        let value = Parse.gaugeValue(source: config.iconSource, snapshots: snapshots, errors: errors, config: config)
        let level = QuotaLevel.forPercent(value, healthy: config.greenThreshold, warning: config.orangeThreshold)
        status.button?.image = makeGaugeImage(percent: value, level: level)
        status.button?.needsDisplay = true
        if let value {
            status.button?.toolTip = String(format: "QuotaBar — %@: %.0f%%", config.iconSource.displayName, value)
        } else {
            status.button?.toolTip = "QuotaBar — \(config.iconSource.displayName): N/A"
        }
    }

    @objc func togglePopover(_ sender: AnyObject?) {
        if let popover, popover.isShown {
            popover.performClose(sender)
            return
        }
        guard let button = status.button else { return }
        let pop = NSPopover()
        pop.behavior = .transient
        pop.animates = false
        let popAppearance = resolvedPopoverAppearance(for: config.theme)
        pop.appearance = popAppearance
        pop.delegate = self

        let vc = NSViewController()
        let panelView = buildPanelView()
        panelView.appearance = popAppearance
        vc.view = panelView
        pop.contentViewController = vc
        pop.contentSize = panelView.frame.size
        popover = pop

        pop.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        vc.view.window?.appearance = popAppearance
        NSApp.activate(ignoringOtherApps: true)
        vc.view.window?.makeKey()

        let timer = Timer(timeInterval: 30, target: self, selector: #selector(updateRelativeTimes(_:)), userInfo: nil, repeats: true)
        timer.tolerance = 3
        RunLoop.main.add(timer, forMode: .common)
        displayTimer = timer

        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, self.popover?.isShown == true else { return event }
            let mods = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            let key = event.charactersIgnoringModifiers?.lowercased()
            if mods.subtracting([.shift, .capsLock]).isEmpty {
                switch key {
                case "r":
                    self.refreshNow()
                    return nil
                case "s":
                    self.showSettings()
                    return nil
                default:
                    break
                }
            }
            if mods.subtracting(.capsLock) == .command, key == "q" {
                self.quit()
                return nil
            }
            return event
        }
    }

    func popoverDidClose(_ notification: Notification) {
        displayTimer?.invalidate()
        displayTimer = nil
        if let monitor = keyMonitor {
            NSEvent.removeMonitor(monitor)
            keyMonitor = nil
        }
        headerUpdates.removeAll()
        resetUpdates.removeAll()
        footerRowView = nil
        popover = nil
    }

    @objc func updateRelativeTimes(_ timer: Timer) {
        let now = Date()
        for (header, providerKey) in headerUpdates {
            let (text, stale) = headerTimeStatus(for: providerKey)
            header.rightLabel.stringValue = text
            header.rightLabel.textColor = stale ? .systemOrange : .secondaryLabelColor
        }
        for (rowView, row) in resetUpdates {
            rowView.updateReset(for: row, now: now)
        }
    }

    private func headerTimeStatus(for providerKey: String) -> (String, Bool) {
        guard let s = snapshots[providerKey] else { return ("", false) }
        let maxAge = providerKey == "Codex" ? TimeInterval(config.codexRefreshSeconds * 2) : TimeInterval(config.agyRefreshSeconds * 2)
        let stale = errors[providerKey] != nil || Date().timeIntervalSince(s.captured) > maxAge
        let rel = Parse.relativeTime(s.captured)
        return (stale ? "Stale · \(rel)" : rel, stale)
    }

    private func sortedRows(_ rows: [Quota]) -> [Quota] {
        rows.sorted { a, b in
            let rank: (Quota) -> Int = { $0.shortWindow == "5h" ? 0 : $0.shortWindow == "1w" ? 1 : 2 }
            return rank(a) < rank(b)
        }
    }

    private func buildPanelView() -> NSView {
        var rows: [NSView] = []
        let now = Date()
        headerUpdates.removeAll(keepingCapacity: true)
        resetUpdates.removeAll(keepingCapacity: true)

        // 1. Codex
        let (codexTime, codexStale) = headerTimeStatus(for: "Codex")
        let codexHeader = SectionHeaderView(title: "Codex", rightText: codexTime, stale: codexStale)
        headerUpdates.append((codexHeader, "Codex"))
        rows.append(codexHeader)

        if let s = snapshots["Codex"] {
            for r in sortedRows(s.rows) {
                let rowView = QuotaRowView(row: r, config: config, showReset: true, now: now)
                resetUpdates.append((rowView, r))
                rows.append(rowView)
            }
            if let note = s.note { rows.append(StatusTextView(text: note)) }
        } else {
            rows.append(StatusTextView(text: "No quota data yet"))
        }
        if let e = errors["Codex"] { rows.append(StatusTextView(text: e, isError: true)) }
        rows.append(SeparatorRowView())

        // 2. Gemini
        let googleSnapshot = snapshots["Google"]
        let (googleTime, googleStale) = headerTimeStatus(for: "Google")

        let geminiHeader = SectionHeaderView(title: "Gemini", rightText: googleTime, stale: googleStale)
        headerUpdates.append((geminiHeader, "Google"))
        rows.append(geminiHeader)

        if let s = googleSnapshot {
            let geminiRows = sortedRows(s.rows.filter { Parse.group($0.family) == "Gemini" })
            if geminiRows.isEmpty {
                rows.append(StatusTextView(text: "Limits unavailable"))
            } else {
                for r in geminiRows {
                    let rowView = QuotaRowView(row: r, config: config, showReset: true, now: now)
                    resetUpdates.append((rowView, r))
                    rows.append(rowView)
                }
            }
        } else {
            rows.append(StatusTextView(text: "No quota data yet"))
        }
        rows.append(SeparatorRowView())

        // 3. Claude + GPT (no refresh time on header, no reset time on rows)
        rows.append(SectionHeaderView(title: "Claude + GPT", rightText: "", stale: false))

        if let s = googleSnapshot {
            let claudeRows = sortedRows(s.rows.filter { Parse.group($0.family) == "Claude + GPT" })
            if claudeRows.isEmpty {
                rows.append(StatusTextView(text: "Limits unavailable"))
            } else {
                for r in claudeRows {
                    rows.append(QuotaRowView(row: r, config: config, showReset: false))
                }
            }
            if let note = s.note { rows.append(StatusTextView(text: note)) }
        } else {
            rows.append(StatusTextView(text: "No quota data yet"))
        }
        if let e = errors["Google"] { rows.append(StatusTextView(text: e, isError: true)) }
        rows.append(SeparatorRowView())

        for key in errors.keys.sorted() where key != "Codex" && key != "Google" {
            rows.append(StatusTextView(text: errors[key]!, isError: true))
        }

        let footer = FooterRowView(
            refreshing: refreshing,
            target: self,
            refreshAction: #selector(refreshNow),
            settingsAction: #selector(showSettings),
            quitAction: #selector(quit)
        )
        footerRowView = footer
        rows.append(footer)

        let topPad: CGFloat = 10
        let bottomPad: CGFloat = 10
        let totalHeight = topPad + bottomPad + rows.reduce(0) { $0 + $1.frame.height }
        let container = NSView(frame: NSRect(x: 0, y: 0, width: panelWidth, height: totalHeight))
        var y = totalHeight - topPad
        for row in rows {
            y -= row.frame.height
            row.frame.origin = CGPoint(x: 0, y: y)
            container.addSubview(row)
        }
        return container
    }

    private func refreshPopoverContent() {
        guard let popover, popover.isShown, let vc = popover.contentViewController else { return }
        let popAppearance = resolvedPopoverAppearance(for: config.theme)
        let newView = buildPanelView()
        newView.appearance = popAppearance
        vc.view = newView
        popover.appearance = popAppearance
        vc.view.window?.appearance = popAppearance
        popover.contentSize = newView.frame.size
    }

    private func setupMainMenu() {
        let mainMenu = NSMenu()

        let appMenuItem = NSMenuItem()
        let appMenu = NSMenu()
        let quitItem = NSMenuItem(title: "Quit QuotaBar", action: #selector(quit), keyEquivalent: "q")
        quitItem.target = self
        appMenu.addItem(quitItem)
        appMenuItem.submenu = appMenu
        mainMenu.addItem(appMenuItem)

        let fileMenuItem = NSMenuItem()
        let fileMenu = NSMenu(title: "File")
        fileMenu.addItem(withTitle: "Close Window", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        fileMenuItem.submenu = fileMenu
        mainMenu.addItem(fileMenuItem)

        let editMenuItem = NSMenuItem()
        let editMenu = NSMenu(title: "Edit")
        editMenu.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editMenuItem.submenu = editMenu
        mainMenu.addItem(editMenuItem)

        NSApp.mainMenu = mainMenu
    }

    @objc func quit() {
        popover?.performClose(nil)
        NSApp.terminate(nil)
    }

    private func resolvedAppearance(for theme: AppTheme) -> NSAppearance? {
        switch theme {
        case .system: return nil
        case .light: return NSAppearance(named: .aqua)
        case .dark: return NSAppearance(named: .darkAqua)
        }
    }

    private func resolvedPopoverAppearance(for theme: AppTheme) -> NSAppearance? {
        resolvedAppearance(for: theme) ?? NSApp.effectiveAppearance
    }

    private func applyTheme(_ theme: AppTheme? = nil) {
        let target = theme ?? config.theme
        window?.appearance = resolvedAppearance(for: target)
        let popAppearance = resolvedPopoverAppearance(for: target)
        popover?.appearance = popAppearance
        popover?.contentViewController?.view.appearance = popAppearance
        popover?.contentViewController?.view.window?.appearance = popAppearance
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if let window {
            window.makeKeyAndOrderFront(nil)
            return true
        }
        return false
    }

    @objc func showSettings() {
        popover?.performClose(nil)
        if let window {
            window.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }

        let windowWidth: CGFloat = 440
        let fieldWidth: CGFloat = windowWidth - 44

        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: windowWidth, height: 220), styleMask: [.titled, .closable], backing: .buffered, defer: false)
        w.title = "QuotaBar Settings"
        w.isReleasedWhenClosed = false
        w.appearance = resolvedAppearance(for: config.theme)
        w.delegate = self

        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 10
        stack.translatesAutoresizingMaskIntoConstraints = false

        func addLabel(_ s: String, to target: NSStackView) {
            let l = NSTextField(labelWithString: s)
            l.font = .systemFont(ofSize: 12)
            target.addArrangedSubview(l)
        }
        func addField(_ value: String, placeholder: String, to target: NSStackView) -> NSTextField {
            let f = NSTextField(string: value)
            f.placeholderString = placeholder
            f.translatesAutoresizingMaskIntoConstraints = false
            target.addArrangedSubview(f)
            f.widthAnchor.constraint(equalToConstant: fieldWidth).isActive = true
            return f
        }

        let start = NSButton(checkboxWithTitle: "Launch at Login", target: nil, action: nil)
        start.state = config.launchAtLogin ? .on : .off
        startup = start
        stack.addArrangedSubview(start)

        addLabel("Appearance", to: stack)
        let themeSeg = NSSegmentedControl(labels: AppTheme.allCases.map(\.displayName), trackingMode: .selectOne, target: self, action: #selector(themeSelectionChanged(_:)))
        themeSeg.selectedSegment = AppTheme.allCases.firstIndex(of: config.theme) ?? 0
        themeSeg.translatesAutoresizingMaskIntoConstraints = false
        stack.addArrangedSubview(themeSeg)
        themeControl = themeSeg

        addLabel("Menu bar gauge", to: stack)
        let popup = NSPopUpButton(frame: .zero, pullsDown: false)
        for src in IconSource.allCases { popup.addItem(withTitle: src.displayName) }
        if let idx = IconSource.allCases.firstIndex(of: config.iconSource) { popup.selectItem(at: idx) }
        popup.translatesAutoresizingMaskIntoConstraints = false
        stack.addArrangedSubview(popup)
        popup.widthAnchor.constraint(equalToConstant: 240).isActive = true
        iconSourcePopup = popup

        let sep = NSBox()
        sep.boxType = .separator
        sep.translatesAutoresizingMaskIntoConstraints = false
        stack.addArrangedSubview(sep)
        sep.widthAnchor.constraint(equalToConstant: fieldWidth).isActive = true

        let disclosure = NSButton(frame: .zero)
        disclosure.bezelStyle = .disclosure
        disclosure.setButtonType(.pushOnPushOff)
        disclosure.title = ""
        disclosure.state = .off
        disclosure.target = self
        disclosure.action = #selector(toggleAdvancedSettings(_:))
        advancedToggleButton = disclosure

        let advancedTitle = NSButton(title: "Advanced Settings", target: self, action: #selector(toggleAdvancedSettings(_:)))
        advancedTitle.isBordered = false
        advancedTitle.font = .systemFont(ofSize: 12, weight: .medium)
        advancedTitle.contentTintColor = .labelColor

        let advancedHeader = NSStackView(views: [disclosure, advancedTitle])
        advancedHeader.orientation = .horizontal
        advancedHeader.alignment = .centerY
        advancedHeader.spacing = 4
        stack.addArrangedSubview(advancedHeader)

        let adv = NSStackView()
        adv.orientation = .vertical
        adv.alignment = .leading
        adv.spacing = 8
        adv.translatesAutoresizingMaskIntoConstraints = false
        adv.isHidden = true

        addLabel("Codex OAuth credentials (read-only)", to: adv)
        authPath = addField(config.codexAuthPath, placeholder: "~/.codex/auth.json or CODEX_HOME", to: adv)

        addLabel("Antigravity CLI path (agy)", to: adv)
        agyPath = addField(config.agyPath, placeholder: "Auto-detect (~/.local/bin/agy)", to: adv)

        let p = NSButton(checkboxWithTitle: "Use local HTTP proxy instead of system proxy", target: nil, action: nil)
        p.state = config.proxyMode == "localHTTP" ? .on : .off
        adv.addArrangedSubview(p)
        proxy = p

        port = addField(String(config.proxyPort), placeholder: "6152 (127.0.0.1)", to: adv)

        advancedStack = adv
        stack.addArrangedSubview(adv)

        let saveBtn = NSButton(title: "Save & Refresh", target: self, action: #selector(saveSettings))
        let msg = NSTextField(labelWithString: "")
        msg.font = .systemFont(ofSize: 11)
        msg.textColor = .secondaryLabelColor
        msg.lineBreakMode = .byTruncatingTail
        settingsMessage = msg

        let actionRow = NSStackView(views: [saveBtn, msg])
        actionRow.orientation = .horizontal
        actionRow.alignment = .centerY
        actionRow.spacing = 10
        stack.addArrangedSubview(actionRow)

        let content = NSView()
        content.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 22),
            stack.topAnchor.constraint(equalTo: content.topAnchor, constant: 18),
            stack.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -22),
            stack.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -18)
        ])
        w.contentView = content
        content.layoutSubtreeIfNeeded()
        w.setContentSize(NSSize(width: windowWidth, height: content.fittingSize.height))
        w.center()
        window = w
        w.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    @objc func themeSelectionChanged(_ sender: NSSegmentedControl) {
        let idx = sender.selectedSegment
        guard AppTheme.allCases.indices.contains(idx) else { return }
        let selected = AppTheme.allCases[idx]
        config.theme = selected
        applyTheme(selected)
        do {
            try write(config, to: configURL)
        } catch {
            settingsMessage?.textColor = .systemOrange
            settingsMessage?.stringValue = safe(error)
        }
    }

    @objc func toggleAdvancedSettings(_ sender: AnyObject?) {
        guard let adv = advancedStack, let w = window, let content = w.contentView else { return }
        let expand = adv.isHidden
        adv.isHidden = !expand
        advancedToggleButton?.state = expand ? .on : .off
        content.layoutSubtreeIfNeeded()
        let newContentSize = NSSize(width: w.contentLayoutRect.width, height: content.fittingSize.height)
        var frame = w.frameRect(forContentRect: NSRect(origin: .zero, size: newContentSize))
        frame.origin.x = w.frame.origin.x
        frame.origin.y = w.frame.maxY - frame.height
        w.setFrame(frame, display: true, animate: false)
    }

    func windowWillClose(_ notification: Notification) {
        window = nil
        themeControl = nil
        iconSourcePopup = nil
        advancedToggleButton = nil
        advancedStack = nil
        agyPath = nil
        authPath = nil
        proxy = nil
        port = nil
        startup = nil
        settingsMessage = nil
        applyTheme()
    }

    func save() throws {
        guard !refreshing else { throw Failure.message("Wait for the current refresh to finish.") }
        var next = config
        if let idx = themeControl?.selectedSegment, AppTheme.allCases.indices.contains(idx) {
            next.theme = AppTheme.allCases[idx]
        }
        if let idx = iconSourcePopup?.indexOfSelectedItem, IconSource.allCases.indices.contains(idx) {
            next.iconSource = IconSource.allCases[idx]
        }
        next.codexAuthPath = authPath?.stringValue.trimmingCharacters(in: .whitespacesAndNewlines) ?? config.codexAuthPath
        next.agyPath = agyPath?.stringValue.trimmingCharacters(in: .whitespacesAndNewlines) ?? config.agyPath
        next.proxyMode = proxy?.state == .on ? "localHTTP" : "system"
        guard let number = Int(port?.stringValue ?? "6152"), (1...65535).contains(number) else {
            throw Failure.message("Invalid proxy port")
        }
        next.proxyPort = number
        next.launchAtLogin = startup?.state == .on
        next.normalize()
        if next.agyPath != config.agyPath { snapshots.removeValue(forKey: "Google"); try write(snapshots, to: cacheURL) }
        if next.codexAuthPath != config.codexAuthPath { snapshots.removeValue(forKey: "Codex"); try write(snapshots, to: cacheURL) }
        try write(next, to: configURL)
        config = next
        applyTheme()
        http = HTTP(config)
        do {
            if config.launchAtLogin, SMAppService.mainApp.status == .notRegistered { try SMAppService.mainApp.register() }
            if !config.launchAtLogin, SMAppService.mainApp.status != .notRegistered { try SMAppService.mainApp.unregister() }
            errors.removeValue(forKey: "Startup")
            if config.launchAtLogin, SMAppService.mainApp.status == .requiresApproval {
                errors["Startup"] = "Login item requires approval in System Settings."
            }
        } catch {
            errors["Startup"] = "Login item could not be changed. Check System Settings."
        }
        updateIcon()
        refreshPopoverContent()
    }

    @objc func saveSettings() {
        do {
            try save()
            settingsMessage?.textColor = .secondaryLabelColor
            settingsMessage?.stringValue = "Saved. Refreshing…"
            refreshAll()
        } catch {
            settingsMessage?.textColor = .systemOrange
            settingsMessage?.stringValue = safe(error)
        }
    }
}

MainActor.assumeIsolated {
    let app = NSApplication.shared
    let delegate = App()
    app.setActivationPolicy(.accessory)
    app.delegate = delegate
    app.run()
}
