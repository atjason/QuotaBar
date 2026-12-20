import AppKit
import ServiceManagement
import QuotaCore

private let panelWidth: CGFloat = 264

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
    if row.shortWindow == "1w" {
        return "Resets at \(Parse.resetTime(reset, includeDate: true))"
    }
    guard reset.timeIntervalSince(now) > 0 else { return "Reset due" }
    let countdown = Parse.countdown(reset, now: now)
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
    private var spinner: NSProgressIndicator?

    init(title: String, rightText: String, stale: Bool, refreshing: Bool = false, toolTip: String? = nil) {
        let right = NSTextField(labelWithString: rightText)
        self.rightLabel = right
        super.init(frame: NSRect(x: 0, y: 0, width: panelWidth, height: 22))

        let left = NSTextField(labelWithString: title)
        left.font = .systemFont(ofSize: 13, weight: .semibold)
        left.textColor = .labelColor
        left.lineBreakMode = .byTruncatingMiddle
        left.toolTip = toolTip
        left.frame = NSRect(x: 14, y: 2, width: 134, height: 18)
        addSubview(left)

        right.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        right.textColor = stale ? .systemOrange : .secondaryLabelColor
        right.alignment = .right
        right.frame = NSRect(x: 150, y: 3, width: panelWidth - 164, height: 16)
        addSubview(right)

        if refreshing {
            setRefreshing(true)
        }
    }
    required init?(coder: NSCoder) { nil }

    func setRefreshing(_ refreshing: Bool) {
        rightLabel.isHidden = refreshing
        if refreshing {
            let indicator: NSProgressIndicator
            if let existing = spinner {
                indicator = existing
            } else {
                let s = NSProgressIndicator(frame: NSRect(x: panelWidth - 26, y: 5, width: 12, height: 12))
                s.style = .spinning
                s.controlSize = .mini
                s.isDisplayedWhenStopped = false
                s.toolTip = "Refreshing…"
                addSubview(s)
                spinner = s
                indicator = s
            }
            indicator.isHidden = false
            indicator.startAnimation(nil)
        } else if let spinner {
            spinner.stopAnimation(nil)
            spinner.isHidden = true
        }
    }
}

private final class SubSectionLabelView: NSView {
    init(title: String) {
        super.init(frame: NSRect(x: 0, y: 0, width: panelWidth, height: 18))
        let label = NSTextField(labelWithString: title)
        label.font = .systemFont(ofSize: 11, weight: .medium)
        label.textColor = .secondaryLabelColor
        label.frame = NSRect(x: 14, y: 1, width: panelWidth - 28, height: 15)
        addSubview(label)
    }
    required init?(coder: NSCoder) { nil }
}

private final class QuotaRowView: NSView {
    let resetLabel: NSTextField?

