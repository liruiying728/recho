import AppKit

/// Fault injection on private test stores and clipboards. No user audio, credentials or network.
enum LifecycleSafetySelfTest {
    @MainActor
    static func run(root: URL) async -> Int32 {
        _ = NSApplication.shared
        let manager = FileManager.default
        let suite = "local.echo-dictation.lifecycle-test.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let preferences = AppPreferences(defaults: defaults)
        preferences.automaticPaste = false
        let clipboard = NSPasteboard.withUniqueName()
        defer { clipboard.releaseGlobally() }
        var passed: [String] = []
        func expect(_ condition: @autoclosure () throws -> Bool, _ message: String) throws {
            if try !condition() { throw NSError(domain: "LifecycleSafetyCheck", code: 1,
                                                userInfo: [NSLocalizedDescriptionKey: message]) }
        }
        func wait(_ model: AppModel) async throws {
            let deadline = Date().addingTimeInterval(5)
            while (model.phase.isBusy || model.isDeletingRecording) && Date() < deadline {
                try await Task.sleep(nanoseconds: 10_000_000)
            }
            try expect(!model.phase.isBusy && !model.isDeletingRecording, "model failed to settle")
        }
        func makeModel(_ name: String, transcribe: @escaping @Sendable (URL) async throws -> String) -> AppModel {
            let directory = root.appendingPathComponent(name)
            return AppModel(preferences: preferences, pasteboard: clipboard,
                            history: TranscriptionHistory(fileURL: directory.appendingPathComponent("history.json")),
                            archive: RecordingArchive(rootURL: directory.appendingPathComponent("Recordings")),
                            transcribeAudio: transcribe)
        }
        do {
            try manager.createDirectory(at: root, withIntermediateDirectories: true)
            let source = root.appendingPathComponent("fixture.wav")
            // Valid 10ms 16kHz mono PCM WAV.
            var bytes = Data("RIFF".utf8)
            func word(_ v: UInt32) { var n = v.littleEndian; withUnsafeBytes(of: &n) { bytes.append(contentsOf: $0) } }
            func short(_ v: UInt16) { var n = v.littleEndian; withUnsafeBytes(of: &n) { bytes.append(contentsOf: $0) } }
            word(356); bytes.append(Data("WAVEfmt ".utf8)); word(16); short(1); short(1)
            word(16_000); word(32_000); short(2); short(16)
            bytes.append(Data("data".utf8)); word(320); bytes.append(Data(count: 320))
            try bytes.write(to: source)

            let deleting = makeModel("delete") { _ in "retained until explicitly deleted" }
            deleting.transcribeFile(source)
            try await wait(deleting)
            try expect(deleting.lastTranscript != nil, "fixture transcript not saved")
            deleting.deleteRecording(deleting.archive.records[0])
            try expect(!deleting.canStart, "new work allowed during deletion")
            await deleting.waitForDeliveryAndHistory()
            try expect(deleting.archive.records.isEmpty && deleting.lastTranscript == nil,
                       "deleted text remained available through Copy Last")
            let history = await HistoryRepository(fileURL: deleting.history.storageURL).perform(.load)
            try expect(history.entries.isEmpty && history.errorMessage == nil, "secondary history survived deletion")
            deleting.cleanup()
            passed.append("deletion_waits_for_history_and_clears_last_transcript")

            let blocked = makeModel("blocked-delete") { _ in "keep original when secondary deletion fails" }
            blocked.transcribeFile(source)
            try await wait(blocked)
            let saved = blocked.archive.records[0]
            let historyFile = blocked.history.storageURL
            let historyDirectory = historyFile.deletingLastPathComponent()
            try manager.setAttributes([.posixPermissions: 0o500], ofItemAtPath: historyDirectory.path)
            defer { try? manager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: historyDirectory.path) }
            blocked.deleteRecording(saved)
            try await wait(blocked)
            try expect(blocked.archive.records.first?.text == saved.text && blocked.archive.audioExists(for: saved.id),
                       "failed secondary deletion removed the only durable original")
            try manager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: historyDirectory.path)
            blocked.deleteRecording(saved)
            try await wait(blocked)
            try expect(blocked.archive.records.isEmpty && blocked.lastTranscript == nil, "deletion retry failed")
            blocked.cleanup()
            passed.append("history_write_failure_blocks_archive_deletion_and_allows_retry")

