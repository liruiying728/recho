import Foundation

/// Deterministic storage regression checks. Synthetic PCM only; no recording or upload.
enum StorageSafetySelfTest {
    @MainActor
    static func run(root: URL) async -> Int32 {
        var passed: [String] = []
        let manager = FileManager.default
        func expect(_ condition: @autoclosure () throws -> Bool, _ description: String) throws {
            if try !condition() { throw NSError(domain: "StorageSafetyCheck", code: 1,
                                                userInfo: [NSLocalizedDescriptionKey: description]) }
        }
        func rejects(_ action: () throws -> Void) -> Bool {
            do { try action(); return false } catch { return true }
        }
        do {
            try manager.createDirectory(at: root, withIntermediateDirectories: true)
            let fixture = root.appendingPathComponent("fixture.wav")
            let sourceBytes = wav()
            try sourceBytes.write(to: fixture)

            let archive = RecordingArchive(rootURL: root.appendingPathComponent("recordings"))
            try expect(rejects { _ = try archive.prepare(root.appendingPathComponent("missing.wav")) },
                       "missing source was accepted")
            try expect(rejects { try archive.mark(fixture, state: .transcribing) }, "unowned mark succeeded")
            try expect(rejects { try archive.saveTranscript("text", for: fixture) }, "unowned save succeeded")
            try expect(archive.records.isEmpty, "missing inputs created phantom success records")
            passed.append("missing_audio_and_unowned_mutation_rejected")

            let owned = try archive.prepare(fixture)
            try archive.saveTranscript("old text", for: owned)
            let record = archive.records[0]
            let manifest = owned.deletingLastPathComponent().appendingPathComponent("record.json")
            let diskBefore = try Data(contentsOf: manifest)
            // No unsaved changes exist. Retry Save must not blindly overwrite a newer disk copy.
            var external = record
            external.text = "newer durable text"
            let newer = try JSONEncoder().encode(external)
            try newer.write(to: manifest)
            archive.retrySave()
            try expect(try Data(contentsOf: manifest) == newer, "retry rewrote a clean record")
            passed.append("retry_save_only_writes_dirty_records")
            try diskBefore.write(to: manifest)

            // Force an atomic replacement failure while preserving the old manifest and audio.
            let original = manifest.appendingPathExtension("retained")
            try manager.moveItem(at: manifest, to: original)
            try manager.createDirectory(at: manifest, withIntermediateDirectories: false)
            try expect(rejects { try archive.saveTranscript("returned text must survive", for: owned) },
                       "blocked transcript save succeeded")
            try expect(archive.records[0].text == "returned text must survive", "failed save lost memory text")
            try manager.removeItem(at: manifest)
            archive.retrySave()
            let restored = RecordingArchive(rootURL: archive.rootURL)
            try expect(restored.records[0].text == "returned text must survive" && restored.records[0].state == .ready,
                       "retry did not restore successful transcript state")
            try expect(try Data(contentsOf: owned) == sourceBytes, "failed save changed original audio")
            passed.append("disk_failure_retry_restores_ready_text_without_retranscription")

            let interrupted = RecordingArchive(rootURL: root.appendingPathComponent("readonly-recovery"))
            let interruptedAudio = try interrupted.prepare(fixture)
            try interrupted.mark(interruptedAudio, state: .transcribing)
            let folder = interruptedAudio.deletingLastPathComponent()
            try manager.setAttributes([.posixPermissions: 0o500], ofItemAtPath: folder.path)
            defer { try? manager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path) }
            let recovered = RecordingArchive(rootURL: interrupted.rootURL)
            try expect(recovered.records.count == 1 && recovered.records[0].state == .interrupted,
                       "recovery write failure hid a readable record")
            try expect(recovered.errorMessage != nil, "recovery write failure was not reported")
            try manager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)
            recovered.retrySave()
            try expect(recovered.errorMessage == nil && RecordingArchive(rootURL: interrupted.rootURL).records.count == 1,
                       "recovered metadata could not be saved after disk access returned")
            passed.append("readable_interrupted_record_remains_visible_when_recovery_write_fails")