    init(row: Quota, config: Config, showReset: Bool, creditExpiration: Date? = nil, now: Date = Date()) {
        if showReset {
            let reset = NSTextField(labelWithString: "")
            reset.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
            reset.alignment = .right
            reset.frame = NSRect(x: 190, y: 3.5, width: panelWidth - 204, height: 15)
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

        let bar = ProgressBarView(frame: NSRect(x: 44, y: 7.5, width: 102, height: 7), percent: row.remaining, fillColor: color)
        addSubview(bar)

        let pctText = row.remaining.map { String(format: "%.0f%%", $0) } ?? "N/A"
        let pct = NSTextField(labelWithString: pctText)
        pct.font = .monospacedDigitSystemFont(ofSize: 12, weight: .medium)
        pct.textColor = .labelColor
        pct.alignment = .right
        pct.frame = NSRect(x: 150, y: 3, width: 36, height: 16)
        addSubview(pct)

        if let resetLabel {
            updateReset(for: row, creditExpiration: creditExpiration, now: now)
            addSubview(resetLabel)
        }
    }
    required init?(coder: NSCoder) { nil }

    func updateReset(for row: Quota, creditExpiration: Date? = nil, now: Date = Date()) {
        guard let resetLabel else { return }
        let reset = creditExpiration ?? row.reset
        if creditExpiration == nil, let reset, reset.timeIntervalSince(now) <= 0 {
            resetLabel.stringValue = "Reset due"
            resetLabel.textColor = .systemGreen
            resetLabel.toolTip = "Reset due (last reset at \(Parse.resetTime(reset, includeDate: row.shortWindow == "1w")))"
            return
        }
        let text = row.shortWindow == "1w" ? Parse.weeklyResetTime(reset, now: now) : Parse.resetTime(reset)
        let color = resetTextColor(for: ResetProximity.forQuota(row, resetOverride: creditExpiration, now: now))
        if let creditExpiration {
            let paragraph = NSMutableParagraphStyle()
            paragraph.alignment = .right
            resetLabel.attributedStringValue = NSAttributedString(string: text, attributes: [
                .font: NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .regular),
                .foregroundColor: color,
                .paragraphStyle: paragraph,
                .underlineStyle: NSUnderlineStyle.single.rawValue
            ])
            resetLabel.toolTip = "Full reset available until \(creditExpiration.formatted(date: .abbreviated, time: .shortened))"
            return
        }
        resetLabel.stringValue = text
        resetLabel.textColor = color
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
        settings.toolTip = "Settings (⌘, / S)"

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

private final class SettingsWindow: NSWindow {
    override func cancelOperation(_ sender: Any?) {
        performClose(sender)
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.keyCode == 53 && event.modifierFlags.intersection(.deviceIndependentFlagsMask).isEmpty {
            performClose(nil)
            return true
        }
        return super.performKeyEquivalent(with: event)
    }
}

@MainActor final class App: NSObject, NSApplicationDelegate, NSPopoverDelegate, NSWindowDelegate {
    let directory = URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("quotabar", isDirectory: true)
    var config = Config()
    var http: HTTP!
    var snapshots: [String: Snapshot] = [:]
    var errors: [String: String] = [:]
    var lastRefreshAttempt: Date?
    var refreshingCodex = false
    var refreshingAgySources: Set<AgySource> = []
    var activeAgyAccounts: [AgySource: String] = [:]
    var agySourceErrors: [AgySource: String] = [:]
    var refreshing: Bool { refreshingCodex || !refreshingAgySources.isEmpty }
    var status: NSStatusItem!
    var popover: NSPopover?
    var refreshTimer: Timer?
    var displayTimer: Timer?
    var window: NSWindow?
    var themeControl: NSSegmentedControl?
    var iconSourcePopup: NSPopUpButton?
    var refreshIntervalPopup: NSPopUpButton?
    var codexSwitch: NSSwitch?
    var agySwitch: NSSwitch?
    var agyPath: NSTextField?
    var agyRemoteHostsField: NSTextField?
    var authPath: NSTextField?
    var startup: NSButton?
    var saveButton: NSButton?
    var actionRow: NSStackView?
    var settingsMessage: NSTextField?
    private var headerUpdates: [(SectionHeaderView, String)] = []
    private var agyHeaderUpdates: [(header: SectionHeaderView, key: String, email: String?, snapshotSource: String?)] = []
    private var agyEmptyHeader: SectionHeaderView?
    private var resetUpdates: [(QuotaRowView, Quota)] = []
    private var footerRowView: FooterRowView?
    private var keyMonitor: Any?
    private var codexAccountID: String?
    private var codexQuotaMatchesCredits = false
    private var resetCredits: CodexResetCredits?
    private var resetCreditsError: String?
    private var resetCreditsTimer: Timer?
    private var resetCreditsTask: Task<Void, Never>?
    var configURL: URL { directory.appendingPathComponent("config.json") }
    var cacheURL: URL { directory.appendingPathComponent("cache.json") }
    private var configuredAgySources: [AgySource] {
        [.local] + config.agyRemoteHosts.map { .remote($0) }
    }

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
        http = HTTP()
        setupMainMenu()
        if let d = try? Data(contentsOf: cacheURL), let s = try? JSONDecoder().decode([String: Snapshot].self, from: d) {
            snapshots = s
            if config.codexEnabled, s["Codex"] != nil { errors["Codex"] = "Cached data; awaiting refresh" }
            if config.agyEnabled, s["Google"] != nil, !s.keys.contains(where: { $0.hasPrefix("Google:") }) {
                agySourceErrors[.local] = "Cached data; awaiting refresh"
            }
        }

        status = NSStatusBar.system.statusItem(withLength: 26)
        status.button?.target = self
        status.button?.action = #selector(togglePopover(_:))
        updateIcon()

        if config.launchAtLogin, SMAppService.mainApp.status == .notRegistered {
            do { try SMAppService.mainApp.register() }
            catch { errors["Startup"] = "Login item registration failed; check System Settings." }
        }

        rescheduleRefreshTimer()

        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(woke(_:)), name: NSWorkspace.didWakeNotification, object: nil)
        refreshAll()
    }

