import AppKit
import DictationCore

/// Exercises the real overlay lifecycle with isolated stores and synthetic audio.
/// Capture is disabled: these checks never request screen or microphone access.
enum TopOverlaySelfTest {
    @MainActor
    static func run(root: URL) async -> Int32 {
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.accessory)
        var passed: [String] = []
        do {
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)

            let placement = Fixture(root: root.appendingPathComponent("placement"), reduceMotion: true)
            defer { placement.cleanup() }
            guard let screen = NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) }) ?? NSScreen.main else {
                throw CheckError("No display is available for native window checks")
            }
            // Argument-domain overrides are in-memory only and leave saved user preferences untouched.
            let defaults = UserDefaults.standard
            let priorArguments = defaults.volatileDomain(forName: UserDefaults.argumentDomain)
            var arguments = priorArguments
            arguments["dictationPanelPosition"] = [Double(screen.visibleFrame.midX), Double(screen.visibleFrame.minY + 30)]
            defaults.setVolatileDomain(arguments, forName: UserDefaults.argumentDomain)
            defer { defaults.setVolatileDomain(priorArguments, forName: UserDefaults.argumentDomain) }
            placement.model.preferences.overlayPlacement = .bottom
            placement.controller.update(for: .recording)
            let original = placement.controller.targetFrame
            var safeVisible = screen.visibleFrame
            safeVisible.size.height = min(safeVisible.maxY, screen.frame.maxY - max(screen.safeAreaInsets.top, NSStatusBar.system.thickness)) - safeVisible.minY
            try expect(abs(original.maxY - (safeVisible.maxY - 12)) < 1,
                       "Legacy bottom placement or drag coordinates moved the overlay away from the top")
            try expect(abs(original.midX - screen.frame.midX) < 1,
                       "Top status is not centred on its display")
            try expect(safeVisible.contains(original), "Recording status extends outside the safe display area")
            passed.append("fixed_top_ignores_saved_bottom_and_drag_position")

            let longMessage = String(repeating: "录音设备已断开，请连接麦克风后重新开始。", count: 6)
            placement.controller.update(for: .failed(DictationFailure(message: longMessage, recovery: .none,
                                                                      overlayMessage: longMessage)))
            let expanded = placement.controller.targetFrame
            try expect(abs(expanded.maxY - original.maxY) < 1 && abs(expanded.midX - original.midX) < 1,
                       "Long status text moved the overlay's top edge or centre")
            try expect(expanded.height > original.height, "Long status text did not gain room to wrap")
            try expect(safeVisible.contains(expanded), "Long status text extends outside the safe display area")
            try expect(abs(placement.controller.frame.height - expanded.height) < 1,
                       "Reduce Motion did not update the final geometry immediately")
            passed.append("long_message_wraps_with_fixed_top_and_bounded_frame")

            try await pause(0.25)
            try expect(placement.controller.isVisible && !placement.controller.isExiting,
                       "A warning disappeared before the user acknowledged it")
            placement.controller.dismiss()
            try await waitUntil { placement.controller.displayedState == .hidden }
            placement.controller.update(for: .failed(DictationFailure(transcriptionError: DictationError.emptyTranscript)))
            try await pause(0.25)
            try expect(placement.controller.isVisible && !placement.controller.isExiting,
                       "The no-speech explanation disappeared without acknowledgement")
            placement.controller.dismiss()
            try await waitUntil { placement.controller.displayedState == .hidden }
            passed.append("warning_and_no_speech_wait_for_explicit_dismissal")

            placement.model.preferences.manualPasteHelpDismissed = false
            placement.controller.update(for: .finished(.copied(.accessibilityMissing)))
            try await pause(0.25)
            try expect(placement.controller.displayedState.isHelp && !placement.controller.isExiting,
                       "Manual-paste help expired before acknowledgement")
            placement.controller.dismiss()
            try await waitUntil { placement.controller.displayedState == .hidden }
            try expect(placement.model.preferences.manualPasteHelpDismissed,
                       "Closing manual-paste help did not acknowledge it")
            passed.append("manual_paste_help_stays_until_acknowledged")

            let race = Fixture(root: root.appendingPathComponent("fade-race"))
            defer { race.cleanup() }
            race.controller.update(for: .finished(.pasted(appName: nil)))
            try await waitUntil { race.controller.isExiting }
            race.controller.update(for: .recording)
            try await pause(0.3)
            try expect(race.controller.isVisible && !race.controller.isExiting && race.controller.opacity > 0.99,
                       "An old fade hid the new recording")
            guard case .recording = race.controller.displayedState else {
                throw CheckError("An old fade replaced the new recording content")
            }
            passed.append("old_dismissal_cannot_hide_new_recording")

            let cancelled = Fixture(root: root.appendingPathComponent("cancel"), slowTranscription: true,
                                    pasteHint: 0.4)
            defer { cancelled.cleanup() }
            let source = try makeSyntheticWAV(at: root.appendingPathComponent("fixture.wav"))
            cancelled.clipboard.clearContents()
            cancelled.clipboard.setString("preserve newer clipboard", forType: .string)
            cancelled.model.transcribeFile(source)
            try await waitUntil { cancelled.model.phase == .transcribing }
            cancelled.model.cancel()
            try expect(cancelled.model.captureStopReason == .cancelled, "Cancellation lost its explicit reason")
            try expect(cancelled.controller.displayedState == .message(label: "任务已取消", kind: .info),
                       "Cancellation silently hid the status instead of confirming it")
            try expect(cancelled.controller.isVisible, "Cancellation confirmation was never shown")
            try await pause(0.25)
            try expect(cancelled.clipboard.string(forType: .string) == "preserve newer clipboard",
                       "A late cancelled result overwrote the clipboard")
            let records = cancelled.model.archive.records
            try expect(!records.isEmpty && records.allSatisfy {
                $0.state == .interrupted && cancelled.model.archive.audioExists(for: $0.id)
            }, "Cancellation did not preserve the audio for recovery")
            try await waitUntil { cancelled.controller.displayedState == .hidden }
            passed.append("cancel_is_visible_and_preserves_audio_and_clipboard")

            race.controller.update(for: .finished(.pasted(appName: nil)))
            race.controller.shutdown()
            race.controller.update(for: .recording)
            try await pause(0.3)
            try expect(!race.controller.isVisible && race.controller.displayedState == .hidden,
                       "A callback or timer revived a shut-down overlay")
            passed.append("shutdown_blocks_pending_and_direct_updates")

            report(["ok": true, "count": passed.count, "passed": passed,
                    "screenCapture": false, "microphoneCapture": false, "networkRequests": false])
            return 0
        } catch {
            report(["ok": false, "passed": passed, "error": error.localizedDescription,
                    "screenCapture": false, "microphoneCapture": false, "networkRequests": false])
            return 1
        }
    }

    private struct CheckError: LocalizedError {
        let errorDescription: String?
        init(_ message: String) { errorDescription = message }
    }

    private static func expect(_ value: @autoclosure () -> Bool, _ message: String) throws {
        if !value() { throw CheckError(message) }
    }

    @MainActor
    private static func waitUntil(timeout: TimeInterval = 3, _ condition: () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() && Date() < deadline { try await pause(0.01) }
        try expect(condition(), "Overlay did not reach the expected state before the deadline")
    }

    private static func pause(_ seconds: TimeInterval) async throws {
        try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
    }

    private static func makeSyntheticWAV(at url: URL) throws -> URL {
        var data = Data("RIFF".utf8)
        func word(_ value: UInt32) {
            var little = value.littleEndian
            withUnsafeBytes(of: &little) { data.append(contentsOf: $0) }
        }
        func short(_ value: UInt16) {
            var little = value.littleEndian
            withUnsafeBytes(of: &little) { data.append(contentsOf: $0) }
        }
        word(356); data.append(Data("WAVEfmt ".utf8)); word(16)
        short(1); short(1); word(16_000); word(32_000); short(2); short(16)
        data.append(Data("data".utf8)); word(320); data.append(Data(count: 320))
        try data.write(to: url)
        return url
    }

    private static func report(_ value: [String: Any]) {
        if let data = try? JSONSerialization.data(withJSONObject: value, options: [.prettyPrinted, .sortedKeys]) {
            FileHandle.standardOutput.write(data + Data("\n".utf8))
        }
    }

    @MainActor
    private final class Fixture {
        let suite = "recho.top-overlay-check.\(UUID().uuidString)"
        let defaults: UserDefaults
        let clipboard: NSPasteboard
        let model: AppModel
        let controller: DictationPanelController

        init(root: URL, reduceMotion: Bool = false, slowTranscription: Bool = false,
             pasteHint: TimeInterval = 0.08) {
            defaults = UserDefaults(suiteName: suite)!
            clipboard = NSPasteboard.withUniqueName()
            let preferences = AppPreferences(defaults: defaults)
            preferences.automaticPaste = false
            preferences.manualPasteHelpDismissed = true
            preferences.soundCues = false
            let transcriber: @Sendable (URL) async throws -> String = { _ in
                if slowTranscription { try? await Task.sleep(nanoseconds: 300_000_000) }
                return "Synthetic overlay check transcript"
            }
            model = AppModel(preferences: preferences, pasteboard: clipboard,
                             history: TranscriptionHistory(fileURL: root.appendingPathComponent("history.json")),
                             archive: RecordingArchive(rootURL: root.appendingPathComponent("Recordings")),
                             transcribeAudio: transcriber)
            let timing = OverlayTiming(resize: 0.06, entrance: 0.02, exit: 0.15, reducedFade: 0.02,
                                       success: 0.06, noSpeech: 0.04, warning: 0.04,
                                       pasteHint: pasteHint, help: 0.04)
            controller = DictationPanelController(model: model, timing: timing,
                                                 reduceMotion: { reduceMotion })
        }

        func cleanup() {
            controller.shutdown()
            model.cleanup()
            clipboard.releaseGlobally()
            defaults.removePersistentDomain(forName: suite)
        }
    }
}