            let withTail = root.appendingPathComponent("complete-with-trailing-chunk.wav")
            let tailBytes = wav(withTail: true)
            try tailBytes.write(to: withTail)
            RecordingArchive.repairWAVIfNeeded(withTail)
            try expect(try Data(contentsOf: withTail) == tailBytes, "WAV repair converted metadata into audio")
            var broken = sourceBytes
            broken.replaceSubrange(4..<8, with: Data(repeating: 0, count: 4))
            broken.replaceSubrange(40..<44, with: Data(repeating: 0, count: 4))
            let incomplete = root.appendingPathComponent("interrupted.wav")
            try broken.write(to: incomplete)
            RecordingArchive.repairWAVIfNeeded(incomplete)
            try expect(try Data(contentsOf: incomplete) == sourceBytes, "placeholder WAV did not recover exact payload")
            var dataOnlyPlaceholder = sourceBytes
            dataOnlyPlaceholder.replaceSubrange(40..<44, with: Data(repeating: 0, count: 4))
            try dataOnlyPlaceholder.write(to: incomplete)
            RecordingArchive.repairWAVIfNeeded(incomplete)
            try expect(try Data(contentsOf: incomplete) == sourceBytes, "zero data size with payload was not repaired")
            passed.append("wav_repair_preserves_complete_trailing_chunks_and_restores_placeholders")

            let originalAudio = root.appendingPathComponent("original.wav")
            try sourceBytes.write(to: originalAudio)
            try manager.setAttributes([.posixPermissions: 0o640], ofItemAtPath: originalAudio.path)
            let link = root.appendingPathComponent("selected-link.wav")
            try manager.createSymbolicLink(at: link, withDestinationURL: originalAudio)
            let imported = try archive.prepare(link)
            try expect(try imported.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink != true,
                       "import retained an external symlink")
            let originalMode = (try manager.attributesOfItem(atPath: originalAudio.path)[.posixPermissions] as? NSNumber)?.intValue
            try expect(originalMode == 0o640, "import modified original file permissions")
            try manager.removeItem(at: originalAudio)
            try expect(try Data(contentsOf: imported) == sourceBytes, "import was lost when linked source disappeared")
            passed.append("symlink_import_copies_bytes_and_never_changes_source")

            let outsideRoot = root.appendingPathComponent("outside-recordings")
            let outside = RecordingArchive(rootURL: outsideRoot)
            let outsideAudio = try outside.prepare(fixture)
            let outsideID = outside.records[0].id
            let attackRoot = root.appendingPathComponent("linked-directory-recordings")
            try manager.createDirectory(at: attackRoot, withIntermediateDirectories: true)
            try manager.createSymbolicLink(at: attackRoot.appendingPathComponent(outsideID.uuidString),
                                          withDestinationURL: outsideAudio.deletingLastPathComponent())
            let rejectedDirectory = RecordingArchive(rootURL: attackRoot)
            try expect(rejectedDirectory.records.isEmpty && rejectedDirectory.errorMessage != nil,
                       "load followed a symlinked UUID directory")
            let linkedRoot = root.appendingPathComponent("linked-root")
            try manager.createSymbolicLink(at: linkedRoot, withDestinationURL: outsideRoot)
            let rejectedRoot = RecordingArchive(rootURL: linkedRoot)
            try expect(rejects { _ = try rejectedRoot.createRecording() }, "persist followed a symlinked root")
            let replacedAudio = try archive.createRecording()
            try manager.createSymbolicLink(at: replacedAudio, withDestinationURL: outsideAudio)
            try expect(rejects { _ = try archive.prepare(replacedAudio) }, "owned audio symlink was accepted")
            var outsideBroken = sourceBytes
            outsideBroken.replaceSubrange(4..<8, with: Data(repeating: 0, count: 4))
            outsideBroken.replaceSubrange(40..<44, with: Data(repeating: 0, count: 4))
            try outsideBroken.write(to: outsideAudio)
            RecordingArchive.repairWAVIfNeeded(replacedAudio)
            try expect(try Data(contentsOf: outsideAudio) == outsideBroken, "repair followed an external audio link")
            passed.append("symlinked_archive_directories_and_owned_audio_are_rejected")

