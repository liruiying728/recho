import AppKit

/// Runs the production AppModel actions with a synthetic capture and transcriber.
/// No microphone, screen capture, global events, or network requests are used.
enum DiscardRecordingSelfTest {
    @MainActor
    static func run(root: URL) async -> Int32 {
        _ = NSApplication.shared
        var passed: [String] = []
        do {
            let manager = FileManager.default
            try manager.createDirectory(at: root, withIntermediateDirectories: true)
            let interrupted = Fixture(root: root.appendingPathComponent("capture-interruption"),
                                      delayedTranscription: true)
            defer { interrupted.cleanup() }
            let overlay = DictationPanelController(model: interrupted.model,
                timing: OverlayTiming(entrance: 0.02, exit: 0.04, reducedFade: 0.02),
                reduceMotion: { true })
            defer { overlay.shutdown() }
            interrupted.model.startDictation()
            try await waitUntil("Synthetic recording did not start") { interrupted.model.phase == .recording }
            try interrupted.capture.interrupt(.deviceFailure)
            try expect(interrupted.model.phase == .transcribing
                       && overlay.displayedDetail == "录音设备或采集异常 · 正在转写已录部分",
                       "Interruption did not replace the recording signal with the real cause")
            try await waitUntil("Transcription of the interrupted recording did not finish") { !interrupted.model.phase.isBusy }
            try expect(overlay.displayedDetail?.hasPrefix("录音设备或采集异常 ·") == true
                       && interrupted.archive.records.first?.text == "Synthetic transcript",
                       "The finish state lost the interruption or the partial transcript")
            try await Task.sleep(nanoseconds: 400_000_000)
            try expect(overlay.isVisible && !overlay.isExiting,
                       "The interruption disappeared before acknowledgement")
            interrupted.model.dismissStatus()
            try await waitUntil("Acknowledging an interruption did not hide the overlay") {
                overlay.displayedState == .hidden && !overlay.isVisible
            }
            interrupted.model.copyLastTranscript()
            try expect(overlay.displayedDetail == PasteOutcome.copied(.automaticPasteOff).message
                       && interrupted.model.captureStopReason == nil,
                       "Copying the transcript revived an acknowledged interruption")
            passed.append("interruption_survives_transcription_and_does_not_leak_to_copy")

            let fixture = Fixture(root: root.appendingPathComponent("discard"))
            defer { fixture.cleanup() }
            let discardStatus = StatusMenuController(model: fixture.model, windows: WindowCoordinator(model: fixture.model))
            defer { discardStatus.shutdown() }
            let oldAudio = try fixture.archive.createRecording()
            try syntheticWAV().write(to: oldAudio)
            try fixture.archive.saveTranscript("以前已保存的文字", for: oldAudio)
            let oldID = fixture.archive.recordID(for: oldAudio)!
            await fixture.model.history.append(HistoryEntry(id: oldID, text: "以前已保存的文字",
                                                           createdAt: Date(), delivery: .copied))
            let oldBytes = try Data(contentsOf: oldAudio)
            fixture.clipboard.clearContents()
            fixture.clipboard.setString("保留当前剪贴板", forType: .string)
            let clipboardVersion = fixture.clipboard.changeCount

            fixture.model.startDictation()
            try await waitUntil { fixture.model.phase == .recording }
            let discardedURL = fixture.capture.recordingURL!
            let discardedID = fixture.archive.recordID(for: discardedURL)!
            fixture.model.discardCurrentRecording()
            try expect(discardStatus.displayedState == .result("已丢弃本次录音"),
                       "The panel did not acknowledge the discard")
            try expect(fixture.model.phase == .idle && fixture.model.captureStopReason == .discarded,
                       "Discard did not finish with its distinct successful reason")
            try expect(!fixture.capture.isRecording && fixture.capture.cancelCount == 1,
                       "Discard did not stop the open capture immediately")
            try expect(!manager.fileExists(atPath: discardedURL.deletingLastPathComponent().path)
                       && !fixture.archive.records.contains { $0.id == discardedID },
                       "Discard left the audio, manifest, or in-memory record behind")
            let reopened = RecordingArchive(rootURL: fixture.archive.rootURL)
            try expect(!reopened.records.contains { $0.id == discardedID }, "Discarded record reappeared after reload")
            try expect(await fixture.transcriber.callCount() == 0, "Discard initiated a transcription")
            try expect(fixture.clipboard.changeCount == clipboardVersion
                       && fixture.clipboard.string(forType: .string) == "保留当前剪贴板",
                       "Discard changed the private clipboard")
            passed.append("discard_stops_capture_deletes_only_current_folder_without_transcription_or_clipboard_write")
            discardStatus.shutdown()

            try expect(try Data(contentsOf: oldAudio) == oldBytes
                       && reopened.records.first(where: { $0.id == oldID })?.text == "以前已保存的文字",
                       "Discard changed an older recording or transcript")
            try expect(fixture.model.history.entries.contains { $0.id == oldID && $0.text == "以前已保存的文字" },
                       "Discard removed unrelated history")
            passed.append("older_audio_transcript_and_secondary_history_remain_unchanged")

            fixture.model.discardCurrentRecording()
            fixture.model.stopDictation()
            try expect(fixture.archive.records.map(\.id) == [oldID] && fixture.capture.cancelCount == 1,
                       "A repeated discard or stop deleted another recording")
            try expect(await fixture.transcriber.callCount() == 0, "Stop after discard sent a stale file")
            passed.append("repeated_discard_and_stop_after_discard_are_noops")

            let blocked = Fixture(root: root.appendingPathComponent("delete-failure"))
            defer { blocked.cleanup() }
            blocked.model.startDictation()
            try await waitUntil { blocked.model.phase == .recording }
            let blockedURL = blocked.capture.recordingURL!
            let blockedFolder = blockedURL.deletingLastPathComponent()
            // Deny unlinking the audio/manifest inside this record, rather than
            // denying only the final directory unlink after its files are removed.
            try manager.setAttributes([.posixPermissions: 0o500], ofItemAtPath: blockedFolder.path)
            defer { try? manager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: blockedFolder.path) }
            blocked.model.discardCurrentRecording()
            try expect(!blocked.capture.isRecording, "Deletion failure left the microphone capture active")
            guard case .failed(let failure) = blocked.model.phase else {
                throw CheckError("Deletion failure falsely reported a successful discard")
            }
            try expect(failure.overlayMessage.contains("未能删除")
                       && manager.fileExists(atPath: blockedURL.path),
                       "Deletion failure did not honestly retain and explain the remaining file")
            try expect(await blocked.transcriber.callCount() == 0, "Deletion failure started transcription")
            try manager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: blockedFolder.path)
            passed.append("deletion_failure_stops_capture_without_claiming_success_or_transcribing")

