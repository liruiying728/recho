import AppKit
import Combine
import XCTest
@testable import GPTVoice

final class RecordingArchiveTests: XCTestCase {
    private func directory() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("echo-test-\(UUID().uuidString)")
    }

    private func writeWAV(_ url: URL) throws {
        var data = Data("RIFF".utf8)
        func word(_ value: UInt32) { var v = value.littleEndian; withUnsafeBytes(of: &v) { data.append(contentsOf: $0) } }
        func short(_ value: UInt16) { var v = value.littleEndian; withUnsafeBytes(of: &v) { data.append(contentsOf: $0) } }
        word(356); data.append(Data("WAVEfmt ".utf8)); word(16); short(1); short(1)
        word(16_000); word(32_000); short(2); short(16)
        data.append(Data("data".utf8)); word(320); data.append(Data(repeating: 0, count: 320))
        try data.write(to: url)
    }

    @MainActor
    func testInterruptedUploadRestoresAudioWithoutStartingNetworkWork() throws {
        let root = directory()
        defer { try? FileManager.default.removeItem(at: root) }
        let archive = RecordingArchive(rootURL: root)
        let url = try archive.createRecording()
        try writeWAV(url)
        try archive.mark(url, state: .transcribing)
        let reopened = RecordingArchive(rootURL: root)
        XCTAssertEqual(reopened.records.count, 1)
        XCTAssertEqual(reopened.records[0].state, .interrupted)
        XCTAssertTrue(reopened.audioExists(for: reopened.records[0].id))
        XCTAssertNil(reopened.records[0].text)
    }

    @MainActor
    func testTranscriptAndOriginalAudioSurviveReloadThenExplicitDelete() throws {
        let root = directory()
        defer { try? FileManager.default.removeItem(at: root) }
        let archive = RecordingArchive(rootURL: root)
        let url = try archive.createRecording()
        try writeWAV(url)
        let original = try Data(contentsOf: url)
        let exact = "中英文 mixed，保留数字 123 和换行。\n第二行，不自动润色。"
        try archive.saveTranscript(exact, for: url)
        let reopened = RecordingArchive(rootURL: root)
        XCTAssertEqual(reopened.records[0].text, exact)
        XCTAssertEqual(reopened.records[0].state, .ready)
        XCTAssertEqual(try Data(contentsOf: url), original)
        let manifest = url.deletingLastPathComponent().appendingPathComponent("record.json")
        let permissions = try FileManager.default.attributesOfItem(atPath: manifest.path)
        XCTAssertEqual((permissions[.posixPermissions] as? NSNumber)?.intValue, 0o600)
        try reopened.remove(reopened.records[0].id)
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
        XCTAssertTrue(RecordingArchive(rootURL: root).records.isEmpty)
    }

    @MainActor
    func testCorruptManifestIsPreservedAndOtherRecordsStillLoad() throws {
        let root = directory()
        defer { try? FileManager.default.removeItem(at: root) }
        let archive = RecordingArchive(rootURL: root)
        let bad = try archive.createRecording()
        let manifest = bad.deletingLastPathComponent().appendingPathComponent("record.json")
        let original = Data("unreadable but potentially recoverable text".utf8)
        try original.write(to: manifest)
        let good = try archive.createRecording()
        try archive.saveTranscript("仍能找回这一条", for: good)
        let reopened = RecordingArchive(rootURL: root)
        XCTAssertNotNil(reopened.errorMessage)
        XCTAssertEqual(reopened.records.count, 1)
        XCTAssertEqual(reopened.records[0].text, "仍能找回这一条")
        XCTAssertEqual(try Data(contentsOf: manifest), original)
    }

    @MainActor
    func testImportCopiesAudioAndNeverChangesOriginal() throws {
        let root = directory()
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("original.wav")
        try writeWAV(source)
        let archive = RecordingArchive(rootURL: root.appendingPathComponent("records"))
        let owned = try archive.prepare(source)
        XCTAssertNotEqual(owned, source)
        XCTAssertEqual(try Data(contentsOf: owned), try Data(contentsOf: source))
        try archive.remove(archive.records[0].id)
        XCTAssertTrue(FileManager.default.fileExists(atPath: source.path))
    }

    @MainActor
    func testForcedQuitWAVHeaderRepairKeepsAudioPayload() throws {
        let root = directory()
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("interrupted.wav")
        try writeWAV(url)
        var data = try Data(contentsOf: url)
        let payload = data[44...]
        data.replaceSubrange(4..<8, with: Data(repeating: 0, count: 4))
        data.replaceSubrange(40..<44, with: Data(repeating: 0, count: 4))
        try data.write(to: url)
        RecordingArchive.repairWAVIfNeeded(url)
        let repaired = try Data(contentsOf: url)
        XCTAssertEqual(repaired[44...], payload)
        XCTAssertEqual(Array(repaired[40..<44]), [64, 1, 0, 0])
    }

    @MainActor
    func testDiskContainsTranscriptBeforeDeliveryAndAfterModelCleanup() async throws {
        _ = NSApplication.shared
        let root = directory()
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("original.wav")
        try writeWAV(source)
        let archive = RecordingArchive(rootURL: root.appendingPathComponent("records"))
        let history = TranscriptionHistory(fileURL: root.appendingPathComponent("history.json"))
        let suite = "echo-test-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let preferences = AppPreferences(defaults: defaults)
        preferences.automaticPaste = false
        let clipboard = NSPasteboard.withUniqueName()
        defer { clipboard.releaseGlobally() }
        clipboard.setString("old clipboard", forType: .string)
        let text = "文字在交付之前已保存。"
        let model = AppModel(preferences: preferences, pasteboard: clipboard, history: history, archive: archive) { _ in text }
        var inspected = false
        let observer = model.$phase.sink { phase in
            if phase == .pasting {
                let disk = RecordingArchive(rootURL: archive.rootURL)
                XCTAssertEqual(disk.records.first?.text, text)
                XCTAssertEqual(clipboard.string(forType: .string), "old clipboard")
                inspected = true
            }
        }
        defer { observer.cancel() }
        model.transcribeFile(source)
        let deadline = Date().addingTimeInterval(4)
        while model.phase.isBusy && Date() < deadline { try await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertTrue(inspected)
        XCTAssertEqual(clipboard.string(forType: .string), text)
        model.cleanup()
        let disk = RecordingArchive(rootURL: archive.rootURL)
        XCTAssertEqual(disk.records.first?.state, .ready)
        XCTAssertEqual(disk.records.first?.text, text)
        XCTAssertTrue(disk.audioExists(for: disk.records[0].id))
    }
}
