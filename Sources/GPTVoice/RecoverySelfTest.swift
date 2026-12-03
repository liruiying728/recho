import AppKit
import Combine
import DictationCore

/// Focused recovery checks that also run with Command Line Tools, without XCTest or a microphone.
enum RecoverySelfTest {
    @MainActor
    static func run(root: URL) async -> Int32 {
        _ = NSApplication.shared
        var passed: [String] = []
        func expect(_ condition: @autoclosure () throws -> Bool, _ message: String) throws {
            if !(try condition()) { throw NSError(domain: "EchoSelfTest", code: 1,
                                            userInfo: [NSLocalizedDescriptionKey: message]) }
        }
        do {
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            let source = root.appendingPathComponent("fixture.wav")
            try writeWAV(source)

            let recorderURL = root.appendingPathComponent("prepared-without-capture.wav")
            let prepared = try AudioCapture.prepareRecorder(at: recorderURL)
            prepared.stop() // No record(): verifies file creation order without microphone samples.
            try expect(FileManager.default.fileExists(atPath: recorderURL.path), "recorder preparation did not create WAV")
            let audioPermissions = try FileManager.default.attributesOfItem(atPath: recorderURL.path)
            try expect((audioPermissions[.posixPermissions] as? NSNumber)?.intValue == 0o600,
                       "recording file permissions were not applied safely")
            passed.append("recorder_preparation_creates_private_file_before_chmod")
            try expect(CodexAuthentication.executablePath?.hasSuffix("/codex") == true,
                       "CLI discovery chose a Node wrapper instead of an available native binary")
            passed.append("native_cli_resolution_without_node_wrapper")

            let interrupted = RecordingArchive(rootURL: root.appendingPathComponent("interrupted"))
            let owned = try interrupted.prepare(source)
            try interrupted.mark(owned, state: .transcribing)
            let recovered = RecordingArchive(rootURL: interrupted.rootURL)
            try expect(recovered.records.first?.state == .interrupted, "interrupted upload did not recover")
            try expect(recovered.records.first.map { recovered.audioExists(for: $0.id) } == true, "audio missing after reload")
            passed.append("interrupted_upload_recovery")

            let exact = "中文 English 123，保留原话。\n第二行。"
            try recovered.saveTranscript(exact, for: owned)
            let saved = RecordingArchive(rootURL: recovered.rootURL)
            try expect(saved.records.first?.text == exact, "exact text was not preserved")
            let originalData = try Data(contentsOf: source)
            try expect(try Data(contentsOf: owned) == originalData, "import changed audio")
            passed.append("exact_text_and_audio_persistence")

            let manifest = owned.deletingLastPathComponent().appendingPathComponent("record.json")
            let permissions = try FileManager.default.attributesOfItem(atPath: manifest.path)
            try expect((permissions[.posixPermissions] as? NSNumber)?.intValue == 0o600, "manifest permissions are not private")
            passed.append("private_file_permissions")

            let corruptArchive = RecordingArchive(rootURL: root.appendingPathComponent("corrupt"))
            let badURL = try corruptArchive.prepare(source)
            let badManifest = badURL.deletingLastPathComponent().appendingPathComponent("record.json")
            let corrupt = Data("keep this unreadable document".utf8)
            try corrupt.write(to: badManifest)
            let goodURL = try corruptArchive.createRecording()
            try corruptArchive.saveTranscript(exact, for: goodURL)
            let partiallyRecovered = RecordingArchive(rootURL: corruptArchive.rootURL)
            try expect(partiallyRecovered.errorMessage != nil && partiallyRecovered.records.count == 1, "bad record blocked good records")
            try expect(try Data(contentsOf: badManifest) == corrupt, "corrupt source was overwritten")
            passed.append("corrupt_manifest_isolation")

            let wav = root.appendingPathComponent("broken.wav")
            try writeWAV(wav)
            var bytes = try Data(contentsOf: wav)
            let payload = Data(bytes[44...])
            bytes.replaceSubrange(4..<8, with: Data(repeating: 0, count: 4))
            bytes.replaceSubrange(40..<44, with: Data(repeating: 0, count: 4))
            try bytes.write(to: wav)
            RecordingArchive.repairWAVIfNeeded(wav)
            let repaired = try Data(contentsOf: wav)
            try expect(Data(repaired[44...]) == payload && Array(repaired[40..<44]) == [64, 1, 0, 0], "WAV recovery changed payload")
            passed.append("interrupted_wav_header_repair")

            let flowRoot = root.appendingPathComponent("save-before-copy")
            let archive = RecordingArchive(rootURL: flowRoot.appendingPathComponent("Recordings"))
            let history = TranscriptionHistory(fileURL: flowRoot.appendingPathComponent("history.json"))
            let defaults = UserDefaults(suiteName: "local.echo-dictation.self-test")!
            defer { defaults.removePersistentDomain(forName: "local.echo-dictation.self-test") }
            let preferences = AppPreferences(defaults: defaults)
            preferences.automaticPaste = false
            let clipboard = NSPasteboard.withUniqueName()
            defer { clipboard.releaseGlobally() }
            clipboard.setString("old clipboard", forType: .string)
            let model = AppModel(preferences: preferences, pasteboard: clipboard, history: history, archive: archive) { _ in exact }
            var diskWasReadyBeforeCopy = false
            let observer = model.$phase.sink { phase in
                if phase == .pasting {
                    diskWasReadyBeforeCopy = RecordingArchive(rootURL: archive.rootURL).records.first?.text == exact
                        && clipboard.string(forType: .string) == "old clipboard"
                }
            }
            model.transcribeFile(source)
            await waitUntilFinished(model)
            try expect(diskWasReadyBeforeCopy, "clipboard delivery preceded durable save")
            try expect(clipboard.string(forType: .string) == exact, "test clipboard did not receive text")
            observer.cancel()
            model.cleanup()
            let afterCleanup = RecordingArchive(rootURL: archive.rootURL)
            try expect(afterCleanup.records.first?.state == .ready, "cleanup overwrote a completed result")
            try expect(afterCleanup.records.first.map { afterCleanup.audioExists(for: $0.id) } == true, "quit deleted original audio")
            passed.append("save_before_copy_and_quit_retention")

            let failRoot = root.appendingPathComponent("network-failure")
            let failingArchive = RecordingArchive(rootURL: failRoot.appendingPathComponent("Recordings"))
            let failHistory = TranscriptionHistory(fileURL: failRoot.appendingPathComponent("history.json"))
            let failingModel = AppModel(preferences: preferences, pasteboard: clipboard, history: failHistory, archive: failingArchive) { _ in
                throw URLError(.timedOut)
            }
            failingModel.transcribeFile(source)
            await waitUntilFinished(failingModel)
            failingModel.cleanup()
            let restoredArchive = RecordingArchive(rootURL: failingArchive.rootURL)
            try expect(restoredArchive.records.count == 1 && restoredArchive.audioExists(for: restoredArchive.records[0].id), "failed audio missing after quit")
            let retryModel = AppModel(preferences: preferences, pasteboard: clipboard, history: failHistory, archive: restoredArchive) { _ in exact }
            retryModel.retryRecording(restoredArchive.records[0])
            await waitUntilFinished(retryModel)
            try expect(restoredArchive.records.count == 1 && restoredArchive.records[0].text == exact, "retry duplicated or lost recording")
            retryModel.cleanup()
            passed.append("network_failure_restart_and_retry")

            let cancelledRoot = root.appendingPathComponent("cancelled")
            let cancelledArchive = RecordingArchive(rootURL: cancelledRoot.appendingPathComponent("Recordings"))
            let cancelledHistory = TranscriptionHistory(fileURL: cancelledRoot.appendingPathComponent("history.json"))
            clipboard.clearContents()
            clipboard.setString("keep this", forType: .string)
            let cancelledModel = AppModel(preferences: preferences, pasteboard: clipboard, history: cancelledHistory,
                                          archive: cancelledArchive) { _ in
                try? await Task.sleep(nanoseconds: 300_000_000)
                return "stale result must not be delivered"
            }
            cancelledModel.transcribeFile(source)
            try await Task.sleep(nanoseconds: 30_000_000)
            cancelledModel.cancel()
            try await Task.sleep(nanoseconds: 350_000_000)
            let afterCancel = RecordingArchive(rootURL: cancelledArchive.rootURL)
            try expect(clipboard.string(forType: .string) == "keep this", "late cancelled result changed clipboard")
            try expect(afterCancel.records.first?.text == nil && afterCancel.records.first?.state == .interrupted,
                       "cancelled result was saved as a success")
            try expect(afterCancel.records.first.map { afterCancel.audioExists(for: $0.id) } == true, "cancel deleted audio")
            cancelledModel.cleanup()
            passed.append("cancel_rejects_late_results_and_retains_audio")

            let blockedRoot = root.appendingPathComponent("blocked-save")
            let blockedArchive = RecordingArchive(rootURL: blockedRoot.appendingPathComponent("Recordings"))
            let blockedHistory = TranscriptionHistory(fileURL: blockedRoot.appendingPathComponent("history.json"))
            let blockedModel = AppModel(preferences: preferences, pasteboard: clipboard, history: blockedHistory,
                                        archive: blockedArchive) { url in
                let manifest = url.deletingLastPathComponent().appendingPathComponent("record.json")
                try FileManager.default.moveItem(at: manifest, to: manifest.appendingPathExtension("original"))
                try FileManager.default.createDirectory(at: manifest, withIntermediateDirectories: false)
                return exact
            }
            blockedModel.transcribeFile(source)
            await waitUntilFinished(blockedModel)
            try expect(blockedArchive.errorMessage != nil, "disk save failure was hidden")
            try expect(clipboard.string(forType: .string) == "keep this", "unsaved result was auto-copied")
            try expect(blockedModel.lastTranscript == exact, "returned text was lost on disk failure")
            try expect(blockedArchive.records.first.map { blockedArchive.audioExists(for: $0.id) } == true,
                       "save failure deleted audio")
            if let record = blockedArchive.records.first {
                try FileManager.default.removeItem(at: blockedArchive.audioURL(for: record.id)
                    .deletingLastPathComponent().appendingPathComponent("record.json"))
            }
            blockedArchive.retrySave()
            try expect(RecordingArchive(rootURL: blockedArchive.rootURL).records.first?.text == exact,
                       "returned text could not be saved after disk recovery")
            blockedModel.cleanup()
            passed.append("disk_write_failure_keeps_audio_and_blocks_auto_delivery")

            try saved.remove(saved.records[0].id)
            try expect(!FileManager.default.fileExists(atPath: owned.path), "explicit delete kept owned audio")
            try expect(FileManager.default.fileExists(atPath: source.path), "delete touched imported source")
            passed.append("explicit_delete_preserves_import_source")

            printResult(["ok": true, "passed": passed, "count": passed.count])
            return 0
        } catch {
            printResult(["ok": false, "passed": passed, "error": error.localizedDescription])
            return 1
        }
    }

    @MainActor
    private static func waitUntilFinished(_ model: AppModel) async {
        let deadline = Date().addingTimeInterval(6)
        while model.phase.isBusy && Date() < deadline { try? await Task.sleep(nanoseconds: 10_000_000) }
    }

    private static func writeWAV(_ url: URL) throws {
        var bytes = Data("RIFF".utf8)
        func word(_ value: UInt32) { var v = value.littleEndian; withUnsafeBytes(of: &v) { bytes.append(contentsOf: $0) } }
        func short(_ value: UInt16) { var v = value.littleEndian; withUnsafeBytes(of: &v) { bytes.append(contentsOf: $0) } }
        word(356); bytes.append(Data("WAVEfmt ".utf8)); word(16); short(1); short(1)
        word(16_000); word(32_000); short(2); short(16)
        bytes.append(Data("data".utf8)); word(320); bytes.append(Data(repeating: 0, count: 320))
        try bytes.write(to: url)
    }

    private static func printResult(_ result: [String: Any]) {
        let data = try! JSONSerialization.data(withJSONObject: result, options: [.prettyPrinted, .sortedKeys])
        FileHandle.standardOutput.write(data + Data("\n".utf8))
    }
}
