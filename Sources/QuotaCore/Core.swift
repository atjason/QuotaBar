import Foundation
import CoreFoundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

public enum IconSource: String, Codable, CaseIterable, Sendable {
    case combined
    case codex
    case gemini

    public var displayName: String {
        switch self {
        case .combined: return "Combined (5h)"
        case .codex: return "Codex (5h)"
        case .gemini: return "Gemini (5h)"
        }
    }

    public init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        self = IconSource(rawValue: raw) ?? .combined
    }
}

public enum AppTheme: String, Codable, CaseIterable, Sendable {
    case system
    case light
    case dark

    public var displayName: String {
        switch self {
        case .system: return "System"
        case .light: return "Light"
        case .dark: return "Dark"
        }
    }

    public init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        self = AppTheme(rawValue: raw) ?? .system
    }
}

public enum QuotaLevel: Equatable, Sendable {
    case healthy, warning, critical, unknown

    public static func forPercent(_ value: Double?, healthy: Double = 70, warning: Double = 30) -> QuotaLevel {
        guard let value else { return .unknown }
        if value >= healthy { return .healthy }
        if value >= warning { return .warning }
        return .critical
    }
}

public enum ResetProximity: Equatable, Sendable {
    case imminent
    case approaching
    case normal

    public static func forQuota(_ row: Quota, resetOverride: Date? = nil, now: Date = Date()) -> ResetProximity {
        guard let reset = resetOverride ?? row.reset else { return .normal }
        let seconds = reset.timeIntervalSince(now)
        guard seconds > 0 else { return .normal }
        switch row.shortWindow {
        case "5h":
            if seconds <= 3600 { return .imminent }
            if seconds <= 7200 { return .approaching }
            return .normal
        case "1w":
            if seconds <= 86400 { return .imminent }
            if seconds <= 3 * 86400 { return .approaching }
            return .normal
        default:
            return .normal
        }
    }
}

public enum AgySource: Hashable, Sendable {
    case local
    case remote(String)

    public var displayName: String {
        switch self {
        case .local: return "Local"
        case .remote(let host): return host
        }
    }
}

public struct MenuOpenRefreshPlan: Equatable, Sendable {
    public let refreshAll: Bool
    public let refreshCodex: Bool
    public let agySources: [AgySource]

    public init(refreshAll: Bool, refreshCodex: Bool, agySources: [AgySource]) {
        self.refreshAll = refreshAll
        self.refreshCodex = refreshCodex
        self.agySources = agySources
    }
}

public struct AgyDisplayAccount: Equatable, Sendable {
    public let key: String
    public let email: String?
    public let displayLabel: String
    public let snapshot: Snapshot
    public let activeSource: String?
    public let isFresh: Bool

    public init(key: String, email: String?, displayLabel: String, snapshot: Snapshot, activeSource: String?, isFresh: Bool) {
        self.key = key
        self.email = email
        self.displayLabel = displayLabel
        self.snapshot = snapshot
        self.activeSource = activeSource
        self.isFresh = isFresh
    }
}

public struct Config: Codable, Sendable {
    public static let allowedRefreshMinutes = [5, 10, 15, 30]

    public var refreshMinutes = 10
    public var greenThreshold = 70.0
    public var orangeThreshold = 30.0
    public var iconSource: IconSource = .combined
    public var theme: AppTheme = .system
    public var launchAtLogin = true
    public var codexEnabled = true
    public var agyEnabled = true
    public var codexAuthPath = ""
    public var agyPath = ""
    public var agyRemoteHosts: [String] = []
    public var agyRemotePath = ""

    public var refreshSeconds: Int { refreshMinutes * 60 }

    public static func isValidSSHHost(_ host: String) -> Bool {
        guard !host.isEmpty, host.count <= 128, !host.hasPrefix("-") else { return false }
        return host.unicodeScalars.allSatisfy { scalar in
            let v = scalar.value
            return (v >= 0x30 && v <= 0x39) // 0-9
                || (v >= 0x41 && v <= 0x5A) // A-Z
                || (v >= 0x61 && v <= 0x7A) // a-z
                || v == 0x2D || v == 0x2E || v == 0x5F || v == 0x40 // - . _ @
        }
    }

