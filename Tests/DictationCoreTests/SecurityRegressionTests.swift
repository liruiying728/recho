import Foundation
import XCTest
@testable import DictationCore

final class SecurityRegressionTests: XCTestCase {
    private func fixture(_ body: String) throws -> (URL, URL) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let script = root.appendingPathComponent("fake-codex")
        try Data(("#!/bin/sh\n" + body).utf8).write(to: script)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: script.path)
        return (root, script)
    }

    func testCLIExitBeforeSendCannotCrashWithSIGPIPE() async throws {
        let session = try CodexProcessSession(timeout: 1, failure: .refreshFailed,
                                             executable: URL(fileURLWithPath: "/usr/bin/true"))
        defer { session.close() }
        try await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertThrowsError(try session.send(["id": 1]))
    }

    func testTimeoutUnblocksReaderEvenWhenCLIIgnoresTerminate() async throws {
        let (root, script) = try fixture("trap '' TERM\nwhile true; do /bin/sleep 1; done\n")
        defer { try? FileManager.default.removeItem(at: root) }
        let session = try CodexProcessSession(timeout: 0.1, failure: .refreshFailed, executable: script)
        let start = Date()
        do { for try await _ in session.lines {} ; XCTFail("expected timeout") } catch {}
        XCTAssertLessThan(Date().timeIntervalSince(start), 1)
        try await Task.sleep(nanoseconds: 700_000_000)
        XCTAssertFalse(session.process.isRunning)
    }

    func testCancellationUnblocksReader() async throws {
        let (root, script) = try fixture("trap '' TERM\nwhile true; do /bin/sleep 1; done\n")
        defer { try? FileManager.default.removeItem(at: root) }
        let session = try CodexProcessSession(timeout: 5, failure: .refreshFailed, executable: script)
        let task = Task {
            try await withTaskCancellationHandler {
                for try await _ in session.lines {}
            } onCancel: { session.cancel() }
        }
        try await Task.sleep(nanoseconds: 30_000_000)
        let start = Date()
        task.cancel()
        do { try await task.value; XCTFail("expected cancellation") } catch is CancellationError {} catch { XCTFail("\(error)") }
        XCTAssertLessThan(Date().timeIntervalSince(start), 1)
    }

    func testUnterminatedOversizedCLIOutputIsBounded() async throws {
        let (root, script) = try fixture("/bin/dd if=/dev/zero bs=1048577 count=1 2>/dev/null | /usr/bin/tr '\\000' x\n/bin/sleep 5\n")
        defer { try? FileManager.default.removeItem(at: root) }
        let session = try CodexProcessSession(timeout: 4, failure: .refreshFailed, executable: script)
        let start = Date()
        do { for try await _ in session.lines {} ; XCTFail("expected size rejection") } catch {}
        XCTAssertLessThan(Date().timeIntervalSince(start), 3)
    }

    func testRefreshWaitersShareWorkButCancelIndependently() async throws {
        let coordinator = CodexRefreshCoordinator()
        let counter = RefreshCounter()
        let operation: @Sendable () async throws -> CodexCredentials = {
            await counter.increment()
            try await Task.sleep(nanoseconds: 150_000_000)
            return CodexCredentials.from(token: "test-only", accountID: "test-account")
        }
        let first = Task { try await coordinator.refresh(operation: operation) }
        let second = Task { try await coordinator.refresh(operation: operation) }
        try await Task.sleep(nanoseconds: 50_000_000)
        first.cancel()
        do { _ = try await first.value; XCTFail("expected cancellation") } catch is CancellationError {} catch { XCTFail("\(error)") }
        let value = try await second.value
        let count = await counter.value
        XCTAssertEqual(value.accountID, "test-account")
        XCTAssertEqual(count, 1)
    }

    func testRejectsUnsupportedLoginLocations() {
        for url in ["file:///etc/passwd", "http://auth.openai.com/", "https://auth.openai.com.evil.test/", "https://auth.openai.com:9999/", "https://user@auth.openai.com/"] {
            XCTAssertNil(CodexAuthentication.trustedLoginURL(url))
        }
        XCTAssertNotNil(CodexAuthentication.trustedLoginURL("https://auth.openai.com/"))
    }

    func testAudioReadRejectsHardLimitAndKeepsSource() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let audio = root.appendingPathComponent("audio.wav")
        XCTAssertTrue(FileManager.default.createFile(atPath: audio.path, contents: nil))
        let handle = try FileHandle(forWritingTo: audio)
        try handle.truncate(atOffset: UInt64(TranscriptionClient.maximumAudioBytes))
        try handle.close()
        XCTAssertThrowsError(try TranscriptionClient.readAudio(audio))
        XCTAssertEqual((try FileManager.default.attributesOfItem(atPath: audio.path)[.size] as? NSNumber)?.intValue,
                       TranscriptionClient.maximumAudioBytes)
    }
}

private actor RefreshCounter {
    var value = 0
    func increment() { value += 1 }
}