            let clearing = makeModel("clear-all") { _ in "one of two recordings" }
            let lock = try ArchiveProcessLock(root: clearing.archive.rootURL)
            defer { withExtendedLifetime(lock) {} }
            let ready = try clearing.archive.createRecording()
            try bytes.write(to: ready)
            try clearing.archive.saveTranscript("ready to copy", for: ready)
            let failed = try clearing.archive.createRecording()
            try bytes.write(to: failed)
            try clearing.archive.mark(failed, state: .failed)
            let corrupt = clearing.archive.rootURL.appendingPathComponent("2026-12-02_19-40-00")
            try manager.createDirectory(at: corrupt, withIntermediateDirectories: false)
            try bytes.write(to: corrupt.appendingPathComponent("audio.wav"))
            let unrelated = clearing.archive.rootURL.appendingPathComponent("keep.txt")
            try Data("keep".utf8).write(to: unrelated)
            await clearing.history.waitForPendingChanges()
            try Data("corrupt history".utf8).write(to: clearing.history.storageURL)
            clearing.clearAllRecordings()
            try expect(!clearing.canStart, "recording was allowed during clear all")
            await clearing.waitForDeliveryAndHistory()
            try expect(clearing.archive.records.isEmpty && clearing.lastTranscript == nil,
                       "cleared transcripts are still visible")
            try expect([ready, failed, corrupt].allSatisfy { !manager.fileExists(atPath: $0.path) },
                       "clearing left a local recording on disk")
            let clearedHistory = await HistoryRepository(fileURL: clearing.history.storageURL).perform(.load)
            try expect(clearedHistory.entries.isEmpty && clearedHistory.errorMessage == nil, "cleared history could not be reopened")
            try expect(manager.fileExists(atPath: unrelated.path) && (try? ArchiveProcessLock(root: clearing.archive.rootURL)) == nil,
                       "clearing removed an unrelated file or the existing writer lock")
            clearing.cleanup()
            passed.append("clear_all_deletes_audio_and_history_without_removing_the_writer_lock")

            let cancelled = makeModel("shutdown") { _ in
                try? await Task.sleep(nanoseconds: 100_000_000)
                return "late result must not overwrite clipboard"
            }
            clipboard.clearContents(); clipboard.setString("keep this", forType: .string)
            cancelled.transcribeFile(source)
            let deadline = Date().addingTimeInterval(3)
            while cancelled.phase != .transcribing && Date() < deadline { await Task.yield() }
            try expect(cancelled.phase == .transcribing, "test did not reach active request")
            cancelled.beginShutdown()
            cancelled.transcribeFile(source)
            try await Task.sleep(nanoseconds: 150_000_000)
            try expect(!cancelled.canStart && cancelled.archive.records.count == 1,
                       "shutdown accepted new work")
            let reopened = RecordingArchive(rootURL: cancelled.archive.rootURL)
            try expect(reopened.records[0].state == .interrupted && reopened.audioExists(for: reopened.records[0].id),
                       "shutdown failed to preserve pending audio")
            try expect(clipboard.string(forType: .string) == "keep this", "late shutdown result changed clipboard")
            cancelled.cleanup()
            passed.append("shutdown_blocks_new_work_and_retains_interrupted_audio")

            let missing = makeModel("missing-import") { _ in "should never be called" }
            missing.transcribeFile(root.appendingPathComponent("does-not-exist.wav"))
            try await wait(missing)
            try expect(missing.archive.records.isEmpty && missing.lastTranscript == nil,
                       "missing input produced a phantom success")
            missing.cleanup()
            passed.append("missing_import_cannot_report_saved_transcript")

            let lockRoot = root.appendingPathComponent("exclusive-writer")
            var lease: ArchiveProcessLock? = try ArchiveProcessLock(root: lockRoot)
            try expect(lease != nil, "writer lock not acquired")
            var rejected = false
            do { _ = try ArchiveProcessLock(root: lockRoot) } catch { rejected = true }
            try expect(rejected, "two writers acquired the same archive")
            // A separate process must also be rejected before it can load/modify manifests.
            let child = Process()
            child.executableURL = Bundle.main.executableURL
            child.arguments = ["--writer-lease-self-test", lockRoot.path]
            child.standardOutput = FileHandle.nullDevice
            child.standardError = FileHandle.nullDevice
            try child.run(); child.waitUntilExit()
            try expect(child.terminationStatus == 1, "second process bypassed the writer lock")
            lease = nil
            let replacement = try ArchiveProcessLock(root: lockRoot)
            withExtendedLifetime(replacement) {}
            passed.append("writer_lease_rejects_second_process_and_can_be_reacquired")

            report(["ok": true, "count": passed.count, "passed": passed])
            return 0
        } catch {
            report(["ok": false, "passed": passed, "error": error.localizedDescription])
            return 1
        }
    }

    private static func report(_ result: [String: Any]) {
        if let data = try? JSONSerialization.data(withJSONObject: result, options: [.prettyPrinted, .sortedKeys]) {
            FileHandle.standardOutput.write(data + Data("\n".utf8))
        }
    }
}