    public static func parseRemoteHosts(_ raw: String) -> [String] {
        var result: [String] = []
        var seen = Set<String>()
        for token in raw.split(whereSeparator: { $0 == "," || $0.isWhitespace }) {
            let host = String(token)
            if isValidSSHHost(host), seen.insert(host).inserted {
                result.append(host)
            }
        }
        return result
    }

    public init() {}
    enum CodingKeys: String, CodingKey {
        case refreshMinutes, greenThreshold, orangeThreshold, iconSource, theme
        case launchAtLogin, codexEnabled, agyEnabled, codexAuthPath, agyPath
        case agyRemoteHosts, agyRemotePath
    }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        refreshMinutes = try c.decodeIfPresent(Int.self, forKey: .refreshMinutes) ?? 10
        greenThreshold = try c.decodeIfPresent(Double.self, forKey: .greenThreshold) ?? 70.0
        orangeThreshold = try c.decodeIfPresent(Double.self, forKey: .orangeThreshold) ?? 30.0
        iconSource = try c.decodeIfPresent(IconSource.self, forKey: .iconSource) ?? .combined
        theme = try c.decodeIfPresent(AppTheme.self, forKey: .theme) ?? .system
        launchAtLogin = try c.decodeIfPresent(Bool.self, forKey: .launchAtLogin) ?? true
        codexEnabled = try c.decodeIfPresent(Bool.self, forKey: .codexEnabled) ?? true
        agyEnabled = try c.decodeIfPresent(Bool.self, forKey: .agyEnabled) ?? true
        codexAuthPath = try c.decodeIfPresent(String.self, forKey: .codexAuthPath) ?? ""
        agyPath = try c.decodeIfPresent(String.self, forKey: .agyPath) ?? ""
        agyRemoteHosts = try c.decodeIfPresent([String].self, forKey: .agyRemoteHosts) ?? []
        agyRemotePath = try c.decodeIfPresent(String.self, forKey: .agyRemotePath) ?? ""
    }
    public mutating func normalize() {
        if !Self.allowedRefreshMinutes.contains(refreshMinutes) { refreshMinutes = 10 }
        greenThreshold = min(100, max(0, greenThreshold))
        orangeThreshold = min(greenThreshold, max(0, orangeThreshold))
        var clean: [String] = []
        var seen = Set<String>()
        for raw in agyRemoteHosts {
            let host = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if Self.isValidSSHHost(host), seen.insert(host).inserted {
                clean.append(host)
            }
        }
        agyRemoteHosts = clean
        agyRemotePath = agyRemotePath.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
public struct Quota: Codable, Equatable, Sendable {
    public let id: String
    public let family: String
    public let window: String
    public let remaining: Double?
    public let reset: Date?
    public let description: String?
    public init(id: String, family: String, window: String, remaining: Double?, reset: Date?, description: String? = nil) {
        self.id = id; self.family = family; self.window = window
        self.remaining = remaining; self.reset = reset; self.description = description
    }
    public var shortWindow: String {
        let w = window.lowercased()
        if w == "5h" || w.contains("5-hour") || w.contains("5 hour") || w.contains("five") { return "5h" }
        if w == "1w" || w.contains("weekly") || w.contains("7d") { return "1w" }
        return window
    }
    public var isFiveHour: Bool {
        shortWindow == "5h" || id.lowercased().contains("5h") || id == "primary_window"
    }
}
public struct Snapshot: Codable, Equatable, Sendable {
    public let plan: String?
    public let rows: [Quota]
    public let captured: Date
    public let note: String?
    public let account: String?
    public let source: String?
    public init(plan: String?, rows: [Quota], captured: Date = Date(), note: String? = nil, account: String? = nil, source: String? = nil) {
        self.plan = plan; self.rows = rows; self.captured = captured; self.note = note
        self.account = account; self.source = source
    }
}
public struct CodexResetCredits: Sendable {
    public let expirations: [Date]
    public let hasUnknownExpiration: Bool

    public func expiration(in row: Quota, now: Date = Date()) -> Date? {
        guard row.family == "Codex", row.shortWindow == "1w", let weeklyReset = row.reset else { return nil }
        return expirations.filter { now < $0 && $0 < weeklyReset }.min()
    }
}
public enum Failure: LocalizedError, Sendable {
    case message(String), http(Int)
    public var errorDescription: String? {
        switch self { case .message(let s): return s; case .http(let n): return "HTTP \(n)" }
    }
}
public enum Parse {
    public static func object(_ data: Data) throws -> [String: Any] {
        guard let o = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw Failure.message("Unexpected API response") }
        return o
    }
    static func number(_ value: Any?) -> Double? {
        guard let n = value as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID() else { return nil }
        let d = n.doubleValue; return d.isFinite ? d : nil
    }
    static func fraction(_ value: Any?) -> Double? { guard let n = number(value), (0...1).contains(n) else { return nil }; return n * 100 }
    public static func date(_ value: Any?) -> Date? {
        if let n = number(value), n > 0 { return Date(timeIntervalSince1970: n) }
        guard let s = value as? String else { return nil }
        if let n = Double(s), n.isFinite, n > 0 { return Date(timeIntervalSince1970: n) }
        let f = ISO8601DateFormatter(); f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = f.date(from: s) { return d.timeIntervalSince1970 > 0 ? d : nil }
        f.formatOptions = [.withInternetDateTime]
        if let d = f.date(from: s) { return d.timeIntervalSince1970 > 0 ? d : nil }
        return nil
    }
    public static func codex(_ data: Data) throws -> Snapshot {
        let o = try object(data), limits = o["rate_limit"] as? [String: Any] ?? [:]
        let rows = [("primary_window", "Primary"), ("secondary_window", "Secondary")].compactMap { key, label -> Quota? in
            guard let w = limits[key] as? [String: Any], let used = number(w["used_percent"]), (0...100).contains(used) else { return nil }
            let seconds = number(w["limit_window_seconds"])
            let name = seconds == 18000 ? "5h" : seconds == 604800 ? "1w" : label
            let reset = date(w["reset_at"]) ?? number(w["reset_after_seconds"]).flatMap { $0 >= 0 ? Date().addingTimeInterval($0) : nil }
            return Quota(id: key, family: "Codex", window: name, remaining: 100-used, reset: reset)
        }
        guard !rows.isEmpty else { throw Failure.message("Codex limits not available") }
        return Snapshot(plan: o["plan_type"] as? String, rows: rows, note: rows.count < 2 ? "Partial quota response" : nil)
    }
    public static func codexResetCredits(_ data: Data) throws -> CodexResetCredits {
        let payload = try object(data)
        guard let credits = payload["credits"] as? [[String: Any]] else {
            throw Failure.message("Invalid Codex reset credits response")
        }
        let available = credits.filter { $0["status"] as? String == "available" }
        let expirations = available.filter { $0["reset_type"] as? String == "codex_rate_limits" }
            .compactMap { date($0["expires_at"]) }
        let availableCount = number(payload["available_count"]) ?? Double(available.count)
        return CodexResetCredits(expirations: expirations, hasUnknownExpiration: max(availableCount, Double(available.count)) > Double(expirations.count))
    }
    public static func group(_ id: String) -> String? {
        let s = id.lowercased()
        if s.contains("image") || s.contains("autocomplete") || s.contains("lite") { return nil }
        if s.contains("claude") || s.contains("gpt") { return "Claude + GPT" }
        if s.contains("gemini") { return "Gemini" }
        return nil
    }
    static func windowName(cadence: String, id: String, label: String) -> String {
        let key = cadence.isEmpty ? (id + " " + label).lowercased() : cadence.lowercased()
        if key.contains("weekly") || key.contains("7d") { return "1w" }
        if key.contains("5h") || key.contains("five") || key.contains("5 hour") { return "5h" }
        return label
    }
    public static func agyUsage(_ data: Data) throws -> Snapshot {
        let root = try object(data)
        if let status = root["status"] as? String, status.uppercased() != "SUCCESS" {
            throw Failure.message("agy usage returned status: \(status)")
        }
        let command = root["command"] as? [String: Any]
        let payload = command?["data"] as? [String: Any] ?? root
        let groups = payload["groups"] as? [[String: Any]] ?? []
        var rows: [Quota] = []
        for g in groups {
            let title = g["name"] as? String ?? g["displayName"] as? String ?? g["groupId"] as? String ?? ""
            for b in g["buckets"] as? [[String: Any]] ?? [] {
                guard b["disabled"] as? Bool != true else { continue }
                let id = b["id"] as? String ?? b["bucketId"] as? String ?? ""
                guard let family = group(id) ?? group(title) else { continue }
                let remaining = b["remaining"] as? [String: Any] ?? [:]
                let p = fraction(b["remaining_fraction"] ?? remaining["remainingFraction"] ?? b["remainingFraction"])
                // Missing fraction is unknown, never inferred to mean zero or full.
                let label = b["name"] as? String ?? b["displayName"] as? String ?? "Quota"
                let window = windowName(cadence: b["window"] as? String ?? "", id: id, label: label)
                let distinct = family == "Gemini" && title.lowercased().contains("gemini") && title.lowercased() != "gemini models" && title.lowercased() != "gemini" ? title : family
                let reset = date(b["reset_time"] ?? b["resetTime"] ?? remaining["resetTime"])
                rows.append(Quota(id: id.isEmpty ? "\(title)-\(label)" : id, family: distinct, window: window, remaining: p, reset: reset, description: b["description"] as? String))
            }
        }
        guard rows.contains(where: { $0.remaining != nil }) else { throw Failure.message("No measured Antigravity quota groups") }
        let families = Set(rows.filter { $0.remaining != nil }.compactMap { group($0.family) })
        let plan = payload["plan"] as? String ?? payload["tier"] as? String
        return Snapshot(plan: plan, rows: rows, note: families.count < 2 ? "Partial quota response: one model family unavailable" : nil)
    }
    public static func summary(_ data: Data, plan: String?) throws -> Snapshot {
        let root = try object(data), o = root["response"] as? [String: Any] ?? root
        var rows: [Quota] = []
        for g in o["groups"] as? [[String: Any]] ?? [] {
            let title = g["displayName"] as? String ?? g["groupId"] as? String ?? ""
            for b in g["buckets"] as? [[String: Any]] ?? [] {
                guard b["disabled"] as? Bool != true else { continue }
                let id = b["bucketId"] as? String ?? ""
                guard let family = group(id) ?? group(title) else { continue }
                let remaining = b["remaining"] as? [String: Any] ?? [:]
                let p = fraction(remaining["remainingFraction"] ?? b["remainingFraction"])
                // Missing fraction is unknown, never inferred to mean zero or full.
                let label = b["displayName"] as? String ?? "Quota"
                let window = windowName(cadence: b["window"] as? String ?? "", id: id, label: label)
                let distinct = family == "Gemini" && title.lowercased().contains("gemini") && title.lowercased() != "gemini models" && title.lowercased() != "gemini" ? title : family
                rows.append(Quota(id: id.isEmpty ? "\(title)-\(label)" : id, family: distinct, window: window, remaining: p, reset: date(b["resetTime"] ?? remaining["resetTime"]), description: b["description"] as? String))
            }
        }
        guard rows.contains(where: { $0.remaining != nil }) else { throw Failure.message("No measured Google quota groups") }
        let families = Set(rows.filter { $0.remaining != nil }.compactMap { group($0.family) })
        return Snapshot(plan: plan, rows: rows, note: families.count < 2 ? "Partial quota response: one model family unavailable" : nil)
    }
    public static func buckets(_ data: Data, plan: String?) throws -> Snapshot {
        let o = try object(data)
        var rows: [Quota] = []
        for b in o["buckets"] as? [[String: Any]] ?? [] {
            guard let id = b["modelId"] as? String, let family = group(id), let p = fraction(b["remainingFraction"]) else { continue }
            rows.append(Quota(id: id, family: family, window: id, remaining: p, reset: date(b["resetTime"])))
        }
        guard !rows.isEmpty else { throw Failure.message("Google quota limits not available") }
        return Snapshot(plan: plan, rows: rows, note: "Model-level quota only; group windows not reported")
    }
    public static func countdown(_ reset: Date?, now: Date = Date()) -> String {
        guard let reset else { return "Reset unknown" }
        let seconds = reset.timeIntervalSince(now)
        guard seconds > 0 else { return "Reset due" }
        let m = Int(ceil(min(seconds, 315360000) / 60))
        if m >= 1440 { return "\(m/1440)d \((m%1440)/60)h" }
        if m >= 60 { return "\(m/60)h \(m%60)m" }; return "\(m)m"
    }
    public static func resetTime(_ reset: Date?, timeZone: TimeZone = .current, includeDate: Bool = false) -> String {
        guard let reset else { return "--:--" }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = timeZone
        f.dateFormat = includeDate ? "MMM d, yyyy HH:mm" : "HH:mm"
        return f.string(from: reset)
    }
    public static func weeklyResetTime(_ reset: Date?, now: Date = Date(), timeZone: TimeZone = .current) -> String {
        guard let reset else { return "--" }
        let seconds = reset.timeIntervalSince(now)
        guard seconds > 0 else { return "0m" }
        if seconds < 5 * 3600 { return resetTime(reset, timeZone: timeZone) }
        let m = Int(ceil(min(seconds, 315360000) / 60))
        if m >= 1440 { return "\(m / 1440)d \((m % 1440) / 60)h" }
        if m >= 60 { return "\(m / 60)h" }
        return "\(m)m"
    }
    public static func relativeTime(_ date: Date, now: Date = Date()) -> String {
        let seconds = max(0, now.timeIntervalSince(date))
        if seconds < 60 { return "just now" }
        if seconds < 3600 { return "\(Int(seconds / 60))m ago" }
        if seconds < 86400 { return "\(Int(seconds / 3600))h ago" }
        return "\(Int(seconds / 86400))d ago"
    }
    public static let agyRemoteDelimiter = "---QUOTABAR_USAGE_JSON---"

    public static func agyAccountKey(_ email: String) -> String {
        "Google:\(email.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())"
    }

    public static func agyEmail(fromKey key: String) -> String? {
        guard key.hasPrefix("Google:") else { return nil }
        let suffix = String(key.dropFirst("Google:".count))
        return suffix.isEmpty ? nil : suffix
    }

    public static func agyAccountEmail(_ output: String) -> String? {
        let marker = "signed in as "
        let trimSet = CharacterSet(charactersIn: ".,;:()[]<>\"'")
        for rawLine in output.split(whereSeparator: \.isNewline) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            guard let range = line.range(of: marker, options: [.caseInsensitive]) else { continue }
            let rest = line[range.upperBound...].trimmingCharacters(in: .whitespaces)
            guard let token = rest.split(whereSeparator: \.isWhitespace).first else { continue }
            let candidate = String(token).trimmingCharacters(in: trimSet).lowercased()
            let parts = candidate.split(separator: "@", omittingEmptySubsequences: false)
            if parts.count == 2, !parts[0].isEmpty, !parts[1].isEmpty, parts[1].contains(".") {
                return candidate
            }
        }
        return nil
    }

    public static func agyRemoteOutput(_ data: Data, source: String) throws -> Snapshot {
        guard let text = String(data: data, encoding: .utf8),
              let splitRange = text.range(of: agyRemoteDelimiter) else {
            throw Failure.message("\(source): unexpected remote agy output.")
        }
        let statusPart = String(text[..<splitRange.lowerBound])
        let usagePart = String(text[splitRange.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
        guard let email = agyAccountEmail(statusPart) else {
            throw Failure.message("\(source): agy is not signed in or account could not be verified.")
        }
        guard !usagePart.isEmpty else {
            throw Failure.message("\(source): agy returned no quota data.")
        }
        let parsed = try agyUsage(Data(usagePart.utf8))
        return Snapshot(plan: parsed.plan, rows: parsed.rows, captured: parsed.captured, note: parsed.note, account: email, source: source)
    }

    public static func agyDisplayAccounts(
        snapshots: [String: Snapshot],
        activeSources: [AgySource: String],
        sourceErrors: [AgySource: String],
        config: Config,
        now: Date = Date()
    ) -> [AgyDisplayAccount] {
        let maxAge = Double(config.refreshSeconds * 2)
        let orderedSources: [AgySource] = [.local] + config.agyRemoteHosts.map { .remote($0) }

        var keys = snapshots.keys.filter { $0.hasPrefix("Google:") }
        if keys.isEmpty, snapshots["Google"] != nil {
            keys = ["Google"]
        }
        if config.agyRemoteHosts.isEmpty {
            let localEmail = activeSources[.local]?.lowercased()
            keys = keys.filter { key in
                guard let snap = snapshots[key] else { return false }
                if let localEmail, agyEmail(fromKey: key) == localEmail { return true }
                guard let src = snap.source, !src.isEmpty else { return true }
                return src == AgySource.local.displayName
            }
        }

        // Map email -> (bestActiveSource, priorityIndex, isFresh)
        var activeInfo: [String: (source: AgySource, priority: Int, fresh: Bool)] = [:]
        for (idx, src) in orderedSources.enumerated() {
            guard let email = activeSources[src]?.lowercased() else { continue }
            let key = agyAccountKey(email)
            let snap = snapshots[key]
            let isFresh = sourceErrors[src] == nil && snap != nil && now.timeIntervalSince(snap!.captured) <= maxAge
            if let existing = activeInfo[email] {
                if !existing.fresh && isFresh {
                    activeInfo[email] = (src, idx, true)
                }
            } else {
                activeInfo[email] = (src, idx, isFresh)
            }
        }

        // Compute short labels; disambiguate colliding local-parts with full email
        let emails = keys.compactMap { agyEmail(fromKey: $0) }
        var localPartCounts: [String: Int] = [:]
        for email in emails {
            let localPart = email.split(separator: "@").first.map(String.init) ?? email
            localPartCounts[localPart, default: 0] += 1
        }

        var entries: [(account: AgyDisplayAccount, priority: Int)] = []
        for key in keys {
            guard let snap = snapshots[key] else { continue }
            let email = agyEmail(fromKey: key) ?? snap.account?.lowercased()
            let label: String
            if let email {
                let localPart = email.split(separator: "@").first.map(String.init) ?? email
                label = (localPartCounts[localPart] ?? 0) > 1 ? email : localPart
            } else {
                label = "Antigravity"
            }

            if let email, let info = activeInfo[email] {
                entries.append((
                    AgyDisplayAccount(key: key, email: email, displayLabel: label, snapshot: snap, activeSource: info.source.displayName, isFresh: info.fresh),
                    info.priority
                ))
            } else {
                let legacyFresh = email == nil && sourceErrors[.local] == nil && now.timeIntervalSince(snap.captured) <= maxAge
                entries.append((
                    AgyDisplayAccount(key: key, email: email, displayLabel: label, snapshot: snap, activeSource: nil, isFresh: legacyFresh),
                    Int.max
                ))
            }
        }

        entries.sort { a, b in
            if a.priority != b.priority { return a.priority < b.priority }
            if a.account.snapshot.captured != b.account.snapshot.captured {
                return a.account.snapshot.captured > b.account.snapshot.captured
            }
            return a.account.key < b.account.key
        }
        return entries.map(\.account)
    }

    public static func gaugeValue(
        source: IconSource,
        snapshots: [String: Snapshot],
        errors: [String: String],
        config: Config,
        activeAgySources: [AgySource: String] = [:],
        agySourceErrors: [AgySource: String] = [:],
        now: Date = Date()
    ) -> Double? {
        let maxAge = Double(config.refreshSeconds * 2)
        func fresh(_ key: String) -> Snapshot? {
            guard errors[key] == nil, let s = snapshots[key], now.timeIntervalSince(s.captured) <= maxAge else { return nil }
            return s
        }
        let codex5h = config.codexEnabled ? fresh("Codex")?.rows.first(where: { $0.isFiveHour })?.remaining : nil

        var gemini5h: Double? = nil
        if config.agyEnabled {
            let orderedSources: [AgySource] = [.local] + config.agyRemoteHosts.map { .remote($0) }
            var selectedSnapshot: Snapshot? = nil
            for src in orderedSources {
                guard agySourceErrors[src] == nil,
                      let email = activeAgySources[src]?.lowercased(),
                      let s = snapshots[agyAccountKey(email)],
                      now.timeIntervalSince(s.captured) <= maxAge else { continue }
                selectedSnapshot = s
                break
            }
            if selectedSnapshot == nil && activeAgySources.isEmpty {
                selectedSnapshot = fresh("Google")
            }
            gemini5h = selectedSnapshot?.rows.first(where: { group($0.family) == "Gemini" && $0.isFiveHour })?.remaining
        }

        switch source {
        case .codex: return codex5h
        case .gemini: return gemini5h
        case .combined:
            let values = [codex5h, gemini5h].compactMap { $0 }
            guard !values.isEmpty else { return nil }
            return values.reduce(0, +) / Double(values.count)
        }
    }

    public static func hasLowFiveHourQuota(_ snapshot: Snapshot, threshold: Double = 50) -> Bool {
        snapshot.rows.contains { row in
            row.isFiveHour && (row.remaining.map { $0 < threshold } ?? false)
        }
    }

    public static func menuOpenRefreshPlan(
        lastRefreshAttempt: Date?,
        snapshots: [String: Snapshot],
        errors: [String: String],
        activeAgySources: [AgySource: String],
        agySourceErrors: [AgySource: String],
        config: Config,
        lowFiveHourThreshold: Double = 50,
        now: Date = Date()
    ) -> MenuOpenRefreshPlan {
        let configuredAgySources: [AgySource] = config.agyEnabled
            ? ([.local] + config.agyRemoteHosts.map { .remote($0) })
            : []
        if lastRefreshAttempt == nil || now.timeIntervalSince(lastRefreshAttempt!) >= Double(config.refreshSeconds) {
            return MenuOpenRefreshPlan(
                refreshAll: true,
                refreshCodex: config.codexEnabled,
                agySources: configuredAgySources
            )
        }

        let maxAge = Double(config.refreshSeconds * 2)
        var shouldRefreshCodex = false
        if config.codexEnabled {
            let snap = snapshots["Codex"]
            let isStale = errors["Codex"] != nil || snap == nil || now.timeIntervalSince(snap!.captured) > maxAge
            let isLow = snap.map { hasLowFiveHourQuota($0, threshold: lowFiveHourThreshold) } ?? false
            shouldRefreshCodex = isStale || isLow
        }

        var agyToRefresh: [AgySource] = []
        for source in configuredAgySources {
            let email = activeAgySources[source]?.lowercased()
            let snap = email.flatMap { snapshots[agyAccountKey($0)] }
            let isStale = agySourceErrors[source] != nil || snap == nil || now.timeIntervalSince(snap!.captured) > maxAge
            let isLow = snap.map { hasLowFiveHourQuota($0, threshold: lowFiveHourThreshold) } ?? false
            if isStale || isLow {
                agyToRefresh.append(source)
            }
        }

        return MenuOpenRefreshPlan(
            refreshAll: false,
            refreshCodex: shouldRefreshCodex,
            agySources: agyToRefresh
        )
    }
}
public enum Requests {
    public static func request(_ url: String, token: String? = nil, body: [String: Any]? = nil) throws -> URLRequest {
        guard let url = URL(string: url), url.scheme == "https" else { throw Failure.message("Invalid API URL") }
        var r = URLRequest(url: url, timeoutInterval: 15); r.setValue("application/json", forHTTPHeaderField: "Accept")
        if let token { r.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        if let body { r.httpMethod = "POST"; r.httpBody = try JSONSerialization.data(withJSONObject: body); r.setValue("application/json", forHTTPHeaderField: "Content-Type") }
        return r
    }
}
