import Foundation

public enum CodexAuthentication {
    public static var cliAvailable: Bool { CodexTokenRefresh.executable != nil }
    public static var executablePath: String? { CodexExecutable.url?.path }

    public static func refresh() async throws -> CodexCredentials {
        try await CodexTokenRefresh.refresh()
    }

    static func trustedLoginURL(_ address: String) -> URL? {
        guard let url = URL(string: address), url.scheme?.lowercased() == "https",
              url.user == nil, url.password == nil, url.port == nil || url.port == 443,
              ["auth.openai.com", "auth.chatgpt.com", "chatgpt.com"].contains(url.host?.lowercased() ?? "") else { return nil }
        return url
    }

    public static func signIn(openURL: @escaping (URL) async -> Void) async throws {
        try Task.checkCancellation()
        let session = try CodexProcessSession(timeout: 600, failure: .signInFailed)
        defer { session.close() }
        func send(_ object: [String: Any]) throws { try session.send(object) }
        try await withTaskCancellationHandler {
            try send(["id": 1, "method": "initialize", "params": [
                "clientInfo": ["name": "codex_dictation", "version": "0.1.0"],
                "capabilities": ["experimentalApi": true]
            ]])
            for try await line in session.lines {
                try Task.checkCancellation()
                guard let data = line.data(using: .utf8),
                      let message = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { continue }
                if message["error"] != nil { throw DictationError.signInFailed }
                if message["id"] as? Int == 1 {
                    try send(["method": "initialized"])
                    try send(["id": 2, "method": "account/login/start", "params": ["type": "chatgpt"]])
                } else if message["id"] as? Int == 2 {
                    guard let result = message["result"] as? [String: Any],
                          let address = result["authUrl"] as? String,
                          let url = Self.trustedLoginURL(address) else {
                        throw DictationError.signInFailed
                    }
                    await openURL(url)
                } else if message["method"] as? String == "account/login/completed" {
                    guard let params = message["params"] as? [String: Any],
                          params["success"] as? Bool == true else { throw DictationError.signInFailed }
                    return
                }
            }
            throw DictationError.signInFailed
        } onCancel: {
            session.cancel()
        }
    }
}
