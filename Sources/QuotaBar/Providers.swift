import Darwin
import Foundation
import QuotaCore

final class NoRedirect: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) { completionHandler(nil) }
}
final class HTTP {
    let session: URLSession
    init() {
        let c = URLSessionConfiguration.ephemeral
        c.urlCache = nil; c.httpCookieStorage = nil; c.urlCredentialStorage = nil; c.httpShouldSetCookies = false
        c.requestCachePolicy = .reloadIgnoringLocalCacheData; c.timeoutIntervalForRequest = 15; c.timeoutIntervalForResource = 25
        session = URLSession(configuration: c, delegate: NoRedirect(), delegateQueue: nil)
    }
    deinit { session.finishTasksAndInvalidate() }
    func data(_ r: URLRequest) async throws -> Data {
        let (d, response) = try await session.data(for: r)
        guard let h = response as? HTTPURLResponse else { throw Failure.message("Invalid HTTP response") }
        guard (200...299).contains(h.statusCode) else { throw Failure.http(h.statusCode) }
        guard d.count <= 2_000_000 else { throw Failure.message("API response too large") }
        return d
    }
}
enum CodexProvider {
    static func fetch(_ config: Config, _ http: HTTP) async throws -> Snapshot {
        let env = ProcessInfo.processInfo.environment
        let home = env["CODEX_HOME"] ?? NSHomeDirectory() + "/.codex"
        let path = config.codexAuthPath.isEmpty ? home + "/auth.json" : (config.codexAuthPath as NSString).expandingTildeInPath
        guard let raw = FileManager.default.contents(atPath: path), raw.count < 1_000_000 else { throw Failure.message("Codex auth.json not found. Sign in separately or set its path.") }
        let obj = try Parse.object(raw)
        guard let tokens = obj["tokens"] as? [String: Any], let access = tokens["access_token"] as? String, !access.isEmpty else { throw Failure.message("No ChatGPT OAuth token in Codex auth.json") }
        var r = try Requests.request("https://chatgpt.com/backend-api/wham/usage", token: access)
        if let id = tokens["account_id"] as? String, !id.isEmpty { r.setValue(id, forHTTPHeaderField: "ChatGPT-Account-Id") }
        do { let data = try await http.data(r); return try Parse.codex(data) }
        catch Failure.http(401) { throw Failure.message("Codex authorization expired. Sign in separately, then refresh.") }
        catch Failure.http(403) { throw Failure.message("Codex quota access denied (403). Check account and network.") }
    }
}
enum AntigravityProvider {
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
        let readFailure = Failure.message("Failed to read agy quota output.")
        var descriptors = try readHandles.map { handle -> pollfd in
            let fd = handle.fileDescriptor
            guard fcntl(fd, F_SETFL, O_NONBLOCK) != -1 else { throw readFailure }
            return pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
        }

        let deadline = DispatchTime.now() + .seconds(15)
        do {
            try process.run()
        } catch {
            throw Failure.message("Failed to launch agy CLI. Check path in Settings.")
        }
        // On macOS, Process launches the child in a new group named by its PID.
        // The group remains addressable if the child exits before its descendants.
        let processGroup = -process.processIdentifier
        defer {
            if kill(processGroup, SIGTERM) == 0 {
                Thread.sleep(forTimeInterval: 0.25)
                kill(processGroup, SIGKILL)
            }
            if process.isRunning { _ = exited.wait(timeout: .now() + .milliseconds(250)) }
        }

        let timeout = Failure.message("agy usage timed out. Check network or agy login.")
        let outputLimit = 2_000_000
        let errorLimit = 65_536
        var captured = [Data(), Data()]
        var buffer = [UInt8](repeating: 0, count: 8_192)
        var openPipes = descriptors.count
        while openPipes > 0 {
            let now = DispatchTime.now().uptimeNanoseconds
            guard now < deadline.uptimeNanoseconds else { throw timeout }
            let remaining = deadline.uptimeNanoseconds - now
            let ready = poll(&descriptors, nfds_t(descriptors.count), Int32((remaining + 999_999) / 1_000_000))
            if ready == 0 { throw timeout }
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

        guard exited.wait(timeout: deadline) == .success else { throw timeout }
        guard process.terminationStatus == 0 else {
            let errorText = (String(data: captured[1], encoding: .utf8) ?? "").lowercased()
            if errorText.contains("login") || errorText.contains("auth") || errorText.contains("sign in") {
                throw Failure.message("agy is not signed in. Run agy in terminal, then refresh.")
            }
            throw Failure.message("agy usage failed (exit \(process.terminationStatus)). Check agy login and network.")
        }
        guard !captured[0].isEmpty else {
            throw Failure.message("agy returned no quota data. Check agy login.")
        }
        return captured[0]
    }
}