            let imported = Fixture(root: root.appendingPathComponent("import"), delayedTranscription: true)
            defer { imported.cleanup() }
            let source = root.appendingPathComponent("external-source.wav")
            try syntheticWAV().write(to: source)
            imported.model.transcribeFile(source)
            try await waitUntil { imported.model.phase == .transcribing }
            imported.model.discardCurrentRecording()
            try expect(imported.model.phase == .transcribing && imported.archive.records.count == 1,
                       "Recording-only discard deleted a transcribing import")
            imported.model.cancel()
            try await Task.sleep(nanoseconds: 80_000_000)
            try expect(imported.archive.records.count == 1 && imported.archive.audioExists(for: imported.archive.records[0].id)
                       && manager.fileExists(atPath: source.path),
                       "Original cancellation stopped preserving imported audio")
            passed.append("discard_ignores_imported_transcription_and_existing_cancel_keeps_audio")

            let stopping = Fixture(root: root.appendingPathComponent("normal-stop"), delayedTranscription: true)
            defer { stopping.cleanup() }
            let stopStatus = StatusMenuController(model: stopping.model, windows: WindowCoordinator(model: stopping.model))
            defer { stopStatus.shutdown() }
            stopping.model.startDictation()
            try await waitUntil { stopping.model.phase == .recording }
            guard let recordingPanel = stopStatus.visiblePanel, stopStatus.displayedState == .recording else {
                throw CheckError("Recording did not display the anchored timer")
            }
            let panelTop = recordingPanel.frame.maxY
            stopping.model.stopDictation()
            try expect(stopStatus.displayedState == .working("正在转录…", cancellable: true)
                       && stopStatus.visiblePanel === recordingPanel && recordingPanel.frame.maxY == panelTop,
                       "Stopping moved or hid the active panel instead of showing transcription")
            try await waitUntil { !stopping.model.phase.isBusy }
            try expect(await stopping.transcriber.callCount() == 1 && stopping.capture.stopCount == 1,
                       "Stop no longer transcribes exactly once")
            guard let saved = stopping.archive.records.first else { throw CheckError("Normal stop lost the record") }
            try expect(saved.state == .ready && saved.text == "Synthetic transcript"
                       && stopping.archive.audioExists(for: saved.id)
                       && stopping.clipboard.string(forType: .string) == "Synthetic transcript",
                       "Normal stop failed to save and deliver its transcript")
            passed.append("normal_stop_still_transcribes_saves_and_copies")
            try expect(stopStatus.displayedState == .result("转录成功，按 ⌘V 粘贴")
                       && stopStatus.visiblePanel === recordingPanel && recordingPanel.frame.maxY == panelTop,
                       "A copied transcript did not show its result in the recording panel")
            try await waitUntil("The success message did not dismiss itself", timeout: 4) { stopStatus.visiblePanel == nil }
            passed.append("real_model_phases_keep_the_status_panel_anchored_and_auto_dismiss_the_result")

            let shutdown = Fixture(root: root.appendingPathComponent("shutdown"))
            defer { shutdown.cleanup() }
            shutdown.model.startDictation()
            try await waitUntil { shutdown.model.phase == .recording }
            shutdown.model.beginShutdown()
            let retained = RecordingArchive(rootURL: shutdown.archive.rootURL)
            try expect(retained.records.count == 1 && retained.records[0].state == .interrupted
                       && retained.audioExists(for: retained.records[0].id),
                       "Shutdown unexpectedly adopted the destructive X behavior")
            try expect(await shutdown.transcriber.callCount() == 0, "Shutdown started a transcription")
            passed.append("shutdown_retains_recoverable_audio_instead_of_discarding")