    private func rescheduleRefreshTimer() {
        refreshTimer?.invalidate()
        let interval = TimeInterval(config.refreshSeconds)
        let t = Timer(timeInterval: interval, target: self, selector: #selector(backgroundRefresh(_:)), userInfo: nil, repeats: true)
        t.tolerance = min(60, interval * 0.1)
        RunLoop.main.add(t, forMode: .common)
        refreshTimer = t
    }

    func write<T: Encodable>(_ value: T, to path: URL) throws {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        try e.encode(value).write(to: path, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: path.path)
    }

    @objc func backgroundRefresh(_ timer: Timer) { refreshAll() }

    @objc func woke(_ notification: Notification) {
        refreshIfDue()
    }

    private func refreshIfDue() {
        if let lastRefreshAttempt,
           Date().timeIntervalSince(lastRefreshAttempt) < TimeInterval(config.refreshSeconds) { return }
        refreshAll()
    }

    private func refreshOnMenuOpen() {
        let plan = Parse.menuOpenRefreshPlan(
            lastRefreshAttempt: lastRefreshAttempt,
            snapshots: snapshots,
            errors: errors,
            activeAgySources: activeAgyAccounts,
            agySourceErrors: agySourceErrors,
            config: config
        )
        if plan.refreshAll {
            refreshAll()
            return
        }
        if plan.refreshCodex {
            refreshCodex()
        }
        for source in plan.agySources {
            refreshAntigravitySource(source)
        }
    }

    @objc func refreshNow() { refreshAll() }

    func refreshAll() {
        if config.codexEnabled || config.agyEnabled {
            lastRefreshAttempt = Date()
        }
        if config.codexEnabled { refreshCodex() }
        if config.agyEnabled { refreshAntigravity() }
    }

    func refreshCodex() {
        guard config.codexEnabled, !refreshingCodex else { return }
        refreshingCodex = true
        updateRefreshUI()
        let c = config, h = http!
        Task {
            let credentials = Result { try CodexProvider(c) }
            if case .success(let provider) = credentials { updateCodexAccount(provider.accountID) }
            if resetCreditsTimer == nil || resetCreditsError != nil || resetCredits == nil {
                refreshCodexResetCredits(credentials)
            }
            let res = await result { try await credentials.get().fetch(h) }
            if case .success = res, let provider = try? credentials.get() {
                codexQuotaMatchesCredits = config.codexEnabled && provider.accountID == codexAccountID
            }
            apply(res, name: "Codex")
            persistCache()
            refreshingCodex = false
            updateRefreshUI()
            updateIcon()
            refreshPopoverContent()
        }
    }

    private func updateCodexAccount(_ accountID: String?) {
        guard codexAccountID != accountID else { return }
        codexAccountID = accountID
        clearCodexResetCredits()
        refreshPopoverContent()
    }

    private func clearCodexResetCredits() {
        resetCreditsTimer?.invalidate()
        resetCreditsTimer = nil
        resetCreditsTask?.cancel()
        resetCreditsTask = nil
        resetCredits = nil
        resetCreditsError = nil
        codexQuotaMatchesCredits = false
    }

    @objc private func pollCodexResetCredits(_ timer: Timer) {
        refreshCodexResetCredits(Result { try CodexProvider(config) })
    }

    private func refreshCodexResetCredits(_ credentials: Result<CodexProvider, Error>) {
        guard config.codexEnabled else { return }
        if case .success(let provider) = credentials { updateCodexAccount(provider.accountID) }
        guard resetCreditsTask == nil else { return }
        if resetCreditsTimer == nil {
            let timer = Timer(timeInterval: 3_600, target: self, selector: #selector(pollCodexResetCredits(_:)), userInfo: nil, repeats: true)
            timer.tolerance = 30
            RunLoop.main.add(timer, forMode: .common)
            resetCreditsTimer = timer
        }
        let h = http!
        resetCreditsTask = Task {
            do {
                let credits = try await credentials.get().fetchResetCredits(h)
                guard !Task.isCancelled else { return }
                resetCredits = credits
                resetCreditsError = nil
            } catch {
                guard !Task.isCancelled else { return }
                let status = resetCredits == nil ? "Reset credits unavailable" : "Reset credits stale"
                resetCreditsError = "\(status) · \(safe(error))"
            }
            resetCreditsTask = nil
            refreshPopoverContent()
        }
    }

    func refreshAntigravity() {
        guard config.agyEnabled else { return }
        for source in configuredAgySources {
            refreshAntigravitySource(source)
        }
    }

    private func refreshAntigravitySource(_ source: AgySource) {
        guard config.agyEnabled, !refreshingAgySources.contains(source) else { return }
        refreshingAgySources.insert(source)
        updateRefreshUI()
        let c = config
        Task {
            let res = await result { try await AntigravityProvider.fetch(source: source, config: c) }
            let stillConfigured: Bool = {
                guard config.agyEnabled else { return false }
                switch source {
                case .local: return true
                case .remote(let host): return config.agyRemoteHosts.contains(host)
                }
            }()
            if stillConfigured {
                switch res {
                case .success(let s):
                    if let email = s.account?.lowercased() {
                        let key = Parse.agyAccountKey(email)
                        if let existing = snapshots[key], existing.captured > s.captured {
                            // Keep newer snapshot from concurrent source
                        } else {
                            snapshots[key] = s
                        }
                        snapshots.removeValue(forKey: "Google")
                        activeAgyAccounts[source] = email
                        agySourceErrors.removeValue(forKey: source)
                        errors.removeValue(forKey: "Google")
                    } else {
                        agySourceErrors[source] = "\(source.displayName): account could not be verified."
                    }
                case .failure(let e):
                    agySourceErrors[source] = safe(e)
                }
                persistCache()
            }
            refreshingAgySources.remove(source)
            updateRefreshUI()
            updateIcon()
            refreshPopoverContent()
        }
    }

    private func isRefreshingAgyAccount(key: String, email: String?, snapshotSource: String?) -> Bool {
        guard !refreshingAgySources.isEmpty else { return false }
        if let email = email?.lowercased() {
            for source in refreshingAgySources {
                if activeAgyAccounts[source]?.lowercased() == email {
                    return true
                }
            }
            if let snapshotSource, !snapshotSource.isEmpty {
                let candidate: AgySource = snapshotSource == AgySource.local.displayName ? .local : .remote(snapshotSource)
                if activeAgyAccounts[candidate] == nil, refreshingAgySources.contains(candidate) {
                    return true
                }
            }
            return false
        }
        return key == "Google" && refreshingAgySources.contains(.local)
    }

    private func updateRefreshUI() {
        for (header, providerKey) in headerUpdates where providerKey == "Codex" {
            header.setRefreshing(refreshingCodex)
        }
        for entry in agyHeaderUpdates {
            entry.header.setRefreshing(isRefreshingAgyAccount(key: entry.key, email: entry.email, snapshotSource: entry.snapshotSource))
        }
        agyEmptyHeader?.setRefreshing(!refreshingAgySources.isEmpty)
        footerRowView?.setRefreshing(refreshing)
        if let btn = saveButton {
            btn.isEnabled = !refreshing
            btn.title = refreshing ? "Refreshing…" : "Save & Refresh"
        }
        if !refreshing && settingsMessage?.stringValue == "Saved. Refreshing…" {
            settingsMessage?.textColor = .secondaryLabelColor
            settingsMessage?.stringValue = "Updated."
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
        let value = Parse.gaugeValue(
            source: config.iconSource,
            snapshots: snapshots,
            errors: errors,
            config: config,
            activeAgySources: activeAgyAccounts,
            agySourceErrors: agySourceErrors
        )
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
            if mods.subtracting(.capsLock) == .command {
                if key == "q" {
                    self.quit()
                    return nil
                }
                if key == "," || event.keyCode == 43 {
                    self.showSettings()
                    return nil
                }
            }
            return event
        }
        refreshOnMenuOpen()
    }

    func popoverDidClose(_ notification: Notification) {
        displayTimer?.invalidate()
        displayTimer = nil
        if let monitor = keyMonitor {
            NSEvent.removeMonitor(monitor)
            keyMonitor = nil
        }
        for (header, _) in headerUpdates { header.setRefreshing(false) }
        for entry in agyHeaderUpdates { entry.header.setRefreshing(false) }
        agyEmptyHeader?.setRefreshing(false)
        headerUpdates.removeAll()
        agyHeaderUpdates.removeAll()
        agyEmptyHeader = nil
        resetUpdates.removeAll()
        footerRowView = nil
        popover = nil
    }

    @objc func updateRelativeTimes(_ timer: Timer) {
        let now = Date()
        let credits = codexQuotaMatchesCredits ? resetCredits : nil
        for (header, providerKey) in headerUpdates {
            let (text, stale) = headerTimeStatus(for: providerKey)
            header.rightLabel.stringValue = text
            header.rightLabel.textColor = stale ? .systemOrange : .secondaryLabelColor
        }
        if !agyHeaderUpdates.isEmpty {
            let accounts = Dictionary(
                uniqueKeysWithValues: Parse.agyDisplayAccounts(
                    snapshots: snapshots,
                    activeSources: activeAgyAccounts,
                    sourceErrors: agySourceErrors,
                    config: config,
                    now: now
                ).map { ($0.key, $0) }
            )
            for entry in agyHeaderUpdates {
                guard let account = accounts[entry.key] else { continue }
                let (text, stale) = agyHeaderStatus(for: account, now: now)
                entry.header.rightLabel.stringValue = text
                entry.header.rightLabel.textColor = stale ? .systemOrange : .secondaryLabelColor
            }
        }
        for (rowView, row) in resetUpdates {
            rowView.updateReset(for: row, creditExpiration: credits?.expiration(in: row, now: now), now: now)
        }
    }

    private func agyHeaderStatus(for account: AgyDisplayAccount, now: Date = Date()) -> (String, Bool) {
        let rel = Parse.relativeTime(account.snapshot.captured, now: now)
        if account.isFresh {
            if let src = account.activeSource, src != AgySource.local.displayName {
                return ("\(src) · \(rel)", false)
            }
            return (rel, false)
        }
        return ("Stale · \(rel)", true)
    }

    private func headerTimeStatus(for providerKey: String) -> (String, Bool) {
        guard let s = snapshots[providerKey] else { return ("", false) }
        let maxAge = TimeInterval(config.refreshSeconds * 2)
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
        agyHeaderUpdates.removeAll(keepingCapacity: true)
        agyEmptyHeader = nil
        resetUpdates.removeAll(keepingCapacity: true)

        // 1. Codex
        if config.codexEnabled {
            let credits = codexQuotaMatchesCredits ? resetCredits : nil
            let (codexTime, codexStale) = headerTimeStatus(for: "Codex")
            let codexHeader = SectionHeaderView(title: "Codex", rightText: codexTime, stale: codexStale, refreshing: refreshingCodex)
            headerUpdates.append((codexHeader, "Codex"))
            rows.append(codexHeader)

            if let s = snapshots["Codex"] {
                for r in sortedRows(s.rows) {
                    let expiration = credits?.expiration(in: r, now: now)
                    let rowView = QuotaRowView(row: r, config: config, showReset: true, creditExpiration: expiration, now: now)
                    resetUpdates.append((rowView, r))
                    rows.append(rowView)
                }
                if let note = s.note { rows.append(StatusTextView(text: note)) }
            } else {
                rows.append(StatusTextView(text: "No quota data yet"))
            }
            if let e = errors["Codex"] { rows.append(StatusTextView(text: e, isError: true)) }
            if let resetCreditsError {
                rows.append(StatusTextView(text: resetCreditsError, isError: true))
            } else if resetCredits?.hasUnknownExpiration == true {
                rows.append(StatusTextView(text: "Some reset credit expirations are unknown"))
            }
            rows.append(SeparatorRowView())
        }

        // 2. Antigravity (multi-account: active local -> active remote -> inactive cached)
        if config.agyEnabled {
            let agyAccounts = Parse.agyDisplayAccounts(
                snapshots: snapshots,
                activeSources: activeAgyAccounts,
                sourceErrors: agySourceErrors,
                config: config,
                now: now
            )

            if agyAccounts.isEmpty {
                let emptyHeader = SectionHeaderView(title: "Antigravity", rightText: "", stale: false, refreshing: !refreshingAgySources.isEmpty)
                agyEmptyHeader = emptyHeader
                rows.append(emptyHeader)
                rows.append(StatusTextView(text: "No quota data yet"))
                for source in configuredAgySources {
                    if let e = agySourceErrors[source] {
                        rows.append(StatusTextView(text: e, isError: true))
                    }
                }
                rows.append(SeparatorRowView())
            } else {
                for (index, account) in agyAccounts.enumerated() {
                    let (rightText, stale) = agyHeaderStatus(for: account, now: now)
                    let isAccountRefreshing = isRefreshingAgyAccount(
                        key: account.key,
                        email: account.email,
                        snapshotSource: account.snapshot.source
                    )
                    let header = SectionHeaderView(
                        title: account.displayLabel,
                        rightText: rightText,
                        stale: stale,
                        refreshing: isAccountRefreshing,
                        toolTip: account.email
                    )
                    agyHeaderUpdates.append((header: header, key: account.key, email: account.email, snapshotSource: account.snapshot.source))
                    rows.append(header)

                    let geminiRows = sortedRows(account.snapshot.rows.filter { Parse.group($0.family) == "Gemini" })
                    rows.append(SubSectionLabelView(title: "Gemini"))
                    if geminiRows.isEmpty {
                        rows.append(StatusTextView(text: "Limits unavailable"))
                    } else {
                        for r in geminiRows {
                            let rowView = QuotaRowView(row: r, config: config, showReset: true, now: now)
                            resetUpdates.append((rowView, r))
                            rows.append(rowView)
                        }
                    }

                    let claudeRows = sortedRows(account.snapshot.rows.filter { Parse.group($0.family) == "Claude + GPT" })
                    rows.append(SubSectionLabelView(title: "Claude + GPT"))
                    if claudeRows.isEmpty {
                        rows.append(StatusTextView(text: "Limits unavailable"))
                    } else {
                        for r in claudeRows {
                            let rowView = QuotaRowView(row: r, config: config, showReset: true, now: now)
                            resetUpdates.append((rowView, r))
                            rows.append(rowView)
                        }
                    }

                    if let note = account.snapshot.note {
                        rows.append(StatusTextView(text: note))
                    }

                    if index == agyAccounts.count - 1 {
                        for source in configuredAgySources {
                            if let e = agySourceErrors[source] {
                                rows.append(StatusTextView(text: e, isError: true))
                            }
                        }
                    }
                    rows.append(SeparatorRowView())
                }
            }
        }

        if !config.codexEnabled && !config.agyEnabled {
            rows.append(StatusTextView(text: "No sources enabled in Settings"))
            rows.append(SeparatorRowView())
        }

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
        let settingsItem = NSMenuItem(title: "Settings…", action: #selector(showSettings), keyEquivalent: ",")
        settingsItem.target = self
        appMenu.addItem(settingsItem)
        appMenu.addItem(.separator())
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

    private func activateRegularWindow(_ w: NSWindow) {
        let wasAccessory = NSApp.activationPolicy() != .regular
        if wasAccessory {
            NSApp.setActivationPolicy(.regular)
        }
        w.makeKeyAndOrderFront(nil)
        w.makeFirstResponder(nil)
        if wasAccessory {
            // Yield briefly to Dock so WindowServer/MenuBarServer/Cmd+Tab register a fresh regular activation.
            NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.dock").first?.activate()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) { [weak self, weak w] in
                guard let self, let w, self.window === w, w.isVisible else { return }
                NSApp.activate()
                w.makeKeyAndOrderFront(nil)
                w.makeFirstResponder(nil)
            }
        } else {
            NSApp.activate()
        }
    }

    @objc func showSettings() {
        popover?.performClose(nil)
        if let window {
            activateRegularWindow(window)
            return
        }

        let windowWidth: CGFloat = 330
        let fieldWidth: CGFloat = windowWidth - 44
        let popupWidth: CGFloat = 145

        let w = SettingsWindow(contentRect: NSRect(x: 0, y: 0, width: windowWidth, height: 220), styleMask: [.titled, .closable], backing: .buffered, defer: false)
        w.title = "QuotaBar Settings"
        w.isReleasedWhenClosed = false
        w.appearance = resolvedAppearance(for: config.theme)
        w.delegate = self
        w.standardWindowButton(.miniaturizeButton)?.isHidden = true
        w.standardWindowButton(.zoomButton)?.isHidden = true

        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 10
        stack.translatesAutoresizingMaskIntoConstraints = false

        func makeInlineRow(title: String, control: NSView, minHeight: CGFloat = 24) -> NSView {
            let label = NSTextField(labelWithString: title)
            label.font = .systemFont(ofSize: 12)
            label.translatesAutoresizingMaskIntoConstraints = false
            control.translatesAutoresizingMaskIntoConstraints = false

            let row = NSView()
            row.translatesAutoresizingMaskIntoConstraints = false
            row.addSubview(label)
            row.addSubview(control)
            NSLayoutConstraint.activate([
                row.widthAnchor.constraint(equalToConstant: fieldWidth),
                row.heightAnchor.constraint(greaterThanOrEqualToConstant: minHeight),
                label.leadingAnchor.constraint(equalTo: row.leadingAnchor),
                label.centerYAnchor.constraint(equalTo: row.centerYAnchor),
                control.trailingAnchor.constraint(equalTo: row.trailingAnchor),
                control.centerYAnchor.constraint(equalTo: row.centerYAnchor),
                control.leadingAnchor.constraint(greaterThanOrEqualTo: label.trailingAnchor, constant: 8),
                control.topAnchor.constraint(greaterThanOrEqualTo: row.topAnchor),
                control.bottomAnchor.constraint(lessThanOrEqualTo: row.bottomAnchor)
            ])
            return row
        }
        func makeField(_ value: String, placeholder: String, toolTip: String) -> NSTextField {
            let f = NSTextField(string: value)
            f.placeholderString = placeholder
            f.toolTip = toolTip
            f.translatesAutoresizingMaskIntoConstraints = false
            f.widthAnchor.constraint(equalToConstant: fieldWidth).isActive = true
            return f
        }
        func makeSourceSection(title: String, enabled: Bool, value: String, placeholder: String, toolTip: String) -> (NSStackView, NSSwitch, NSTextField) {
            let label = NSTextField(labelWithString: title)
            label.font = .systemFont(ofSize: 12, weight: .medium)
            label.translatesAutoresizingMaskIntoConstraints = false

            let toggle = NSSwitch()
            toggle.controlSize = .small
            toggle.state = enabled ? .on : .off
            toggle.target = self
            toggle.action = #selector(sourceToggleChanged(_:))
            toggle.translatesAutoresizingMaskIntoConstraints = false

            let header = NSView()
            header.translatesAutoresizingMaskIntoConstraints = false
            header.addSubview(label)
            header.addSubview(toggle)
            NSLayoutConstraint.activate([
                header.widthAnchor.constraint(equalToConstant: fieldWidth),
                header.heightAnchor.constraint(greaterThanOrEqualToConstant: 20),
                label.leadingAnchor.constraint(equalTo: header.leadingAnchor),
                label.centerYAnchor.constraint(equalTo: header.centerYAnchor),
                toggle.trailingAnchor.constraint(equalTo: header.trailingAnchor),
                toggle.centerYAnchor.constraint(equalTo: header.centerYAnchor),
                toggle.topAnchor.constraint(greaterThanOrEqualTo: header.topAnchor),
                toggle.bottomAnchor.constraint(lessThanOrEqualTo: header.bottomAnchor)
            ])

            let field = makeField(value, placeholder: placeholder, toolTip: toolTip)
            field.isHidden = !enabled

            let section = NSStackView(views: [header, field])
            section.orientation = .vertical
            section.alignment = .leading
            section.spacing = 6
            section.translatesAutoresizingMaskIntoConstraints = false
            return (section, toggle, field)
        }

        let start = NSButton(checkboxWithTitle: "Launch at Login", target: self, action: #selector(launchAtLoginChanged(_:)))
        start.state = config.launchAtLogin ? .on : .off
        start.translatesAutoresizingMaskIntoConstraints = false
        startup = start

        let appVersion = (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String) ?? "0.1.0"
        let versionLabel = NSTextField(labelWithString: "v\(appVersion)")
        versionLabel.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        versionLabel.textColor = .secondaryLabelColor
        versionLabel.alignment = .right
        versionLabel.translatesAutoresizingMaskIntoConstraints = false

        let startRow = NSView()
        startRow.translatesAutoresizingMaskIntoConstraints = false
        startRow.addSubview(start)
        startRow.addSubview(versionLabel)
        NSLayoutConstraint.activate([
            startRow.widthAnchor.constraint(equalToConstant: fieldWidth),
            start.leadingAnchor.constraint(equalTo: startRow.leadingAnchor),
            start.centerYAnchor.constraint(equalTo: startRow.centerYAnchor),
            start.topAnchor.constraint(greaterThanOrEqualTo: startRow.topAnchor),
            start.bottomAnchor.constraint(lessThanOrEqualTo: startRow.bottomAnchor),
            versionLabel.trailingAnchor.constraint(equalTo: startRow.trailingAnchor),
            versionLabel.centerYAnchor.constraint(equalTo: start.centerYAnchor),
            versionLabel.leadingAnchor.constraint(greaterThanOrEqualTo: start.trailingAnchor, constant: 8)
        ])
        stack.addArrangedSubview(startRow)

        let themeSeg = NSSegmentedControl(labels: AppTheme.allCases.map(\.displayName), trackingMode: .selectOne, target: self, action: #selector(themeSelectionChanged(_:)))
        themeSeg.selectedSegment = AppTheme.allCases.firstIndex(of: config.theme) ?? 0
        themeControl = themeSeg
        stack.addArrangedSubview(makeInlineRow(title: "Appearance", control: themeSeg))

        let popup = NSPopUpButton(frame: .zero, pullsDown: false)
        for src in IconSource.allCases { popup.addItem(withTitle: src.displayName) }
        if let idx = IconSource.allCases.firstIndex(of: config.iconSource) { popup.selectItem(at: idx) }
        popup.target = self
        popup.action = #selector(iconSourceChanged(_:))
        popup.widthAnchor.constraint(equalToConstant: popupWidth).isActive = true
        iconSourcePopup = popup
        stack.addArrangedSubview(makeInlineRow(title: "Menu bar", control: popup))

        let refreshPopup = NSPopUpButton(frame: .zero, pullsDown: false)
        for mins in Config.allowedRefreshMinutes { refreshPopup.addItem(withTitle: "\(mins) minutes") }
        if let idx = Config.allowedRefreshMinutes.firstIndex(of: config.refreshMinutes) { refreshPopup.selectItem(at: idx) }
        refreshPopup.target = self
        refreshPopup.action = #selector(refreshIntervalChanged(_:))
        refreshPopup.widthAnchor.constraint(equalToConstant: popupWidth).isActive = true
        refreshIntervalPopup = refreshPopup
        stack.addArrangedSubview(makeInlineRow(title: "Auto refresh", control: refreshPopup))

        let sep = NSBox()
        sep.boxType = .separator
        sep.translatesAutoresizingMaskIntoConstraints = false
        stack.addArrangedSubview(sep)
        sep.widthAnchor.constraint(equalToConstant: fieldWidth).isActive = true

        let (codexSection, cSwitch, cField) = makeSourceSection(
            title: "Codex",
            enabled: config.codexEnabled,
            value: config.codexAuthPath,
            placeholder: "~/.codex/auth.json or CODEX_HOME",
            toolTip: "Codex OAuth credentials (read-only)"
        )
        codexSwitch = cSwitch
        authPath = cField
        stack.addArrangedSubview(codexSection)

        let (agySection, aSwitch, aField) = makeSourceSection(
            title: "Antigravity",
            enabled: config.agyEnabled,
            value: config.agyPath,
            placeholder: "Auto-detect (~/.local/bin/agy)",
            toolTip: "Local Antigravity CLI path (agy)"
        )
        agySwitch = aSwitch
        agyPath = aField

        let remoteField = makeField(
            config.agyRemoteHosts.joined(separator: ", "),
            placeholder: "Remote SSH hosts (e.g. d20)",
            toolTip: "Optional comma-separated SSH host aliases from ~/.ssh/config"
        )
        remoteField.isHidden = !config.agyEnabled
        agyRemoteHostsField = remoteField
        agySection.addArrangedSubview(remoteField)
        stack.addArrangedSubview(agySection)

        let saveBtn = NSButton(title: refreshing ? "Refreshing…" : "Save & Refresh", target: self, action: #selector(saveSettings))
        saveBtn.isEnabled = !refreshing
        saveButton = saveBtn

        let msg = NSTextField(labelWithString: "")
        msg.font = .systemFont(ofSize: 11)
        msg.textColor = .secondaryLabelColor
        msg.lineBreakMode = .byTruncatingTail
        settingsMessage = msg

        let actions = NSStackView(views: [saveBtn, msg])
        actions.orientation = .horizontal
        actions.alignment = .centerY
        actions.spacing = 10
        actions.isHidden = !config.codexEnabled && !config.agyEnabled
        actionRow = actions
        stack.addArrangedSubview(actions)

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
        activateRegularWindow(w)
    }

    private func resizeSettingsWindow() {
        guard let w = window, let content = w.contentView else { return }
        content.layoutSubtreeIfNeeded()
        let newContentSize = NSSize(width: w.contentLayoutRect.width, height: content.fittingSize.height)
        var frame = w.frameRect(forContentRect: NSRect(origin: .zero, size: newContentSize))
        frame.origin.x = w.frame.origin.x
        frame.origin.y = w.frame.maxY - frame.height
        w.setFrame(frame, display: true, animate: false)
    }

    private func persistConfigSilently() {
        do {
            try write(config, to: configURL)
        } catch {
            settingsMessage?.textColor = .systemOrange
            settingsMessage?.stringValue = safe(error)
        }
    }

    @objc func launchAtLoginChanged(_ sender: NSButton) {
        config.launchAtLogin = sender.state == .on
        persistConfigSilently()
        applyLaunchAtLogin()
    }

    @objc func themeSelectionChanged(_ sender: NSSegmentedControl) {
        let idx = sender.selectedSegment
        guard AppTheme.allCases.indices.contains(idx) else { return }
        let selected = AppTheme.allCases[idx]
        config.theme = selected
        applyTheme(selected)
        persistConfigSilently()
    }

    @objc func iconSourceChanged(_ sender: NSPopUpButton) {
        let idx = sender.indexOfSelectedItem
        guard IconSource.allCases.indices.contains(idx) else { return }
        config.iconSource = IconSource.allCases[idx]
        persistConfigSilently()
        updateIcon()
    }

    @objc func refreshIntervalChanged(_ sender: NSPopUpButton) {
        let idx = sender.indexOfSelectedItem
        guard Config.allowedRefreshMinutes.indices.contains(idx) else { return }
        config.refreshMinutes = Config.allowedRefreshMinutes[idx]
        persistConfigSilently()
        rescheduleRefreshTimer()
        updateIcon()
        refreshPopoverContent()
    }

    @objc func sourceToggleChanged(_ sender: NSSwitch) {
        let codexOn = codexSwitch?.state == .on
        let agyOn = agySwitch?.state == .on
        let codexJustEnabled = codexOn && !config.codexEnabled
        let agyJustEnabled = agyOn && !config.agyEnabled

        authPath?.isHidden = !codexOn
        agyPath?.isHidden = !agyOn
        agyRemoteHostsField?.isHidden = !agyOn
        actionRow?.isHidden = !codexOn && !agyOn
        resizeSettingsWindow()

        config.codexEnabled = codexOn
        config.agyEnabled = agyOn
        if !codexOn {
            errors.removeValue(forKey: "Codex")
            clearCodexResetCredits()
        }
        if !agyOn {
            errors.removeValue(forKey: "Google")
            agySourceErrors.removeAll()
        }
        persistConfigSilently()
        updateIcon()
        refreshPopoverContent()

        if codexJustEnabled { refreshCodex() }
        if agyJustEnabled { refreshAntigravity() }
    }

    private func applyLaunchAtLogin() {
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
    }

    func windowWillClose(_ notification: Notification) {
        window = nil
        themeControl = nil
        iconSourcePopup = nil
        refreshIntervalPopup = nil
        codexSwitch = nil
        agySwitch = nil
        agyPath = nil
        agyRemoteHostsField = nil
        authPath = nil
        startup = nil
        saveButton = nil
        actionRow = nil
        settingsMessage = nil
        NSApp.setActivationPolicy(.accessory)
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
        if let idx = refreshIntervalPopup?.indexOfSelectedItem, Config.allowedRefreshMinutes.indices.contains(idx) {
            next.refreshMinutes = Config.allowedRefreshMinutes[idx]
        }
        next.codexEnabled = codexSwitch?.state == .on
        next.agyEnabled = agySwitch?.state == .on
        next.codexAuthPath = authPath?.stringValue.trimmingCharacters(in: .whitespacesAndNewlines) ?? config.codexAuthPath
        next.agyPath = agyPath?.stringValue.trimmingCharacters(in: .whitespacesAndNewlines) ?? config.agyPath
        if let rawRemote = agyRemoteHostsField?.stringValue {
            next.agyRemoteHosts = Config.parseRemoteHosts(rawRemote)
        }
        next.launchAtLogin = startup?.state == .on
        next.normalize()
        agyRemoteHostsField?.stringValue = next.agyRemoteHosts.joined(separator: ", ")
        let validRemoteSet = Set(next.agyRemoteHosts.map { AgySource.remote($0) })
        activeAgyAccounts = activeAgyAccounts.filter { source, _ in
            source == .local || validRemoteSet.contains(source)
        }
        agySourceErrors = agySourceErrors.filter { source, _ in
            source == .local || validRemoteSet.contains(source)
        }
        if next.agyPath != config.agyPath {
            activeAgyAccounts.removeValue(forKey: .local)
            agySourceErrors.removeValue(forKey: .local)
        }
        let codexPathChanged = next.codexAuthPath != config.codexAuthPath
        if codexPathChanged { snapshots.removeValue(forKey: "Codex"); try write(snapshots, to: cacheURL) }
        if !next.codexEnabled { errors.removeValue(forKey: "Codex") }
        if !next.agyEnabled {
            errors.removeValue(forKey: "Google")
            agySourceErrors.removeAll()
        }
        try write(next, to: configURL)
        let intervalChanged = next.refreshMinutes != config.refreshMinutes
        config = next
        if codexPathChanged { clearCodexResetCredits() }
        if intervalChanged { rescheduleRefreshTimer() }
        applyTheme()
        applyLaunchAtLogin()
        updateIcon()
        refreshPopoverContent()
    }

    @objc func saveSettings() {
        do {
            try save()
            settingsMessage?.textColor = .secondaryLabelColor
            if config.codexEnabled || config.agyEnabled {
                settingsMessage?.stringValue = "Saved. Refreshing…"
                refreshAll()
            } else {
                settingsMessage?.stringValue = "Saved."
            }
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
