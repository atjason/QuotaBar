import CFNetwork
import Darwin
import Foundation
import OSLog
import QuotaCore

private let usageLog = Logger(subsystem: "net.toolinbox.quota-bar", category: "usage")

final class UsageSessionDelegate: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) { completionHandler(nil) }

    func urlSession(_ session: URLSession, task: URLSessionTask, didFinishCollecting metrics: URLSessionTaskMetrics) {
        let duration = Int(metrics.taskInterval.duration * 1_000)
        let id = task.taskIdentifier
        if metrics.transactionMetrics.isEmpty {
            usageLog.notice("Codex task=\(id) elapsed_ms=\(duration) transactions=0")
        }
        for (index, transaction) in metrics.transactionMetrics.enumerated() {
            let status = (transaction.response as? HTTPURLResponse)?.statusCode ?? 0
            let stage: String
            if transaction.responseStartDate != nil { stage = "response" }
            else if transaction.requestStartDate != nil { stage = "request" }
            else if transaction.secureConnectionStartDate != nil && transaction.secureConnectionEndDate == nil { stage = "tls" }
            else if transaction.connectStartDate != nil && transaction.connectEndDate == nil { stage = "connect" }
            else if transaction.domainLookupStartDate != nil && transaction.domainLookupEndDate == nil { stage = "dns" }
            else { stage = "before_request" }
            usageLog.notice("Codex task=\(id) transaction=\(index) elapsed_ms=\(duration) proxy=\(transaction.isProxyConnection) reused=\(transaction.isReusedConnection) stage=\(stage, privacy: .public) status=\(status)")
        }
    }
}
final class HTTP {
    let session: URLSession
    init() {
        let c = URLSessionConfiguration.ephemeral
        c.urlCache = nil; c.httpCookieStorage = nil; c.urlCredentialStorage = nil; c.httpShouldSetCookies = false
        c.requestCachePolicy = .reloadIgnoringLocalCacheData; c.timeoutIntervalForRequest = 15; c.timeoutIntervalForResource = 25
        session = URLSession(configuration: c, delegate: UsageSessionDelegate(), delegateQueue: nil)
    }
    deinit { session.finishTasksAndInvalidate() }
    func data(_ r: URLRequest) async throws -> Data {
        let (d, response): (Data, URLResponse)
        do {
            (d, response) = try await session.data(for: r)
        } catch {
            let failure = error as NSError
            let streamDomain = failure.userInfo["_kCFStreamErrorDomainKey"] as? Int ?? 0
            let streamCode = failure.userInfo["_kCFStreamErrorCodeKey"] as? Int ?? 0
            usageLog.error("Codex domain=\(failure.domain, privacy: .public) code=\(failure.code) stream_domain=\(streamDomain) stream_code=\(streamCode)")
            throw error
        }
        guard let h = response as? HTTPURLResponse else { throw Failure.message("Invalid HTTP response") }
        guard (200...299).contains(h.statusCode) else { throw Failure.http(h.statusCode) }
        guard d.count <= 2_000_000 else { throw Failure.message("API response too large") }
        return d
    }
}
struct CodexProvider {
    private let accessToken: String
    let accountID: String?

    init(_ config: Config) throws {
        let env = ProcessInfo.processInfo.environment
        let home = env["CODEX_HOME"] ?? NSHomeDirectory() + "/.codex"
        let path = config.codexAuthPath.isEmpty ? home + "/auth.json" : (config.codexAuthPath as NSString).expandingTildeInPath
        guard let raw = FileManager.default.contents(atPath: path), raw.count < 1_000_000 else { throw Failure.message("Codex auth.json not found. Sign in separately or set its path.") }
        let obj = try Parse.object(raw)
        guard let tokens = obj["tokens"] as? [String: Any], let access = tokens["access_token"] as? String, !access.isEmpty else { throw Failure.message("No ChatGPT OAuth token in Codex auth.json") }
        accessToken = access
        accountID = (tokens["account_id"] as? String).flatMap { $0.isEmpty ? nil : $0 }
    }

    private func request(_ endpoint: String) throws -> URLRequest {
        var r = try Requests.request("https://chatgpt.com/backend-api/wham/\(endpoint)", token: accessToken)
        if let accountID { r.setValue(accountID, forHTTPHeaderField: "ChatGPT-Account-Id") }
        return r
    }

