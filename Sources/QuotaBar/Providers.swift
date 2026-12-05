import Foundation
import QuotaCore

final class NoRedirect: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) { completionHandler(nil) }
}
final class HTTP {
    let session: URLSession
    init(_ config: Config) {
        let c = URLSessionConfiguration.ephemeral
        c.urlCache = nil; c.httpCookieStorage = nil; c.urlCredentialStorage = nil; c.httpShouldSetCookies = false
        c.requestCachePolicy = .reloadIgnoringLocalCacheData; c.timeoutIntervalForRequest = 15; c.timeoutIntervalForResource = 25
        if config.proxyMode == "localHTTP" {
            c.connectionProxyDictionary = ["HTTPEnable": 1, "HTTPProxy": "127.0.0.1", "HTTPPort": config.proxyPort, "HTTPSEnable": 1, "HTTPSProxy": "127.0.0.1", "HTTPSPort": config.proxyPort]
        }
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
        let output = try await runUsage(executable: executable, config: config)
        return try Parse.agyUsage(output)
    }

    private static func runUsage(executable: String, config: Config) async throws -> Data {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .utility).async {
                let proc = Process()
                proc.executableURL = URL(fileURLWithPath: executable)
                proc.arguments = ["usage", "--json"]
                proc.standardInput = FileHandle.nullDevice
                let outPipe = Pipe(), errPipe = Pipe()
                proc.standardOutput = outPipe
                proc.standardError = errPipe
                var env = ProcessInfo.processInfo.environment
                if config.proxyMode == "localHTTP" {
                    let proxy = "http://127.0.0.1:\(config.proxyPort)"
                    env["HTTP_PROXY"] = proxy; env["HTTPS_PROXY"] = proxy
                    env["http_proxy"] = proxy; env["https_proxy"] = proxy
                }
                proc.environment = env

                let lock = NSLock()
                var timedOut = false
                let timeout = DispatchWorkItem {
                    lock.lock(); timedOut = true; lock.unlock()
                    if proc.isRunning { proc.terminate() }
                }
                DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 15, execute: timeout)

                do {
                    try proc.run()
                } catch {
                    timeout.cancel()
                    continuation.resume(throwing: Failure.message("Failed to launch agy CLI. Check path in Settings."))
                    return
                }

                let group = DispatchGroup()
                var outData = Data(), errData = Data()
                group.enter()
                DispatchQueue.global(qos: .utility).async {
                    outData = (try? outPipe.fileHandleForReading.readToEnd()) ?? Data()
                    group.leave()
                }
                group.enter()
                DispatchQueue.global(qos: .utility).async {
                    errData = (try? errPipe.fileHandleForReading.readToEnd()) ?? Data()
                    group.leave()
                }
                proc.waitUntilExit()
                group.wait()
                timeout.cancel()

                lock.lock(); let didTimeout = timedOut; lock.unlock()
                if didTimeout {
                    continuation.resume(throwing: Failure.message("agy usage timed out. Check network or agy login."))
                    return
                }
                guard proc.terminationStatus == 0 else {
                    let errText = (String(data: errData, encoding: .utf8) ?? "").lowercased()
                    if errText.contains("login") || errText.contains("auth") || errText.contains("sign in") {
                        continuation.resume(throwing: Failure.message("agy is not signed in. Run agy in terminal, then refresh."))
                    } else {
                        continuation.resume(throwing: Failure.message("agy usage failed (exit \(proc.terminationStatus)). Check agy login and network."))
                    }
                    return
                }
                guard !outData.isEmpty else {
                    continuation.resume(throwing: Failure.message("agy returned no quota data. Check agy login."))
                    return
                }
                guard outData.count <= 2_000_000 else {
                    continuation.resume(throwing: Failure.message("agy quota response too large"))
                    return
                }
                continuation.resume(returning: outData)
            }
        }
    }
}