            report(["ok": true, "count": passed.count, "passed": passed,
                    "microphoneCapture": false, "networkRequests": false, "privateClipboard": true])
            return 0
        } catch {
            report(["ok": false, "passed": passed, "error": error.localizedDescription,
                    "microphoneCapture": false, "networkRequests": false, "privateClipboard": true])
            return 1
        }
    }

    private struct CheckError: LocalizedError {
        let errorDescription: String?
        init(_ message: String) { errorDescription = message }
    }

    private static func expect(_ condition: Bool, _ message: String) throws {
        if !condition { throw CheckError(message) }
    }

    @MainActor private static func waitUntil(_ message: String = "Synthetic operation did not reach the expected phase", timeout: TimeInterval = 3,
                                             _ condition: () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() && Date() < deadline { try await Task.sleep(nanoseconds: 10_000_000) }
        try expect(condition(), message)
    }

    private static func syntheticWAV() -> Data {
        var bytes = Data("RIFF".utf8)
        func word(_ value: UInt32) {
            var little = value.littleEndian
            withUnsafeBytes(of: &little) { bytes.append(contentsOf: $0) }
        }
        func short(_ value: UInt16) {
            var little = value.littleEndian
            withUnsafeBytes(of: &little) { bytes.append(contentsOf: $0) }
        }
        word(356); bytes.append(Data("WAVEfmt ".utf8)); word(16)
        short(1); short(1); word(16_000); word(32_000); short(2); short(16)
        bytes.append(Data("data".utf8)); word(320); bytes.append(Data(count: 320))
        return bytes
    }

    private static func report(_ value: [String: Any]) {
        if let data = try? JSONSerialization.data(withJSONObject: value, options: [.prettyPrinted, .sortedKeys]) {
            FileHandle.standardOutput.write(data + Data("\n".utf8))
        }
    }

    private actor SyntheticTranscriber {
        private var calls = 0
        let delayed: Bool
        init(delayed: Bool) { self.delayed = delayed }
        func transcribe(_ url: URL) async -> String {
            calls += 1
            if delayed { try? await Task.sleep(nanoseconds: 50_000_000) }
            return "Synthetic transcript"
        }
        func callCount() -> Int { calls }
    }

    @MainActor private final class SyntheticCapture: AudioCapturing {
        var onMaximumDuration: ((URL) -> Void)?
        var onAudioInterruption: ((URL) -> Void)?
        var onFailure: ((AudioCaptureError, URL?) -> Void)?
        private(set) var lastCreatedURL: URL?
        var lastStopReason: CaptureStopReason?
        private(set) var recordingURL: URL?
        var isRecording: Bool { recordingURL != nil }
        var elapsed: TimeInterval { isRecording ? 0.01 : 0 }
        private(set) var cancelCount = 0
        private(set) var stopCount = 0
        let archive: RecordingArchive
        init(archive: RecordingArchive) { self.archive = archive }
        func currentLevel() -> Float { 0 }
        func start() async throws {
            let url = try archive.createRecording()
            try DiscardRecordingSelfTest.syntheticWAV().write(to: url)
            lastCreatedURL = url
            recordingURL = url
            lastStopReason = nil
        }
        func stop() throws -> URL {
            guard let url = recordingURL else { throw AudioCaptureError.notRecording }
            stopCount += 1
            recordingURL = nil
            return url
        }
        func interrupt(_ reason: CaptureStopReason) throws {
            let url = try stop()
            lastStopReason = reason
            onAudioInterruption?(url)
        }
        func cancel() { cancelCount += 1; recordingURL = nil }
        func remove(_ url: URL) {}
        func cleanup() { recordingURL = nil }
    }

    @MainActor private final class Fixture {
        let suite = "recho.discard-check.\(UUID().uuidString)"
        let defaults: UserDefaults
        let clipboard: NSPasteboard
        let archive: RecordingArchive
        let capture: SyntheticCapture
        let transcriber: SyntheticTranscriber
        let model: AppModel

        init(root: URL, delayedTranscription: Bool = false) {
            defaults = UserDefaults(suiteName: suite)!
            clipboard = NSPasteboard.withUniqueName()
            let preferences = AppPreferences(defaults: defaults)
            preferences.automaticPaste = false
            preferences.soundCues = false
            archive = RecordingArchive(rootURL: root.appendingPathComponent("Recordings"))
            capture = SyntheticCapture(archive: archive)
            let transcriber = SyntheticTranscriber(delayed: delayedTranscription)
            self.transcriber = transcriber
            model = AppModel(preferences: preferences, pasteboard: clipboard,
                             history: TranscriptionHistory(fileURL: root.appendingPathComponent("history.json")),
                             archive: archive, audioCapture: capture, transcribeAudio: { url in
                await transcriber.transcribe(url)
            })
        }

        func cleanup() {
            model.cleanup()
            clipboard.releaseGlobally()
            defaults.removePersistentDomain(forName: suite)
        }
    }
}