    func fetch(_ http: HTTP) async throws -> Snapshot {
        let r = try request("usage")
        do { let data = try await http.data(r); return try Parse.codex(data) }
        catch Failure.http(401) { throw Failure.message("Codex authorization expired. Sign in separately, then refresh.") }
        catch Failure.http(403) { throw Failure.message("Codex quota access denied (403). Check account and network.") }
    }

    func fetchResetCredits(_ http: HTTP) async throws -> CodexResetCredits {
        try await Parse.codexResetCredits(http.data(request("rate-limit-reset-credits")))
    }
}
enum AntigravityProvider {
    private static let statusTimeoutSeconds = 12
    private static let usageTimeoutSeconds = 30
    private static let remoteTimeoutSeconds = 45

    private struct ProcessResult {
        let stdout: Data
        let stderr: Data
        let exitStatus: Int32
    }

    private static func resolveExecutable(_ configured: String) -> String? {
        let fm = FileManager.default
        if !configured.isEmpty {
            let expanded = (configured as NSString).expandingTildeInPath
            return fm.isExecutableFile(atPath: expanded) ? expanded : nil
        }
        var candidates = [
            NSHomeDirectory() + "/.local/bin/agy",
            "/opt/homebrew/bin/agy",
            "/usr/local/bin/agy",
            NSHomeDirectory() + "/bin/agy"
        ]
        if let pathEnv = ProcessInfo.processInfo.environment["PATH"] {
            for dir in pathEnv.split(separator: ":") where !dir.isEmpty {
                let full = String(dir) + "/agy"
                if !candidates.contains(full) { candidates.append(full) }
            }
        }
        return candidates.first { fm.isExecutableFile(atPath: $0) }
    }

    static func fetch(source: AgySource, config: Config) async throws -> Snapshot {
        switch source {
        case .local:
            return try await fetchLocal(config)
        case .remote(let host):
            return try await fetchRemote(host: host, config: config)
        }
    }

    static func fetch(_ config: Config) async throws -> Snapshot {
        try await fetchLocal(config)
    }