            let historyURL = root.appendingPathComponent("history/history.json")
            let repository = HistoryRepository(fileURL: historyURL)
            let entry = HistoryEntry(text: "synthetic history", delivery: .copied)
            let saved = await repository.perform(.append(entry))
            try expect(saved.errorMessage == nil, "history save failed")
            let historyPermissions = (try manager.attributesOfItem(atPath: historyURL.path)[.posixPermissions] as? NSNumber)?.intValue
            try expect(historyPermissions == 0o600, "history permissions are not private")
            let reloaded = await HistoryRepository(fileURL: historyURL).perform(.load)
            try expect(reloaded.entries == [entry], "history atomic save did not reload exactly")
            passed.append("history_atomic_save_and_private_permissions")

            let legacyRoot = root.appendingPathComponent("legacy-base/Recordings")
            let legacyID = UUID()
            let legacyFolder = legacyRoot.appendingPathComponent(legacyID.uuidString)
            try manager.createDirectory(at: legacyFolder, withIntermediateDirectories: true)
            let legacyRecord = SavedRecording(id: legacyID, createdAt: Date(timeIntervalSince1970: 1_700_000_000), state: .ready, text: "原文 English\n保持不变")
            try JSONEncoder().encode(legacyRecord).write(to: legacyFolder.appendingPathComponent("record.json"))
            try sourceBytes.write(to: legacyFolder.appendingPathComponent("audio.wav"))
            let renamed = RecordingArchive(rootURL: legacyRoot)
            renamed.organizeLegacyNames()
            await Task.yield()
            await renamed.waitForArchiving()
            let datedAudio = renamed.audioURL(for: legacyID)
            try expect(datedAudio.deletingLastPathComponent().lastPathComponent.hasPrefix("2023-") && datedAudio.lastPathComponent.hasPrefix("2023-"), "legacy names were not converted to local timestamps")
            let renamedReload = RecordingArchive(rootURL: legacyRoot)
            try expect(renamedReload.records.first?.id == legacyID && renamedReload.records.first?.text == legacyRecord.text, "renaming lost identity or text")
            try expect(try Data(contentsOf: datedAudio) == sourceBytes, "renaming changed original WAV")
            passed.append("legacy_timestamp_rename_preserves_identity_text_and_audio")
            let migrated = root.appendingPathComponent("selected-location")
            try StorageLocation.copyVerified(from: legacyRoot.deletingLastPathComponent(), to: migrated)
            let movedReload = RecordingArchive(rootURL: migrated.appendingPathComponent("Recordings"))
            try expect(movedReload.records.first?.text == legacyRecord.text && movedReload.audioExists(for: legacyID), "location migration failed to reload")
            try expect(manager.fileExists(atPath: datedAudio.path), "migration removed source before user could verify")
            try expect(rejects { try StorageLocation.copyVerified(from: legacyRoot.deletingLastPathComponent(), to: migrated) }, "migration overwrote existing destination")
            passed.append("location_migration_verifies_copy_keeps_source_and_rejects_overwrite")

            return report(["ok": true, "count": passed.count, "passed": passed], status: 0)
        } catch {
            return report(["ok": false, "passed": passed, "error": error.localizedDescription], status: 1)
        }
    }

    private static func wav(withTail: Bool = false) -> Data {
        var data = Data("RIFF".utf8)
        func word(_ value: UInt32) { var v = value.littleEndian; withUnsafeBytes(of: &v) { data.append(contentsOf: $0) } }
        func short(_ value: UInt16) { var v = value.littleEndian; withUnsafeBytes(of: &v) { data.append(contentsOf: $0) } }
        let tail = Data("LIST".utf8) + Data([4, 0, 0, 0]) + Data("INFO".utf8)
        word(UInt32(356 + (withTail ? tail.count : 0)))
        data.append(Data("WAVEfmt ".utf8)); word(16); short(1); short(1)
        word(16_000); word(32_000); short(2); short(16)
        data.append(Data("data".utf8)); word(320); data.append(Data(repeating: 0, count: 320))
        if withTail { data.append(tail) }
        return data
    }

    private static func report(_ value: [String: Any], status: Int32) -> Int32 {
        if let data = try? JSONSerialization.data(withJSONObject: value, options: [.prettyPrinted, .sortedKeys]) {
            FileHandle.standardOutput.write(data + Data("\n".utf8))
        }
        return status
    }
}
