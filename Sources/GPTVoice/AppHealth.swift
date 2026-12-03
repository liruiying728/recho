import AppKit
import AVFoundation
import DictationCore

/// Diagnostic metadata only: never credentials, transcripts, recording contents, or account IDs.
@MainActor
enum AppHealth {
    static var reportDestination: URL?
    static var enabled = false

    static func snapshot(_ model: AppModel) -> [String: Any] {
        var result: [String: Any] = [
            "version": Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "development",
            "bundleID": Bundle.main.bundleIdentifier ?? "unbundled",
            "appPath": Bundle.main.bundleURL.path,
            "pid": ProcessInfo.processInfo.processIdentifier,
            "microphone": model.microphone.title,
            "microphoneCode": AudioCapture.microphoneStatus.rawValue,
            "inputDeviceAvailable": AVCaptureDevice.default(for: .audio) != nil,
            "accessibility": model.accessibilityTrusted,
            "nativeCodexCLI": CodexAuthentication.executablePath?.hasSuffix("/codex") == true,
            "codexCLIAvailable": model.cliAvailable,
            "connection": model.connection.title,
            "phase": model.statusText
        ]
        if let error = model.authError { result["authError"] = error }
        if case .failed(let failure) = model.phase { result["lastError"] = failure.message }
        if #available(macOS 14.0, *) {
            result["audioApplicationPermission"] = AVAudioApplication.shared.recordPermission.rawValue
        }
        return result
    }

    static func json(_ model: AppModel) -> Data? {
        try? JSONSerialization.data(withJSONObject: snapshot(model), options: [.prettyPrinted, .sortedKeys])
    }

    static func write(_ model: AppModel) {
        guard enabled || reportDestination != nil else { return }
        guard let data = json(model) else { return }
        let target = reportDestination ?? TranscriptionHistory.defaultFileURL.deletingLastPathComponent()
            .appendingPathComponent("diagnostics.json")
        do {
            try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
            try data.write(to: target, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: target.path)
        } catch { /* A diagnostic write never blocks recording or overwrites archive errors. */ }
    }

    /// Executes in a LaunchServices-started GUI process. Does not start microphone capture.
    static func runGUIReport(_ model: AppModel) async {
        model.refreshStatus()
        var report = snapshot(model)
        do {
            _ = try await CodexAuthentication.refresh()
            report["authRefreshOK"] = true
        } catch {
            report["authRefreshOK"] = false
            report["authRefreshError"] = error.localizedDescription
        }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("echo-audio-prepare-\(UUID().uuidString)")
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
            let url = directory.appendingPathComponent("prepare-only.wav")
            let recorder = try AudioCapture.prepareRecorder(at: url)
            recorder.stop() // No record() call: no microphone samples are captured.
            report["recorderPreparedWithoutCapture"] = FileManager.default.fileExists(atPath: url.path)
        } catch {
            report["recorderPreparedWithoutCapture"] = false
            report["recorderPreparationError"] = error.localizedDescription
        }
        try? FileManager.default.removeItem(at: directory)
        if let target = reportDestination, let data = try? JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys]) {
            try? data.write(to: target, options: .atomic)
        }
        NSApp.terminate(nil)
    }
}
