import Foundation

struct CodexTokenRefresh {
    static var executable: URL? {
        CodexExecutable.url
    }

    static func refresh() async throws -> CodexCredentials {
        try await CodexRefreshCoordinator.shared.refresh { try await performRefresh() }
    }

    private static func performRefresh() async throws -> CodexCredentials {
        try Task.checkCancellation()
        let session = try CodexProcessSession(timeout: 30, failure: .refreshFailed)
        defer { session.close() }
        func send(_ object: [String: Any]) throws { try session.send(object) }
        try send(["id": 1, "method": "initialize", "params": [
            "clientInfo": ["name": "codex_dictation", "version": "0.1.0"],
            "capabilities": ["experimentalApi": true]
        ]])
        return try await withTaskCancellationHandler {
          for try await line in session.lines {
            try Task.checkCancellation()
            guard let data = line.data(using: .utf8),
                  let message = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let id = message["id"] as? Int else { continue }
            if message["error"] != nil { throw DictationError.refreshFailed }
            if id == 1 {
                try send(["method": "initialized"])
                try send(["id": 2, "method": "getAuthStatus", "params": ["includeToken": true, "refreshToken": true]])
            } else if id == 2 {
                guard let result = message["result"] as? [String: Any],
                      result["authMethod"] as? String == "chatgpt",
                      let token = result["authToken"] as? String, !token.isEmpty,
                      let claims = CodexCredentials.jwtPayload(token),
                      let auth = claims["https://api.openai.com/auth"] as? [String: Any],
                      let accountID = auth["chatgpt_account_id"] as? String, !accountID.isEmpty else { throw DictationError.refreshFailed }
                return CodexCredentials.from(token: token, accountID: accountID)
            }
          }
          throw DictationError.refreshFailed
        } onCancel: {
            session.cancel()
        }
    }
}
