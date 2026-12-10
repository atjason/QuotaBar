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
    private static let timeoutSeconds = 30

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

    static func fetch(_ config: Config) async throws -> Snapshot {
        guard let executable = resolveExecutable(config.agyPath) else {
            throw Failure.message("agy CLI not found. Install agy or set its path in Settings.")
        }
        let output = try await runUsage(executable: executable)
        return try Parse.agyUsage(output)
    }

    private static func runUsage(executable: String) async throws -> Data {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .utility).async {
                continuation.resume(with: Result { try readUsage(executable: executable) })
            }
        }
    }

    private static func readUsage(executable: String) throws -> Data {
        let started = DispatchTime.now()
        let environment = ProcessInfo.processInfo.environment
        let proxyEnvironment = ["HTTPS_PROXY", "https_proxy", "HTTP_PROXY", "http_proxy", "ALL_PROXY", "all_proxy"]
            .contains { environment[$0]?.isEmpty == false }
        let systemProxy = CFNetworkCopySystemProxySettings()?.takeRetainedValue() as? [String: Any]
        let systemHTTPSEnabled = (systemProxy?[kCFNetworkProxiesHTTPSEnable as String] as? Int) == 1
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = ["usage", "--json"]
        process.standardInput = FileHandle.nullDevice
        let output = Pipe()
        let errors = Pipe()
        process.standardOutput = output
        process.standardError = errors

        let exited = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in exited.signal() }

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
            usageLog.notice("agy pid=\(processID) stage=\(stage, privacy: .public) elapsed_ms=\(elapsed) limit_s=\(timeoutSeconds) inherited_proxy_env=\(proxyEnvironment) system_https_proxy=\(systemHTTPSEnabled) open_pipes=\(openPipes) stdout_bytes=\(captured[0].count) stderr_bytes=\(captured[1].count) exit=\(exitStatus)")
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
            throw Failure.message("Failed to launch agy CLI. Check path in Settings.")
        }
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

        let timeout = Failure.message("agy usage timed out after \(timeoutSeconds) seconds.")
        let outputLimit = 2_000_000
        let errorLimit = 65_536
        var buffer = [UInt8](repeating: 0, count: 8_192)
        stage = "read_output"
        while openPipes > 0 {
            let now = DispatchTime.now().uptimeNanoseconds
            guard now < deadline.uptimeNanoseconds else {
                stage = "timeout_read_output"
                throw timeout
            }
            let remaining = deadline.uptimeNanoseconds - now
            let ready = poll(&descriptors, nfds_t(descriptors.count), Int32((remaining + 999_999) / 1_000_000))
            if ready == 0 {
                stage = "timeout_read_output"
                throw timeout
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
                    } else {
                        captured[1].append(contentsOf: buffer.prefix(min(count, errorLimit - captured[1].count)))
                    }
                } else if errno != EAGAIN && errno != EINTR {
                    throw readFailure
                }
            }
        }

        guard exited.wait(timeout: deadline) == .success else {
            stage = "timeout_wait_exit"
            throw timeout
        }
        exitStatus = process.terminationStatus
        stage = "exited"
        guard exitStatus == 0 else {
            let errorText = (String(data: captured[1], encoding: .utf8) ?? "").lowercased()
            if errorText.contains("login") || errorText.contains("auth") || errorText.contains("sign in") {
                throw Failure.message("agy is not signed in. Run agy in terminal, then refresh.")
            }
            throw Failure.message("agy usage failed (exit \(process.terminationStatus)). Check agy login and network.")
        }
        guard !captured[0].isEmpty else {
            throw Failure.message("agy returned no quota data. Check agy login.")
        }
        stage = "output_received"
        return captured[0]
    }
}
