import Foundation

/// Finder does not inherit the shell PATH. Prefer the native CLI, not npm's env-node wrapper.
enum CodexExecutable {
    static var url: URL? {
        let environment = ProcessInfo.processInfo.environment
        let home = FileManager.default.homeDirectoryForCurrentUser
        let pathEntries = (environment["PATH"] ?? "").split(separator: ":")
            .filter { $0.hasPrefix("/") }.map { String($0) + "/codex" }
        let candidates = (environment["CODEX_CLI_PATH"].map { [$0] } ?? []) + [
            home.appendingPathComponent(".npm-global/bin/codex").path,
            "/opt/homebrew/bin/codex", "/usr/local/bin/codex",
            home.appendingPathComponent(".local/bin/codex").path,
            "/Applications/ChatGPT.app/Contents/Resources/codex-cli/CodexCLI.app/Contents/MacOS/codex",
            "/Applications/Codex.app/Contents/Resources/codex"
        ] + pathEntries
        for path in candidates where FileManager.default.isExecutableFile(atPath: path) {
            let resolved = URL(fileURLWithPath: path).resolvingSymlinksInPath()
            if resolved.pathExtension == "js" {
                let package = resolved.deletingLastPathComponent().deletingLastPathComponent()
                #if arch(arm64)
                let platform = "darwin-arm64"
                let triple = "aarch64-apple-darwin"
                #else
                let platform = "darwin-x64"
                let triple = "x86_64-apple-darwin"
                #endif
                let nativePaths = [
                    "node_modules/@openai/codex-\(platform)/vendor/\(triple)/bin/codex",
                    "vendor/\(triple)/bin/codex"
                ]
                if let native = nativePaths.map({ package.appendingPathComponent($0) })
                    .first(where: { FileManager.default.isExecutableFile(atPath: $0.path) }) { return native }
                // Never choose a JS wrapper that cannot run in the app's actual environment.
                let nodeAvailable = ((environment["PATH"] ?? "").split(separator: ":").map(String.init)
                    + ["/opt/homebrew/bin", "/usr/local/bin", home.appendingPathComponent(".npm-global/bin").path])
                    .contains { FileManager.default.isExecutableFile(atPath: $0 + "/node") }
                if !nodeAvailable { continue }
            }
            return resolved
        }
        return nil
    }

    static func configure(_ process: Process) throws {
        guard let url else { throw DictationError.refreshUnavailable }
        process.executableURL = url
        var environment = ProcessInfo.processInfo.environment
        let home = FileManager.default.homeDirectoryForCurrentUser
        let paths = [url.deletingLastPathComponent().path, "/opt/homebrew/bin", "/usr/local/bin",
                     home.appendingPathComponent(".npm-global/bin").path,
                     environment["PATH"] ?? "/usr/bin:/bin:/usr/sbin:/sbin"]
        environment["PATH"] = paths.joined(separator: ":")
        process.environment = environment
    }
}
