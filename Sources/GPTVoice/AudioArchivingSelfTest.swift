import AppKit
import AVFoundation

/// Real codec and crash-boundary checks using a supplied synthetic fixture. No uploads or microphone capture.
enum AudioArchivingSelfTest {
    @MainActor
    static func run(source: URL, root: URL) async -> Int32 {
        _ = NSApplication.shared
        var passed: [String] = []
        let exact = "测试原文：中文 English 123。\n保存换行，不自动润色。"
        func expect(_ condition: @autoclosure () throws -> Bool, _ message: String) throws {
            guard try condition() else {
                throw NSError(domain: "AudioArchiveTest", code: 1, userInfo: [NSLocalizedDescriptionKey: message])
            }
        }
        do {
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            let sourceData = try Data(contentsOf: source)
            let roundtrip = RecordingArchive(rootURL: root.appendingPathComponent("roundtrip"))
            let wav = try roundtrip.prepare(source)
            try roundtrip.saveTranscript(exact, for: wav)
            let converted = await roundtrip.archiveCompletedRecordings()
            try expect(converted.converted == 1 && converted.failed == 0 && converted.bytesSaved > 0,
                       "real AAC conversion failed or did not save space")
            let reopened = RecordingArchive(rootURL: roundtrip.rootURL)
            let id = reopened.records[0].id
            let m4a = reopened.audioURL(for: id)
            try expect(m4a.pathExtension == "m4a" && !FileManager.default.fileExists(atPath: wav.path),
                       "committed format did not replace WAV")
            try expect(reopened.records[0].text == exact && reopened.records[0].state == .ready,
                       "archive changed the saved transcript")
            _ = try AudioArchiveEncoder.validate(source: source, output: m4a)
            let permissions = try FileManager.default.attributesOfItem(atPath: m4a.path)
            try expect((permissions[.posixPermissions] as? NSNumber)?.intValue == 0o600, "M4A is not private")
            passed.append("real_aac_full_decode_duration_reload_and_permissions")

            let failed = RecordingArchive(rootURL: root.appendingPathComponent("encoder-failure"), encoder: { _, _ in
                throw AudioArchiveError.conversionFailed
            })
            let failedWAV = try failed.prepare(source)
            try failed.saveTranscript(exact, for: failedWAV)
            let failSummary = await failed.archiveCompletedRecordings()
            try expect(failSummary.failed == 1 && FileManager.default.fileExists(atPath: failedWAV.path),
                       "encoder failure deleted original")
            try expect(RecordingArchive(rootURL: failed.rootURL).records[0].text == exact,
                       "encoder failure damaged durable text")
            passed.append("encoder_failure_retains_wav_and_text")

            let invalid = RecordingArchive(rootURL: root.appendingPathComponent("invalid-output"), encoder: { _, output in
                try Data("not a decodable audio file".utf8).write(to: output)
            })
            let invalidWAV = try invalid.prepare(source)
            try invalid.saveTranscript(exact, for: invalidWAV)
            let invalidSummary = await invalid.archiveCompletedRecordings()
            try expect(invalidSummary.failed == 1 && invalid.audioURL(for: invalid.records[0].id) == invalidWAV,
                       "invalid audio was accepted")
            try expect(try Data(contentsOf: invalidWAV) == sourceData, "invalid output changed WAV")
            passed.append("invalid_output_never_replaces_wav")

            let short = root.appendingPathComponent("short.wav")
            try shortFixture(source: source, destination: short)
            let truncated = RecordingArchive(rootURL: root.appendingPathComponent("wrong-duration"), encoder: { _, output in
                try AudioArchiveEncoder.encode(short, output)
            })
            let truncatedWAV = try truncated.prepare(source)
            try truncated.saveTranscript(exact, for: truncatedWAV)
            let truncatedSummary = await truncated.archiveCompletedRecordings()
            try expect(truncatedSummary.failed == 1 && FileManager.default.fileExists(atPath: truncatedWAV.path),
                       "shortened audio passed validation")
            passed.append("duration_mismatch_keeps_complete_wav")

            let pending = RecordingArchive(rootURL: root.appendingPathComponent("pending"))
            let pendingWAV = try pending.prepare(source)
            try pending.mark(pendingWAV, state: .failed, message: "network unavailable")
            let pendingSummary = await pending.archiveCompletedRecordings()
            try expect(pendingSummary.converted == 0 && pending.audioURL(for: pending.records[0].id) == pendingWAV,
                       "untranscribed audio was compressed before its first request")
            passed.append("failed_first_transcription_keeps_original_quality")

            // Simulate termination after the M4A rename but before record.json commits.
            let beforeCommit = RecordingArchive(rootURL: root.appendingPathComponent("before-commit"))
            let beforeWAV = try beforeCommit.prepare(source)
            try beforeCommit.saveTranscript(exact, for: beforeWAV)
            try AudioArchiveEncoder.encode(beforeWAV, beforeWAV.deletingLastPathComponent().appendingPathComponent("audio.m4a"))
            let stale = beforeWAV.deletingLastPathComponent().appendingPathComponent(".audio-interrupted.m4a")
            try Data("partial".utf8).write(to: stale)
            let recoveredBefore = RecordingArchive(rootURL: beforeCommit.rootURL)
            let beforeSummary = await recoveredBefore.archiveCompletedRecordings()
            try expect(beforeSummary.converted == 1 && !FileManager.default.fileExists(atPath: stale.path),
                       "pre-commit recovery could not resume safely")
            try expect(recoveredBefore.records[0].text == exact && recoveredBefore.audioURL(for: recoveredBefore.records[0].id).pathExtension == "m4a",
                       "pre-commit recovery lost metadata")
            passed.append("restart_before_metadata_commit_preserves_and_resumes")

            // Simulate termination after record.json commits but before the old WAV is removed.
            let compressedBytes = try Data(contentsOf: m4a)
            try sourceData.write(to: wav)
            let recoveredAfter = RecordingArchive(rootURL: roundtrip.rootURL)
            let afterSummary = await recoveredAfter.archiveCompletedRecordings()
            try expect(afterSummary.cleanedDuplicates == 1 && !FileManager.default.fileExists(atPath: wav.path),
                       "post-commit duplicate cleanup failed")
            try expect(try Data(contentsOf: m4a) == compressedBytes, "cleanup rewrote the committed M4A")
            passed.append("restart_after_commit_removes_only_validated_duplicate")

            let started = DispatchSemaphore(value: 0)
            let resume = DispatchSemaphore(value: 0)
            let racing = RecordingArchive(rootURL: root.appendingPathComponent("retry-race"), encoder: { input, output in
                started.signal()
                guard resume.wait(timeout: .now() + 10) == .success else { throw AudioArchiveError.conversionFailed }
                try AudioArchiveEncoder.encode(input, output)
            })
            let racingWAV = try racing.prepare(source)
            try racing.saveTranscript(exact, for: racingWAV)
            let racingTask = Task { await racing.archiveCompletedRecordings() }
            try await waitForSignal(started)
            try racing.mark(racingWAV, state: .transcribing)
            resume.signal()
            let racingSummary = await racingTask.value
            try expect(racingSummary.skipped == 1 && FileManager.default.fileExists(atPath: racingWAV.path),
                       "background conversion replaced an active retry")
            passed.append("foreground_retry_blocks_background_replacement")

            let deletingStarted = DispatchSemaphore(value: 0)
            let deletingResume = DispatchSemaphore(value: 0)
            let deleting = RecordingArchive(rootURL: root.appendingPathComponent("delete-race"), encoder: { input, output in
                deletingStarted.signal()
                guard deletingResume.wait(timeout: .now() + 10) == .success else { throw AudioArchiveError.conversionFailed }
                try AudioArchiveEncoder.encode(input, output)
            })
            let deletingWAV = try deleting.prepare(source)
            try deleting.saveTranscript(exact, for: deletingWAV)
            let deletingID = deleting.records[0].id
            let deletingTask = Task { await deleting.archiveCompletedRecordings() }
            try await waitForSignal(deletingStarted)
            try deleting.remove(deletingID)
            deletingResume.signal()
            _ = await deletingTask.value
            try expect(deleting.records.isEmpty && !FileManager.default.fileExists(atPath: deletingWAV.deletingLastPathComponent().path),
                       "conversion resurrected an explicitly deleted record")
            passed.append("explicit_delete_cannot_be_undone_by_conversion")

            let defaultsName = "local.echo-dictation.archive-test"
            let defaults = UserDefaults(suiteName: defaultsName)!
            defer { defaults.removePersistentDomain(forName: defaultsName) }
            let preferences = AppPreferences(defaults: defaults)
            preferences.automaticPaste = false
            let clipboard = NSPasteboard.withUniqueName()
            defer { clipboard.releaseGlobally() }
            let flowRoot = root.appendingPathComponent("original-first-request")
            let flowArchive = RecordingArchive(rootURL: flowRoot.appendingPathComponent("Recordings"))
            let history = TranscriptionHistory(fileURL: flowRoot.appendingPathComponent("history.json"))
            let model = AppModel(preferences: preferences, pasteboard: clipboard, history: history, archive: flowArchive) { input in
                guard input.pathExtension == "wav", try Data(contentsOf: input) == sourceData else {
                    throw NSError(domain: "AudioArchiveTest", code: 2, userInfo: [NSLocalizedDescriptionKey: "first request changed source audio"])
                }
                return exact
            }
            model.transcribeFile(source)
            let deadline = Date().addingTimeInterval(10)
            while model.phase.isBusy && Date() < deadline { try await Task.sleep(nanoseconds: 10_000_000) }
            try expect(model.lastTranscript == exact && clipboard.string(forType: .string) == exact,
                       "original-audio transcription or delivery failed")
            let flowSummary = await flowArchive.archiveCompletedRecordings()
            try expect(flowSummary.converted == 1 && flowArchive.records[0].text == exact,
                       "post-transcription archiving changed the result")
            try expect(try Data(contentsOf: source) == sourceData, "imported source was changed")
            model.cleanup()
            passed.append("first_request_uses_unchanged_wav_and_text_survives_archiving")

            output(["ok": true, "count": passed.count, "passed": passed,
                    "fixtureBytes": sourceData.count, "m4aBytes": compressedBytes.count])
            return 0
        } catch {
            output(["ok": false, "passed": passed, "error": error.localizedDescription])
            return 1
        }
    }

    @MainActor
    private static func waitForSignal(_ signal: DispatchSemaphore) async throws {
        let deadline = Date().addingTimeInterval(10)
        while signal.wait(timeout: .now()) != .success {
            if Date() > deadline { throw AudioArchiveError.conversionFailed }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
    }

    private static func shortFixture(source: URL, destination: URL) throws {
        try autoreleasepool {
            let input = try AVAudioFile(forReading: source)
            let output = try AVAudioFile(forWriting: destination, settings: input.fileFormat.settings)
            guard let buffer = AVAudioPCMBuffer(pcmFormat: input.processingFormat, frameCapacity: 1024) else {
                throw AudioArchiveError.invalidAudio
            }
            try input.read(into: buffer, frameCount: 1024)
            try output.write(from: buffer)
        }
    }

    private static func output(_ result: [String: Any]) {
        let data = try! JSONSerialization.data(withJSONObject: result, options: [.prettyPrinted, .sortedKeys])
        FileHandle.standardOutput.write(data + Data("\n".utf8))
    }
}