    private static func fetchLocal(_ config: Config) async throws -> Snapshot {
        guard let executable = resolveExecutable(config.agyPath) else {
            throw Failure.message("agy CLI not found. Install agy or set its path in Settings.")
        }
        return try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .utility).async {
                continuation.resume(with: Result {
                    let email = try readLocalAccount(executable: executable)
                    let usage = try readLocalUsage(executable: executable)
                    let parsed = try Parse.agyUsage(usage)
                    return Snapshot(
                        plan: parsed.plan,
                        rows: parsed.rows,
                        captured: parsed.captured,
                        note: parsed.note,
                        account: email,
                        source: AgySource.local.displayName
                    )
                })
            }
        }
    }

    private static func fetchRemote(host: String, config: Config) async throws -> Snapshot {
        guard Config.isValidSSHHost(host) else {
            throw Failure.message("\(host): invalid SSH host alias.")
        }
        let sshPath = "/usr/bin/ssh"
        guard FileManager.default.isExecutableFile(atPath: sshPath) else {
            throw Failure.message("System ssh client not found at /usr/bin/ssh.")
        }
        let remoteCommand = try buildRemoteCommand(configuredPath: config.agyRemotePath)
        let args = [
            "-o", "BatchMode=yes",
            "-o", "ConnectTimeout=10",
            "-o", "ServerAliveInterval=5",
            "-o", "ServerAliveCountMax=2",
            "--", host, remoteCommand
        ]
        return try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .utility).async {
                continuation.resume(with: Result {
                    let res = try runProcess(
                        executable: sshPath,
                        arguments: args,
                        timeoutSeconds: remoteTimeoutSeconds,
                        label: "ssh:\(host)",
                        timeoutMessage: "\(host): SSH quota check timed out after \(remoteTimeoutSeconds)s.",
                        isCompleteOutput: { data in
                            data.last == 0x0A && (try? Parse.agyRemoteOutput(data, source: host)) != nil
                        }
                    )
                    if res.exitStatus != 0 {
                        if let parsed = try? Parse.agyRemoteOutput(res.stdout, source: host) {
                            return parsed
                        }
                        throw classifyRemoteError(host: host, exitStatus: res.exitStatus, stdout: res.stdout, stderr: res.stderr)
                    }
                    return try Parse.agyRemoteOutput(res.stdout, source: host)
                })
            }
        }
    }

    private static func buildRemoteCommand(configuredPath: String) throws -> String {
        let trimmed = configuredPath.trimmingCharacters(in: .whitespacesAndNewlines)
        let locateBlock: String
        if !trimmed.isEmpty {
            guard !trimmed.contains("'"), !trimmed.contains("\n"), !trimmed.contains("\0") else {
                throw Failure.message("Invalid remote agy path in Settings.")
            }
            locateBlock = "AGY='\(trimmed)'; [ -x \"$AGY\" ] || { echo QUOTABAR_AGY_NOT_FOUND >&2; exit 127; }"
        } else {
            locateBlock = """
            AGY=""
            for p in "$HOME/.local/bin/agy" /usr/local/bin/agy /opt/homebrew/bin/agy "$HOME/bin/agy"; do
              if [ -x "$p" ]; then AGY="$p"; break; fi
            done
            if [ -z "$AGY" ]; then AGY=$(command -v agy 2>/dev/null || true); fi
            [ -n "$AGY" ] && [ -x "$AGY" ] || { echo QUOTABAR_AGY_NOT_FOUND >&2; exit 127; }
            """
        }
        return """
        \(locateBlock)
        OK=0
        for _i in 1 2 3; do
          if "$AGY" login --status; then OK=1; break; fi
          sleep 1
        done
        [ "$OK" -eq 1 ] || exit 1
        printf '\\n\(Parse.agyRemoteDelimiter)\\n'
        for _i in 1 2 3; do
          if "$AGY" usage --json; then exit 0; fi
          sleep 1
        done
        exit 1
        """
    }

    private static func classifyRemoteError(host: String, exitStatus: Int32, stdout: Data, stderr: Data) -> Failure {
        let stdoutText = String(data: stdout, encoding: .utf8) ?? ""
        let stderrText = String(data: stderr, encoding: .utf8) ?? ""
        let text = (stderrText + "\n" + stdoutText).lowercased()
        let passedLogin = stdoutText.contains(Parse.agyRemoteDelimiter)
        if exitStatus == 127 || text.contains("quotabar_agy_not_found") {
            return Failure.message("\(host): agy CLI not found on remote host.")
        }
        if exitStatus == 255 {
            if text.contains("timed out") {
                return Failure.message("\(host): SSH connection timed out.")
            }
            if text.contains("permission denied") || text.contains("host key verification failed") {
                return Failure.message("\(host): SSH authentication failed.")
            }
            if text.contains("could not resolve") || text.contains("no route") || text.contains("connection refused") {
                return Failure.message("\(host): remote host unreachable.")
            }
            return Failure.message("\(host): SSH connection failed.")
        }
        let isNetworkError = text.contains("could not verify saved credentials")
            || text.contains("oauth2")
            || text.contains("eof")
            || text.contains("timed out")
            || text.contains("timeout")
            || text.contains("connection reset")
            || text.contains("tls")
        if passedLogin {
            if isNetworkError {
                return Failure.message("\(host): network error fetching remote agy quota.")
            }
            if text.contains("not signed in") || text.contains("login") || text.contains("sign in") || text.contains("auth") {
                return Failure.message("\(host): agy is not signed in on remote host.")
            }
            return Failure.message("\(host): remote agy usage failed (exit \(exitStatus)).")
        }
        if isNetworkError {
            return Failure.message("\(host): network error verifying remote agy account.")
        }
        if text.contains("not signed in") || text.contains("login") || text.contains("sign in") {
            return Failure.message("\(host): agy is not signed in on remote host.")
        }
        return Failure.message("\(host): remote agy check failed (exit \(exitStatus)).")
    }

    private static func readLocalAccount(executable: String) throws -> String {
        var lastResult: ProcessResult?
        for attempt in 0..<2 {
            let res = try runProcess(
                executable: executable,
                arguments: ["login", "--status"],
                timeoutSeconds: statusTimeoutSeconds,
                label: "local:status",
                timeoutMessage: "agy login status timed out after \(statusTimeoutSeconds) seconds."
            )
            lastResult = res
            let combined = (String(data: res.stdout, encoding: .utf8) ?? "") + "\n" + (String(data: res.stderr, encoding: .utf8) ?? "")
            if res.exitStatus == 0, let email = Parse.agyAccountEmail(combined) {
                return email
            }
            let lower = combined.lowercased()
            if lower.contains("not signed in") || lower.contains("sign in") || attempt == 1 {
                break
            }
        }
        let errText = (String(data: lastResult?.stderr ?? Data(), encoding: .utf8) ?? "").lowercased()
        if errText.contains("not signed in") || errText.contains("sign in") || errText.contains("login") {
            throw Failure.message("agy is not signed in. Run agy in terminal, then refresh.")
        }
        throw Failure.message("Could not verify local agy account. Check agy login and network.")
    }

    private static func readLocalUsage(executable: String) throws -> Data {
        let res = try runProcess(
            executable: executable,
            arguments: ["usage", "--json"],
            timeoutSeconds: usageTimeoutSeconds,
            label: "local:usage",
            timeoutMessage: "agy usage timed out after \(usageTimeoutSeconds) seconds.",
            isCompleteOutput: { data in
                data.last == 0x0A && (try? Parse.agyUsage(data)) != nil
            }
        )
        if res.exitStatus != 0 {
            if !res.stdout.isEmpty, (try? Parse.agyUsage(res.stdout)) != nil {
                return res.stdout
            }
            let errorText = (String(data: res.stderr, encoding: .utf8) ?? "").lowercased()
            if errorText.contains("login") || errorText.contains("auth") || errorText.contains("sign in") {
                throw Failure.message("agy is not signed in. Run agy in terminal, then refresh.")
            }
            throw Failure.message("agy usage failed (exit \(res.exitStatus)). Check agy login and network.")
        }
        guard !res.stdout.isEmpty else {
            throw Failure.message("agy returned no quota data. Check agy login.")
        }
        return res.stdout
    }

    private static func runProcess(
        executable: String,
        arguments: [String],
        timeoutSeconds: Int,
        label: String,
        timeoutMessage: String,
        isCompleteOutput: ((Data) -> Bool)? = nil
    ) throws -> ProcessResult {
        let started = DispatchTime.now()
        let environment = ProcessInfo.processInfo.environment
        let proxyEnvironment = ["HTTPS_PROXY", "https_proxy", "HTTP_PROXY", "http_proxy", "ALL_PROXY", "all_proxy"]
            .contains { environment[$0]?.isEmpty == false }
        let systemProxy = CFNetworkCopySystemProxySettings()?.takeRetainedValue() as? [String: Any]
        let systemHTTPSEnabled = (systemProxy?[kCFNetworkProxiesHTTPSEnable as String] as? Int) == 1
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.standardInput = FileHandle.nullDevice
        let output = Pipe()
        let errors = Pipe()
        process.standardOutput = output
        process.standardError = errors

        let exited = DispatchSemaphore(value: 0)
        let exitLock = NSLock()
        var processDidExit = false
        process.terminationHandler = { _ in
            exitLock.lock()
            processDidExit = true
            exitLock.unlock()
            exited.signal()
        }

        let readHandles = [output.fileHandleForReading, errors.fileHandleForReading]
        defer { for handle in readHandles { try? handle.close() } }
        var stage = "pipes"
        var captured = [Data(), Data()]
        var openPipes = readHandles.count
        var processID: Int32 = 0
        var exitStatus: Int32 = -1
        var elapsedBeforeCleanup: UInt64?
        defer {
            let elapsed = elapsedBeforeCleanup ?? (DispatchTime.now().uptimeNanoseconds - started.uptimeNanoseconds) / 1_000_000
            usageLog.notice("agy label=\(label, privacy: .public) pid=\(processID) stage=\(stage, privacy: .public) elapsed_ms=\(elapsed) limit_s=\(timeoutSeconds) inherited_proxy_env=\(proxyEnvironment) system_https_proxy=\(systemHTTPSEnabled) open_pipes=\(openPipes) stdout_bytes=\(captured[0].count) stderr_bytes=\(captured[1].count) exit=\(exitStatus)")
        }
        let readFailure = Failure.message("Failed to read agy quota output.")
        var descriptors = try readHandles.map { handle -> pollfd in
            let fd = handle.fileDescriptor
            guard fcntl(fd, F_SETFL, O_NONBLOCK) != -1 else { throw readFailure }
            return pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
        }

        stage = "launch"
        let deadline = DispatchTime.now() + .seconds(timeoutSeconds)
        do {
            try process.run()
        } catch {
            throw Failure.message("Failed to launch \(label). Check path and configuration.")
        }
        try? output.fileHandleForWriting.close()
        try? errors.fileHandleForWriting.close()
        // On macOS, Process launches the child in a new group named by its PID.
        // The group remains addressable if the child exits before its descendants.
        processID = process.processIdentifier
        let processGroup = -processID
        defer {
            elapsedBeforeCleanup = (DispatchTime.now().uptimeNanoseconds - started.uptimeNanoseconds) / 1_000_000
            if kill(processGroup, SIGTERM) == 0 {
                Thread.sleep(forTimeInterval: 0.25)
                kill(processGroup, SIGKILL)
            }
            if process.isRunning { _ = exited.wait(timeout: .now() + .milliseconds(250)) }
        }

        let timeout = Failure.message(timeoutMessage)
        let outputLimit = 2_000_000
        let errorLimit = 65_536
        var buffer = [UInt8](repeating: 0, count: 8_192)
        var completeOutputSince: UInt64?
        let completeGraceNs: UInt64 = 1_500_000_000
        var finishedEarlyWithCompleteOutput = false
        stage = "read_output"
        while openPipes > 0 {
            let now = DispatchTime.now().uptimeNanoseconds
            guard now < deadline.uptimeNanoseconds else {
                stage = "timeout_read_output"
                throw timeout
            }
            exitLock.lock()
            let exitedNow = processDidExit
            exitLock.unlock()
            if let since = completeOutputSince, now - since >= completeGraceNs {
                finishedEarlyWithCompleteOutput = true
                stage = "complete_output_grace"
                break
            }
            let remainingMs = Int32(min(UInt64(Int32.max), (deadline.uptimeNanoseconds - now + 999_999) / 1_000_000))
            let pollMs = exitedNow ? min(remainingMs, 50) : min(remainingMs, 100)
            let ready = poll(&descriptors, nfds_t(descriptors.count), pollMs)
            if ready == 0 {
                if exitedNow {
                    // Process exited and no further buffered bytes are pending (e.g. descendant kept pipe open).
                    break
                }
                continue
            }
            if ready < 0 {
                if errno == EINTR { continue }
                throw readFailure
            }

            for index in descriptors.indices where descriptors[index].revents != 0 {
                let count = buffer.withUnsafeMutableBytes { read(descriptors[index].fd, $0.baseAddress, $0.count) }
                if count == 0 {
                    descriptors[index].fd = -1
                    openPipes -= 1
                } else if count > 0 {
                    if index == 0 {
                        guard captured[0].count + count <= outputLimit else {
                            throw Failure.message("agy quota response too large")
                        }
                        captured[0].append(contentsOf: buffer.prefix(count))
                        if completeOutputSince == nil, let check = isCompleteOutput, check(captured[0]) {
                            completeOutputSince = DispatchTime.now().uptimeNanoseconds
                        }
                    } else {
                        captured[1].append(contentsOf: buffer.prefix(min(count, errorLimit - captured[1].count)))
                    }
                } else if errno != EAGAIN && errno != EINTR {
                    throw readFailure
                }
            }
        }

        if finishedEarlyWithCompleteOutput {
            return ProcessResult(stdout: captured[0], stderr: captured[1], exitStatus: 0)
        }
        guard exited.wait(timeout: deadline) == .success else {
            stage = "timeout_wait_exit"
            throw timeout
        }
        exitStatus = process.terminationStatus
        stage = "exited"
        return ProcessResult(stdout: captured[0], stderr: captured[1], exitStatus: exitStatus)
    }
}
