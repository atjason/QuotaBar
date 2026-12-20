import XCTest
@testable import QuotaCore

final class QuotaCoreTests: XCTestCase {
    func testCodexResetCreditSelectionUsesCurrentWeeklyWindow() throws {
        let credits = try Parse.codexResetCredits(data(#"""
        {"available_count":5,"credits":[
          {"status":"available","reset_type":"codex_rate_limits","expires_at":"2026-12-12T20:26:00Z"},
          {"status":"available","reset_type":"codex_rate_limits","expires_at":"2026-12-11T20:26:00Z"},
          {"status":"available","reset_type":"codex_rate_limits","expires_at":"2026-12-16T20:26:00Z"},
          {"status":"available","reset_type":"codex_rate_limits","expires_at":"2026-12-17T20:26:00Z"},
          {"status":"available","reset_type":"codex_rate_limits","expires_at":null},
          {"status":"redeemed","reset_type":"codex_rate_limits","expires_at":"2026-12-10T20:26:00Z"}
        ]}
        """#))
        let first = try XCTUnwrap(Parse.date("2026-12-11T20:26:00Z"))
        let second = try XCTUnwrap(Parse.date("2026-12-12T20:26:00Z"))
        let weeklyReset = Parse.date("2026-12-16T20:26:00Z")
        let week = Quota(id: "secondary_window", family: "Codex", window: "1w", remaining: 60, reset: weeklyReset)
        let fiveHour = Quota(id: "primary_window", family: "Codex", window: "5h", remaining: 80, reset: weeklyReset)
        let unknownWeek = Quota(id: "secondary_window", family: "Codex", window: "1w", remaining: 60, reset: nil)
        let gemini = Quota(id: "gemini-weekly", family: "Gemini", window: "1w", remaining: 80, reset: weeklyReset)
        let now = first.addingTimeInterval(-86_400)

        XCTAssertTrue(credits.hasUnknownExpiration)
        XCTAssertEqual(credits.expiration(in: week, now: now), first)
        XCTAssertEqual(credits.expiration(in: week, now: first), second)
        XCTAssertNil(credits.expiration(in: week, now: second))
        XCTAssertNil(credits.expiration(in: fiveHour, now: now))
        XCTAssertNil(credits.expiration(in: unknownWeek, now: now))
        XCTAssertNil(credits.expiration(in: gemini, now: now))
        XCTAssertThrowsError(try Parse.codexResetCredits(data(#"{"available_count":0}"#)))
        let empty = try Parse.codexResetCredits(data(#"{"available_count":0,"credits":[]}"#))
        XCTAssertFalse(empty.hasUnknownExpiration)
        XCTAssertNil(empty.expiration(in: week, now: now))
    }

    func data(_ s: String) -> Data { Data(s.utf8) }

    func testCodex() throws {
        let s = try Parse.codex(data(#"{"plan_type":"plus","rate_limit":{"primary_window":{"used_percent":22,"limit_window_seconds":18000,"reset_at":1796432400},"secondary_window":{"used_percent":100,"limit_window_seconds":604800}}}"#))
        XCTAssertEqual(s.rows.map(\.remaining), [78, 0])
        XCTAssertEqual(s.rows.map(\.window), ["5h", "1w"])
        XCTAssertEqual(s.rows.map(\.shortWindow), ["5h", "1w"])
        XCTAssertNotNil(s.rows[0].reset)
    }

    func testMissingAndInvalid() throws {
        XCTAssertThrowsError(try Parse.codex(data(#"{"rate_limit":{"primary_window":{"used_percent":true}}}"#)))
        XCTAssertThrowsError(try Parse.codex(data(#"{"rate_limit":{"primary_window":{"used_percent":101}}}"#)))
    }

    func testAgyUsage() throws {
        let payload = #"{"status":"SUCCESS","command":{"name":"usage","data":{"groups":[{"name":"Gemini Models","buckets":[{"id":"gemini-weekly","name":"Weekly Limit Remaining","window":"weekly","remaining_fraction":0.94,"reset_time":"2026-12-11T14:08:57Z"},{"id":"gemini-5h","name":"Five Hour Limit Remaining","window":"5h","remaining_fraction":0.8,"reset_time":"2026-12-05T03:10:46Z"}]},{"name":"Claude and GPT models","buckets":[{"id":"3p-weekly","name":"Weekly Limit Remaining","window":"weekly","remaining_fraction":0.5,"reset_time":"2026-12-14T18:00:00Z"},{"id":"3p-5h","name":"Five Hour Limit Remaining","window":"5h","remaining_fraction":1,"reset_time":"1970-01-01T00:00:00Z"}]}]}}}"#
        let s = try Parse.agyUsage(data(payload))
        XCTAssertEqual(s.rows.count, 4)
        XCTAssertEqual(s.rows.map(\.family), ["Gemini", "Gemini", "Claude + GPT", "Claude + GPT"])
        XCTAssertEqual(s.rows.map(\.window), ["1w", "5h", "1w", "5h"])
        XCTAssertEqual(s.rows[0].remaining ?? -1, 94, accuracy: 0.001)
        XCTAssertEqual(s.rows[1].remaining ?? -1, 80, accuracy: 0.001)
        XCTAssertEqual(s.rows[2].remaining ?? -1, 50, accuracy: 0.001)
        XCTAssertEqual(s.rows[3].remaining ?? -1, 100, accuracy: 0.001)
        XCTAssertNotNil(s.rows[0].reset)
        XCTAssertNotNil(s.rows[2].reset)
        XCTAssertNotEqual(s.rows[0].reset, s.rows[2].reset)
        XCTAssertNil(s.rows[3].reset)
        XCTAssertNil(s.note)
    }

    func testAgyUsageErrorsAndPartial() throws {
        XCTAssertThrowsError(try Parse.agyUsage(data(#"{"status":"ERROR","command":{"name":"usage","data":{"groups":[]}}}"#)))
        let partial = try Parse.agyUsage(data(#"{"status":"SUCCESS","command":{"name":"usage","data":{"groups":[{"name":"Gemini Models","buckets":[{"id":"gemini-weekly","window":"weekly","remaining_fraction":0.5}]}]}}}"#))
        XCTAssertNotNil(partial.note)
        XCTAssertEqual(partial.rows.count, 1)
    }

    func testGoogleSummary() throws {
        let s = try Parse.summary(data(#"{"response":{"groups":[{"displayName":"Gemini Models","buckets":[{"bucketId":"gemini-5h","window":"5h","remaining":{"remainingFraction":0.65},"resetTime":"2026-12-05T12:00:00.123Z"},{"bucketId":"gemini-weekly","remainingFraction":0.83},{"bucketId":"gemini-disabled","disabled":true,"remainingFraction":0}]},{"displayName":"Claude and GPT models","buckets":[{"bucketId":"claude-gpt-5h","remainingFraction":0},{"bucketId":"claude-gpt-weekly","resetTime":"2026-12-06T00:00:00Z"}]}]}}"#), plan: "Pro")
        XCTAssertEqual(s.rows.count, 4)
        XCTAssertEqual(s.rows[0].remaining, 65)
        XCTAssertEqual(s.rows[2].remaining, 0)
        XCTAssertNil(s.rows[3].remaining)
        XCTAssertNil(s.note)
        XCTAssertNotNil(s.rows[0].reset)
    }

    func testPartialGoogle() throws {
        let s = try Parse.summary(data(#"{"groups":[{"displayName":"Gemini Models","buckets":[{"bucketId":"gemini-weekly","remainingFraction":1}]}]}"#), plan: nil)
        XCTAssertNotNil(s.note)
        XCTAssertEqual(s.rows[0].remaining, 100)
        XCTAssertThrowsError(try Parse.summary(data(#"{"groups":[{"displayName":"Gemini Models","buckets":[{"bucketId":"gemini-weekly"}]}]}"#), plan: nil))
    }

    func testFallback() throws {
        let s = try Parse.buckets(data(#"{"buckets":[{"modelId":"claude-sonnet","remainingFraction":0.4},{"modelId":"gemini-pro","remainingFraction":0.8},{"modelId":"gemini-image","remainingFraction":1}]}"#), plan: nil)
        XCTAssertEqual(s.rows.map(\.family), ["Claude + GPT", "Gemini"])
        XCTAssertNotNil(s.note)
    }

    func testCountdownResetTimeAndRelativeTime() {
        let n = Date(timeIntervalSince1970: 1000)
        XCTAssertEqual(Parse.countdown(n.addingTimeInterval(3601), now: n), "1h 1m")
        XCTAssertEqual(Parse.countdown(n, now: n), "Reset due")
        XCTAssertEqual(Parse.countdown(nil, now: n), "Reset unknown")
        XCTAssertNil(Parse.date("1970-01-01T00:00:00Z"))

        let tz = TimeZone(secondsFromGMT: 8 * 3600)!
        let d = Parse.date("2026-12-05T06:08:00Z")
        XCTAssertEqual(Parse.resetTime(d, timeZone: tz), "14:08")
        XCTAssertEqual(Parse.resetTime(d, timeZone: tz, includeDate: true), "Dec 5, 2026 14:08")
        XCTAssertEqual(Parse.resetTime(nil, timeZone: tz), "--:--")

        XCTAssertEqual(Parse.weeklyResetTime(n.addingTimeInterval(2 * 86400 + 6 * 3600), now: n), "2d 6h")
        XCTAssertEqual(Parse.weeklyResetTime(n.addingTimeInterval(5 * 3600), now: n), "5h")
        XCTAssertEqual(Parse.weeklyResetTime(n.addingTimeInterval(5 * 3600 - 1), now: n, timeZone: tz), "13:16")
        XCTAssertEqual(Parse.weeklyResetTime(n.addingTimeInterval(45 * 60), now: n, timeZone: tz), "09:01")
        XCTAssertEqual(Parse.weeklyResetTime(n, now: n), "0m")
        XCTAssertEqual(Parse.weeklyResetTime(nil, now: n), "--")

        XCTAssertEqual(Parse.relativeTime(n.addingTimeInterval(-30), now: n), "just now")
        XCTAssertEqual(Parse.relativeTime(n.addingTimeInterval(-90), now: n), "1m ago")
        XCTAssertEqual(Parse.relativeTime(n.addingTimeInterval(-7200), now: n), "2h ago")
        XCTAssertEqual(Parse.relativeTime(n.addingTimeInterval(-90000), now: n), "1d ago")
    }

    func testGaugeValueAndLevels() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let config = Config()
        let codex = Snapshot(plan: "plus", rows: [
            Quota(id: "primary_window", family: "Codex", window: "5h", remaining: 90, reset: nil),
            Quota(id: "secondary_window", family: "Codex", window: "1w", remaining: 50, reset: nil)
        ], captured: now)
        let google = Snapshot(plan: nil, rows: [
            Quota(id: "gemini-5h", family: "Gemini", window: "5h", remaining: 60, reset: nil),
            Quota(id: "gemini-weekly", family: "Gemini", window: "1w", remaining: 80, reset: nil),
            Quota(id: "3p-5h", family: "Claude + GPT", window: "5h", remaining: 30, reset: nil)
        ], captured: now)
        let snapshots = ["Codex": codex, "Google": google]

        XCTAssertEqual(Parse.gaugeValue(source: .codex, snapshots: snapshots, errors: [:], config: config, now: now) ?? -1, 90, accuracy: 0.001)
        XCTAssertEqual(Parse.gaugeValue(source: .gemini, snapshots: snapshots, errors: [:], config: config, now: now) ?? -1, 60, accuracy: 0.001)
        // Combined averages Codex 5h (90) and Gemini 5h (60) only, excluding Claude + GPT (30)
        XCTAssertEqual(Parse.gaugeValue(source: .combined, snapshots: snapshots, errors: [:], config: config, now: now) ?? -1, 75, accuracy: 0.001)

        // Stale Codex should be excluded from combined average -> only Gemini 5h (60)
        let staleSnapshots = ["Codex": Snapshot(plan: nil, rows: codex.rows, captured: now.addingTimeInterval(-2000)), "Google": google]
        XCTAssertEqual(Parse.gaugeValue(source: .combined, snapshots: staleSnapshots, errors: [:], config: config, now: now) ?? -1, 60, accuracy: 0.001)

        // Disabled sources should be excluded from gauge calculations
        var codexOff = Config()
        codexOff.codexEnabled = false
        XCTAssertNil(Parse.gaugeValue(source: .codex, snapshots: snapshots, errors: [:], config: codexOff, now: now))
        XCTAssertEqual(Parse.gaugeValue(source: .combined, snapshots: snapshots, errors: [:], config: codexOff, now: now) ?? -1, 60, accuracy: 0.001)

        var agyOff = Config()
        agyOff.agyEnabled = false
        XCTAssertNil(Parse.gaugeValue(source: .gemini, snapshots: snapshots, errors: [:], config: agyOff, now: now))
        XCTAssertEqual(Parse.gaugeValue(source: .combined, snapshots: snapshots, errors: [:], config: agyOff, now: now) ?? -1, 90, accuracy: 0.001)

        var bothOff = Config()
        bothOff.codexEnabled = false
        bothOff.agyEnabled = false
        XCTAssertNil(Parse.gaugeValue(source: .combined, snapshots: snapshots, errors: [:], config: bothOff, now: now))

        XCTAssertEqual(QuotaLevel.forPercent(70), .healthy)
        XCTAssertEqual(QuotaLevel.forPercent(69.9), .warning)
        XCTAssertEqual(QuotaLevel.forPercent(30), .warning)
        XCTAssertEqual(QuotaLevel.forPercent(29.9), .critical)
        XCTAssertEqual(QuotaLevel.forPercent(nil), .unknown)
    }

    func testResetProximity() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        func quota(_ window: String, offset: TimeInterval?) -> Quota {
            Quota(id: window, family: "Codex", window: window, remaining: 50, reset: offset.map { now.addingTimeInterval($0) })
        }

        // 5h window: <= 1h imminent, <= 2h approaching, > 2h normal
        XCTAssertEqual(ResetProximity.forQuota(quota("5h", offset: nil), now: now), .normal)
        XCTAssertEqual(ResetProximity.forQuota(quota("5h", offset: 0), now: now), .normal)
        XCTAssertEqual(ResetProximity.forQuota(quota("5h", offset: -60), now: now), .normal)
        XCTAssertEqual(ResetProximity.forQuota(quota("5h", offset: 60), now: now), .imminent)
        XCTAssertEqual(ResetProximity.forQuota(quota("5h", offset: 3600), now: now), .imminent)
        XCTAssertEqual(ResetProximity.forQuota(quota("5h", offset: 3601), now: now), .approaching)
        XCTAssertEqual(ResetProximity.forQuota(quota("5h", offset: 7200), now: now), .approaching)
        XCTAssertEqual(ResetProximity.forQuota(quota("5h", offset: 7201), now: now), .normal)

        // 1w window: <= 1d imminent, <= 3d approaching, > 3d normal
        XCTAssertEqual(ResetProximity.forQuota(quota("1w", offset: nil), now: now), .normal)
        XCTAssertEqual(ResetProximity.forQuota(quota("1w", offset: 0), now: now), .normal)
        XCTAssertEqual(ResetProximity.forQuota(quota("1w", offset: 3600), now: now), .imminent)
        XCTAssertEqual(ResetProximity.forQuota(quota("1w", offset: 86400), now: now), .imminent)
        XCTAssertEqual(ResetProximity.forQuota(quota("1w", offset: 86401), now: now), .approaching)
        XCTAssertEqual(ResetProximity.forQuota(quota("1w", offset: 3 * 86400), now: now), .approaching)
        XCTAssertEqual(ResetProximity.forQuota(quota("1w", offset: 3 * 86400 + 1), now: now), .normal)

        // Other windows stay normal
        XCTAssertEqual(ResetProximity.forQuota(quota("Primary", offset: 600), now: now), .normal)
    }

    func testConfigDefaultsAndMigration() throws {
        var c = Config()
        c.refreshMinutes = 7
        c.normalize()
        XCTAssertEqual(c.refreshMinutes, 10)
        XCTAssertEqual(c.refreshSeconds, 600)
        XCTAssertEqual(c.greenThreshold, 70)
        XCTAssertEqual(c.orangeThreshold, 30)
        XCTAssertEqual(c.iconSource, .combined)
        XCTAssertEqual(c.theme, .system)
        XCTAssertTrue(c.codexEnabled)
        XCTAssertTrue(c.agyEnabled)

        for mins in Config.allowedRefreshMinutes {
            var valid = Config()
            valid.refreshMinutes = mins
            valid.normalize()
            XCTAssertEqual(valid.refreshMinutes, mins)
            XCTAssertEqual(valid.refreshSeconds, mins * 60)
        }

        let legacy = try JSONDecoder().decode(Config.self, from: data(#"{"codexAuthPath":"","codexRefreshSeconds":600,"agyRefreshSeconds":1800,"googleClientID":"old-client","iconSource":"claude_gpt","theme":"sepia","proxyMode":"localHTTP","proxyPort":6152,"warningPercent":20,"criticalPercent":10}"#))
        XCTAssertEqual(legacy.agyPath, "")
        XCTAssertEqual(legacy.refreshMinutes, 10)
        XCTAssertEqual(legacy.refreshSeconds, 600)
        XCTAssertEqual(legacy.greenThreshold, 70)
        XCTAssertEqual(legacy.orangeThreshold, 30)
        XCTAssertEqual(legacy.iconSource, .combined)
        XCTAssertEqual(legacy.theme, .system)
        XCTAssertTrue(legacy.codexEnabled)
        XCTAssertTrue(legacy.agyEnabled)

        for theme in AppTheme.allCases {
            var cfg = Config()
            cfg.theme = theme
            cfg.refreshMinutes = 15
            cfg.codexEnabled = false
            cfg.agyRemoteHosts = ["d20", " -bad", "d20", "agx_2", "bad;rm"]
            cfg.normalize()
            XCTAssertEqual(cfg.agyRemoteHosts, ["d20", "agx_2"])
            let encoded = try JSONEncoder().encode(cfg)
            let decoded = try JSONDecoder().decode(Config.self, from: encoded)
            XCTAssertEqual(decoded.theme, theme)
            XCTAssertEqual(decoded.refreshMinutes, 15)
            XCTAssertFalse(decoded.codexEnabled)
            XCTAssertTrue(decoded.agyEnabled)
            XCTAssertEqual(decoded.agyRemoteHosts, ["d20", "agx_2"])
        }
    }

    func testSSHHostValidationAndParsing() {
        XCTAssertTrue(Config.isValidSSHHost("d20"))
        XCTAssertTrue(Config.isValidSSHHost("user@100.120.102.11"))
        XCTAssertTrue(Config.isValidSSHHost("agx-01.local"))
        XCTAssertFalse(Config.isValidSSHHost(""))
        XCTAssertFalse(Config.isValidSSHHost("-oProxyCommand=id"))
        XCTAssertFalse(Config.isValidSSHHost("d20;whoami"))
        XCTAssertFalse(Config.isValidSSHHost("d20 $(id)"))
        XCTAssertFalse(Config.isValidSSHHost("host with space"))

        XCTAssertEqual(
            Config.parseRemoteHosts("d20, -bad, d20-alt  d20, bad;cmd"),
            ["d20", "d20-alt"]
        )
    }

    func testAgyAccountEmailAndRemoteOutputParsing() throws {
        XCTAssertEqual(
            Parse.agyAccountEmail("Signed in as QuietJason@gmail.com (Google OAuth).\n"),
            "quietjason@gmail.com"
        )
        XCTAssertEqual(
            Parse.agyAccountEmail("  signed in as alt.user@example.org.\n"),
            "alt.user@example.org"
        )
        XCTAssertNil(Parse.agyAccountEmail("Not signed in."))
        XCTAssertNil(Parse.agyAccountEmail("Error: Post \"https://oauth2.googleapis.com/token\": EOF"))

        let usageJSON = #"{"status":"SUCCESS","command":{"name":"usage","data":{"groups":[{"name":"Gemini Models","buckets":[{"id":"gemini-5h","window":"5h","remaining_fraction":0.85,"reset_time":"2026-12-20T05:14:19Z"}]}]}}}"#
        let combined = "Signed in as quietjason@gmail.com (Google OAuth).\n\(Parse.agyRemoteDelimiter)\n\(usageJSON)"
        let snap = try Parse.agyRemoteOutput(data(combined), source: "d20")
        XCTAssertEqual(snap.account, "quietjason@gmail.com")
        XCTAssertEqual(snap.source, "d20")
        XCTAssertEqual(snap.rows.first?.remaining ?? -1, 85, accuracy: 0.001)

        // AC-6: Missing/failed login status must throw even when usage JSON is valid (never overwrite wrong bucket)
        let missingAuth = "Error: EOF\n\(Parse.agyRemoteDelimiter)\n\(usageJSON)"
        XCTAssertThrowsError(try Parse.agyRemoteOutput(data(missingAuth), source: "d20"))

        // Missing delimiter must throw
        XCTAssertThrowsError(try Parse.agyRemoteOutput(data(usageJSON), source: "d20"))
    }

    func testMultiAccountDisplayOrderingDedupAndGaugePriority() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        var config = Config()
        config.agyRemoteHosts = ["d20"]

        func makeSnap(_ email: String, gemini5h: Double, captured: Date, source: String) -> Snapshot {
            Snapshot(
                plan: nil,
                rows: [Quota(id: "gemini-5h", family: "Gemini", window: "5h", remaining: gemini5h, reset: captured.addingTimeInterval(3600))],
                captured: captured,
                account: email,
                source: source
            )
        }

        let snapA = makeSnap("alpha@gmail.com", gemini5h: 40, captured: now, source: "d20")
        let snapB = makeSnap("beta@gmail.com", gemini5h: 90, captured: now, source: "Local")
        let snapC = makeSnap("gamma@gmail.com", gemini5h: 15, captured: now.addingTimeInterval(-7200), source: "d20")

        let snapshots: [String: Snapshot] = [
            Parse.agyAccountKey("alpha@gmail.com"): snapA,
            Parse.agyAccountKey("beta@gmail.com"): snapB,
            Parse.agyAccountKey("gamma@gmail.com"): snapC
        ]
        let active: [AgySource: String] = [
            .remote("d20"): "alpha@gmail.com",
            .local: "beta@gmail.com"
        ]

        // Local active first, remote active second, inactive cached last (stale)
        let list = Parse.agyDisplayAccounts(snapshots: snapshots, activeSources: active, sourceErrors: [:], config: config, now: now)
        XCTAssertEqual(list.map(\.email), ["beta@gmail.com", "alpha@gmail.com", "gamma@gmail.com"])
        XCTAssertEqual(list.map(\.displayLabel), ["beta", "alpha", "gamma"])
        XCTAssertEqual(list[0].activeSource, "Local")
        XCTAssertTrue(list[0].isFresh)
        XCTAssertEqual(list[1].activeSource, "d20")
        XCTAssertTrue(list[1].isFresh)
        XCTAssertNil(list[2].activeSource)
        XCTAssertFalse(list[2].isFresh)

        // Gauge prioritizes fresh local (beta: 90%) over remote (alpha: 40%)
        XCTAssertEqual(
            Parse.gaugeValue(source: .gemini, snapshots: snapshots, errors: [:], config: config, activeAgySources: active, agySourceErrors: [:], now: now) ?? -1,
            90, accuracy: 0.001
        )

        // Fallback: When local errors, gauge falls back to fresh remote (alpha: 40%)
        let localErr: [AgySource: String] = [.local: "agy not signed in"]
        XCTAssertEqual(
            Parse.gaugeValue(source: .gemini, snapshots: snapshots, errors: [:], config: config, activeAgySources: active, agySourceErrors: localErr, now: now) ?? -1,
            40, accuracy: 0.001
        )

        // Same account on both Local and d20 deduplicates into one entry prioritized as Local
        let sameActive: [AgySource: String] = [.remote("d20"): "alpha@gmail.com", .local: "alpha@gmail.com"]
        let dedup = Parse.agyDisplayAccounts(
            snapshots: [Parse.agyAccountKey("alpha@gmail.com"): snapA],
            activeSources: sameActive,
            sourceErrors: [:],
            config: config,
            now: now
        )
        XCTAssertEqual(dedup.count, 1)
        XCTAssertEqual(dedup[0].activeSource, "Local")
        XCTAssertTrue(dedup[0].isFresh)

        // When no remote SSH hosts are configured, remote-sourced cached snapshots are hidden
        var localOnlyConfig = Config()
        localOnlyConfig.agyRemoteHosts = []
        let localOnlyList = Parse.agyDisplayAccounts(
            snapshots: snapshots,
            activeSources: [.local: "beta@gmail.com"],
            sourceErrors: [:],
            config: localOnlyConfig,
            now: now
        )
        XCTAssertEqual(localOnlyList.map(\.email), ["beta@gmail.com"])

        // Colliding local-parts disambiguate with full email
        let colliding: [String: Snapshot] = [
            Parse.agyAccountKey("jason@gmail.com"): makeSnap("jason@gmail.com", gemini5h: 50, captured: now, source: "d20"),
            Parse.agyAccountKey("jason@work.com"): makeSnap("jason@work.com", gemini5h: 80, captured: now.addingTimeInterval(-60), source: "Local")
        ]
        let disambiguated = Parse.agyDisplayAccounts(
            snapshots: colliding,
            activeSources: [.remote("d20"): "jason@gmail.com"],
            sourceErrors: [:],
            config: config,
            now: now
        )
        XCTAssertEqual(disambiguated.map(\.displayLabel), ["jason@gmail.com", "jason@work.com"])

        // Startup state (no active sources verified yet): cached accounts stay visible, sorted newest-first, marked stale
        let startupCached = Parse.agyDisplayAccounts(
            snapshots: snapshots,
            activeSources: [:],
            sourceErrors: [:],
            config: config,
            now: now
        )
        XCTAssertEqual(startupCached.count, 3)
        XCTAssertTrue(startupCached.allSatisfy { !$0.isFresh && $0.activeSource == nil })
        XCTAssertEqual(startupCached.last?.email, "gamma@gmail.com")
    }

    func testMenuOpenRefreshPlanLow5hAndStale() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        var config = Config()
        config.refreshMinutes = 10
        config.agyRemoteHosts = ["d20"]

        func codexSnap(fiveHour: Double?, weekly: Double = 80, captured: Date = now) -> Snapshot {
            Snapshot(plan: "plus", rows: [
                Quota(id: "primary_window", family: "Codex", window: "5h", remaining: fiveHour, reset: nil),
                Quota(id: "secondary_window", family: "Codex", window: "1w", remaining: weekly, reset: nil)
            ], captured: captured)
        }
        func agySnap(_ email: String, gemini5h: Double?, claude5h: Double?, captured: Date = now, source: String) -> Snapshot {
            Snapshot(plan: nil, rows: [
                Quota(id: "gemini-5h", family: "Gemini", window: "5h", remaining: gemini5h, reset: nil),
                Quota(id: "gemini-weekly", family: "Gemini", window: "1w", remaining: 20, reset: nil),
                Quota(id: "3p-5h", family: "Claude + GPT", window: "5h", remaining: claude5h, reset: nil)
            ], captured: captured, account: email, source: source)
        }

        let active: [AgySource: String] = [.local: "local@gmail.com", .remote("d20"): "remote@gmail.com"]
        let healthySnapshots: [String: Snapshot] = [
            "Codex": codexSnap(fiveHour: 50, weekly: 20),
            Parse.agyAccountKey("local@gmail.com"): agySnap("local@gmail.com", gemini5h: 80, claude5h: 50, source: "Local"),
            Parse.agyAccountKey("remote@gmail.com"): agySnap("remote@gmail.com", gemini5h: 60, claude5h: nil, source: "d20")
        ]

        // All fresh and >= 50% (weekly < 50% does not trigger) -> nothing refreshes
        let idle = Parse.menuOpenRefreshPlan(
            lastRefreshAttempt: now.addingTimeInterval(-120),
            snapshots: healthySnapshots,
            errors: [:],
            activeAgySources: active,
            agySourceErrors: [:],
            config: config,
            now: now
        )
        XCTAssertEqual(idle, MenuOpenRefreshPlan(refreshAll: false, refreshCodex: false, agySources: []))

        // Remote account has Claude 5h < 50% -> refreshes only d20
        var lowRemoteSnapshots = healthySnapshots
        lowRemoteSnapshots[Parse.agyAccountKey("remote@gmail.com")] = agySnap("remote@gmail.com", gemini5h: 80, claude5h: 49.9, source: "d20")
        let lowRemote = Parse.menuOpenRefreshPlan(
            lastRefreshAttempt: now.addingTimeInterval(-120),
            snapshots: lowRemoteSnapshots,
            errors: [:],
            activeAgySources: active,
            agySourceErrors: [:],
            config: config,
            now: now
        )
        XCTAssertEqual(lowRemote, MenuOpenRefreshPlan(refreshAll: false, refreshCodex: false, agySources: [.remote("d20")]))

        // Codex 5h < 50% -> refreshes only Codex
        var lowCodexSnapshots = healthySnapshots
        lowCodexSnapshots["Codex"] = codexSnap(fiveHour: 45)
        let lowCodex = Parse.menuOpenRefreshPlan(
            lastRefreshAttempt: now.addingTimeInterval(-120),
            snapshots: lowCodexSnapshots,
            errors: [:],
            activeAgySources: active,
            agySourceErrors: [:],
            config: config,
            now: now
        )
        XCTAssertEqual(lowCodex, MenuOpenRefreshPlan(refreshAll: false, refreshCodex: true, agySources: []))

        // Stale due to error on d20 and Codex -> refreshes both, skips fresh local
        let staleByError = Parse.menuOpenRefreshPlan(
            lastRefreshAttempt: now.addingTimeInterval(-120),
            snapshots: healthySnapshots,
            errors: ["Codex": "Network error"],
            activeAgySources: active,
            agySourceErrors: [.remote("d20"): "d20: network error"],
            config: config,
            now: now
        )
        XCTAssertEqual(staleByError, MenuOpenRefreshPlan(refreshAll: false, refreshCodex: true, agySources: [.remote("d20")]))

        // Stale due to snapshot age (> 2 * refreshSeconds) on local -> refreshes only local
        var agedSnapshots = healthySnapshots
        agedSnapshots[Parse.agyAccountKey("local@gmail.com")] = agySnap("local@gmail.com", gemini5h: 90, claude5h: 90, captured: now.addingTimeInterval(-1300), source: "Local")
        let staleByAge = Parse.menuOpenRefreshPlan(
            lastRefreshAttempt: now.addingTimeInterval(-120),
            snapshots: agedSnapshots,
            errors: [:],
            activeAgySources: active,
            agySourceErrors: [:],
            config: config,
            now: now
        )
        XCTAssertEqual(staleByAge, MenuOpenRefreshPlan(refreshAll: false, refreshCodex: false, agySources: [.local]))

        // Past refresh interval -> full refresh
        let due = Parse.menuOpenRefreshPlan(
            lastRefreshAttempt: now.addingTimeInterval(-600),
            snapshots: healthySnapshots,
            errors: [:],
            activeAgySources: active,
            agySourceErrors: [:],
            config: config,
            now: now
        )
        XCTAssertEqual(due, MenuOpenRefreshPlan(refreshAll: true, refreshCodex: true, agySources: [.local, .remote("d20")]))
    }
}
