import AppKit

/// Private fixtures and a private clipboard. No microphone or real uploads.
enum RecentTranscriptionChecks {
    @MainActor static func run(root: URL) async -> Int32 {
        _ = NSApplication.shared
        var passed: [String] = []
        func expect(_ value: @autoclosure () -> Bool, _ message: String) throws {
            if !value() { throw NSError(domain: "RecentTranscriptionCheck", code: 1, userInfo: [NSLocalizedDescriptionKey: message]) }
        }
        do {
            let manager = FileManager.default
            try manager.createDirectory(at: root, withIntermediateDirectories: true)
            let source = try SyntheticPCM.make(root: root)
            let board = NSPasteboard.withUniqueName(); defer { board.releaseGlobally() }
            let suite = "echo.recent-transcription-check.\(UUID().uuidString)"
            let defaults = UserDefaults(suiteName: suite)!; defer { defaults.removePersistentDomain(forName: suite) }
            let prefs = AppPreferences(defaults: defaults); prefs.automaticPaste = true
            let archive = RecordingArchive(rootURL: root.appendingPathComponent("Recordings"))
            let history = TranscriptionHistory(fileURL: root.appendingPathComponent("history.json"))
            let exact = "中断前的完整原文\nEnglish 123。"
            let model = AppModel(preferences: prefs, pasteboard: board, history: history, archive: archive) { _ in
                try await Task.sleep(nanoseconds: 30_000_000); return exact
            }
            model.transcribeFile(source, copyOnly: true)
            board.clearContents(); board.setString("newer clipboard", forType: .string)
            let deadline = Date().addingTimeInterval(5)
            while model.phase.isBusy && Date() < deadline { try await Task.sleep(nanoseconds: 10_000_000) }
            try expect(board.string(forType: .string) == exact, "auto finish failed to retain original transcript on clipboard")
            try expect(model.phase == .finished(.copied(.automaticPasteOff)), "auto finish pasted instead of retaining text")
            try expect(model.captureStopReason == nil, "supplied audio fabricated an automatic stop reason")
            let reload = RecordingArchive(rootURL: archive.rootURL)
            try expect(reload.records.first?.text == exact && reload.audioExists(for: reload.records[0].id), "auto finish lost durable audio or text")
            passed.append("auto_finish_saves_audio_and_text_and_overrides_clipboard_without_paste")
            board.clearContents()
            try expect(model.copyTranscript(exact), "explicit copy did not report clipboard success")
            try expect(board.string(forType: .string) == exact, "explicit copy truncated or modified the transcript")
            passed.append("explicit_copy_reports_success_and_preserves_full_text")
            model.transcribeFile(source)
            model.cancel()
            try expect(model.captureStopReason == .cancelled && model.phase == .idle,
                       "cancelled task lost its visible reason or stayed busy")
            model.transcribeFile(source)
            try expect(model.captureStopReason == nil, "a new file task retained the previous cancellation reason")
            model.cancel()
            passed.append("cancel_reason_survives_idle_and_resets_for_new_task")
            model.cleanup()
            let data = try JSONSerialization.data(withJSONObject: ["ok": true, "count": passed.count, "passed": passed], options: [.prettyPrinted, .sortedKeys])
            FileHandle.standardOutput.write(data); return 0
        } catch {
            print("Recent transcription checks failed: \(error.localizedDescription); passed: \(passed)"); return 1
        }
    }
}
enum SyntheticPCM {
    static func make(root: URL) throws -> URL {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let file = root.appendingPathComponent("fixture.wav")
        var data = Data("RIFF".utf8)
        func word(_ v: UInt32) { var x = v.littleEndian; withUnsafeBytes(of: &x) { data.append(contentsOf: $0) } }
        func short(_ v: UInt16) { var x = v.littleEndian; withUnsafeBytes(of: &x) { data.append(contentsOf: $0) } }
        word(356); data.append(Data("WAVEfmt ".utf8)); word(16); short(1); short(1); word(16000); word(32000); short(2); short(16)
        data.append(Data("data".utf8)); word(320); data.append(Data(count: 320)); try data.write(to: file); return file
    }
}
