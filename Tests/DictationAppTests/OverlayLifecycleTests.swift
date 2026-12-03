import AppKit
import Combine
import DictationCore
import XCTest
@testable import GPTVoice

final class OverlayLifecycleTests: XCTestCase {
    @MainActor
    func testNoSpeechKeepsItsRecoveryMessageUntilDismissed() async throws {
        let fixture = Fixture()
        defer { fixture.cleanup() }
        fixture.controller.update(for: .failed(DictationFailure(transcriptionError: DictationError.emptyTranscript)))
        XCTAssertEqual(fixture.controller.displayedState, .message(label: "未识别出语音 · 已保留录音", kind: .noSpeech))
        XCTAssertTrue(fixture.controller.isVisible)

        // Outlast the old no-speech hold and fade: recovery must stay available.
        try await Task.sleep(nanoseconds: 350_000_000)
        XCTAssertTrue(fixture.controller.isVisible)
        XCTAssertFalse(fixture.controller.isExiting)
        fixture.controller.dismiss()
        XCTAssertTrue(fixture.controller.isExiting)
        XCTAssertEqual(fixture.controller.displayedState, .message(label: "未识别出语音 · 已保留录音", kind: .noSpeech))
        try await waitUntil { fixture.controller.displayedState == .hidden }
        XCTAssertEqual(fixture.controller.displayedState, .hidden)
    }

    @MainActor
    func testWarningKeepsTheReasonAndRecoveryStepUntilDismissed() async throws {
        let fixture = Fixture()
        defer { fixture.cleanup() }
        let failure = DictationFailure(transcriptionError: URLError(.notConnectedToInternet))
        fixture.controller.update(for: .failed(failure))

        try await Task.sleep(nanoseconds: 350_000_000)

        XCTAssertTrue(fixture.controller.isVisible)
        XCTAssertFalse(fixture.controller.isExiting)
        XCTAssertEqual(fixture.controller.displayedState, .message(label: failure.overlayMessage, kind: .warning))
        XCTAssertEqual(fixture.controller.displayedDetail, failure.message)
        fixture.controller.dismiss()
        try await waitUntil { fixture.controller.displayedState == .hidden }
    }

    @MainActor
    func testAnOldFadeCannotHideNewRecording() async throws {
        let fixture = Fixture()
        defer { fixture.cleanup() }
        fixture.controller.update(for: .finished(.copied(.automaticPasteOff)))
        try await waitUntil { fixture.controller.isExiting }

        fixture.controller.update(for: .recording)
        try await Task.sleep(nanoseconds: 350_000_000)

        XCTAssertTrue(fixture.controller.isVisible)
        XCTAssertFalse(fixture.controller.isExiting)
        XCTAssertEqual(fixture.controller.opacity, 1, accuracy: 0.01)
        guard case .recording = fixture.controller.displayedState else { return XCTFail("New recording was lost") }
    }

    @MainActor
    func testSuccessfulDeliveryShowsConfirmationThenDismissesAutomatically() async throws {
        let fixture = Fixture()
        defer { fixture.cleanup() }
        fixture.controller.update(for: .finished(.pasted(appName: nil)))
        XCTAssertEqual(fixture.controller.displayedState, .success(label: "已粘贴"))
        XCTAssertTrue(fixture.controller.isVisible)

        try await waitUntil { fixture.controller.isExiting }
        XCTAssertEqual(fixture.controller.displayedState, .success(label: "已粘贴"))
        try await waitUntil { fixture.controller.displayedState == .hidden }
        XCTAssertEqual(fixture.controller.displayedState, .hidden)
    }

    @MainActor
    func testClosingHelpPersistsEvenWhenNewWorkInterruptsTheFade() async throws {
        let fixture = Fixture()
        defer { fixture.cleanup() }
        fixture.controller.update(for: .finished(.copied(.accessibilityMissing)))
        XCTAssertTrue(fixture.controller.displayedState.isHelp)

        fixture.controller.dismissHelp()
        fixture.controller.update(for: .recording)
        fixture.controller.update(for: .finished(.copied(.accessibilityMissing)))

        XCTAssertTrue(AppPreferences(defaults: fixture.defaults).manualPasteHelpDismissed)
        XCTAssertEqual(fixture.controller.displayedState, .message(label: "已保存 · 按 ⌘V 粘贴", kind: .info))
        try await waitUntil { fixture.controller.displayedState == .hidden }
    }

    @MainActor
    func testHelpStaysUntilClosedAndAnInterruptedExplanationIsNotAcknowledged() async throws {
        let fixture = Fixture()
        defer { fixture.cleanup() }
        fixture.controller.update(for: .finished(.copied(.accessibilityMissing)))
        fixture.controller.update(for: .recording)
        try await Task.sleep(nanoseconds: 350_000_000)
        XCTAssertTrue(fixture.controller.isVisible)
        XCTAssertFalse(fixture.model.preferences.manualPasteHelpDismissed)

        fixture.controller.update(for: .finished(.copied(.accessibilityMissing)))
        try await Task.sleep(nanoseconds: 350_000_000)
        XCTAssertTrue(fixture.controller.isVisible)
        XCTAssertTrue(fixture.controller.displayedState.isHelp)
        XCTAssertFalse(fixture.model.preferences.manualPasteHelpDismissed)

        fixture.controller.dismissHelp()
        try await waitUntil { fixture.controller.displayedState == .hidden }
        XCTAssertTrue(fixture.model.preferences.manualPasteHelpDismissed)
    }

    @MainActor
    func testRepeatedCopyShowsTheHintAgainWithoutClearingTheResult() async throws {
        let fixture = Fixture()
        defer { fixture.cleanup() }
        fixture.model.preferences.automaticPaste = false
        let audio = try SyntheticAudioFixture.make()
        defer { try? FileManager.default.removeItem(at: audio.deletingLastPathComponent()) }
        fixture.model.transcribeFile(audio)
        try await waitUntil { fixture.model.phase == .finished(.copied(.automaticPasteOff)) }
        try await waitUntil { fixture.controller.displayedState == .hidden }

        fixture.model.copyLastTranscript()

        XCTAssertTrue(fixture.controller.isVisible)
        XCTAssertEqual(fixture.controller.displayedState, .message(label: "已保存 · 按 ⌘V 粘贴", kind: .info))
        XCTAssertEqual(fixture.clipboard.string(forType: .string), "Overlay test text")
        try await waitUntil { fixture.controller.displayedState == .hidden }
        XCTAssertEqual(fixture.model.phase, .finished(.copied(.automaticPasteOff)))
    }

    @MainActor
    func testResizingKeepsTheCentreAndTopEdgeFixed() async throws {
        let fixture = Fixture()
        defer { fixture.cleanup() }
        fixture.controller.update(for: .recording)
        let original = fixture.controller.targetFrame
        fixture.controller.update(for: .failed(longWarning))
        let target = fixture.controller.targetFrame

        XCTAssertGreaterThan(target.height, original.height)
        XCTAssertLessThan(original.width, 340, "Normal recording must keep its compact subtitle layout")
        XCTAssertGreaterThanOrEqual(target.width, original.width)
        XCTAssertEqual(target.midX, original.midX, accuracy: 0.5)
        XCTAssertEqual(target.maxY, original.maxY, accuracy: 0.5)
        if let screen = NSScreen.screens.first(where: { $0.frame.contains(target.origin) }) {
            XCTAssertGreaterThan(target.midY, screen.visibleFrame.midY)
        }
        try await waitUntil { abs(fixture.controller.frame.height - target.height) < 0.5 }
    }

    @MainActor
    func testHeightMovesThroughAnIntermediateFrame() async throws {
        let fixture = Fixture(resize: 0.4)
        defer { fixture.cleanup() }
        fixture.controller.update(for: .recording)
        let original = fixture.controller.frame.height
        fixture.controller.update(for: .failed(longWarning))
        let target = fixture.controller.targetFrame.height
        XCTAssertNotEqual(original, target)

        try await Task.sleep(nanoseconds: 120_000_000)
        let intermediate = fixture.controller.frame.height
        XCTAssertGreaterThan(intermediate, min(original, target))
        XCTAssertLessThan(intermediate, max(original, target))
        try await waitUntil { abs(fixture.controller.frame.height - target) < 0.5 }
    }

    @MainActor
    func testReduceMotionChangesSizeWithoutMovementAndStillFadesOut() async throws {
        let fixture = Fixture(reduceMotion: true)
        defer { fixture.cleanup() }
        fixture.controller.update(for: .recording)
        let original = fixture.controller.frame.height
        fixture.controller.update(for: .failed(longWarning))
        XCTAssertGreaterThan(fixture.controller.targetFrame.height, original)
        XCTAssertEqual(fixture.controller.frame.height, fixture.controller.targetFrame.height, accuracy: 0.5)

        fixture.controller.dismiss()
        XCTAssertTrue(fixture.controller.isExiting)
        XCTAssertNotEqual(fixture.controller.displayedState, .hidden)
        try await waitUntil { fixture.controller.displayedState == .hidden }
    }

    private var longWarning: DictationFailure {
        DictationFailure(message: String(repeating: "网络连接已断开。录音仍保留在本机，请恢复网络后打开记录并重试转写。", count: 5),
                         recovery: .retry, overlayMessage: "转写未完成")
    }

    @MainActor
    private func waitUntil(_ condition: () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(2)
        while !condition(), Date() < deadline {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertTrue(condition(), "Overlay did not reach the expected state")
    }

    @MainActor
    private final class Fixture {
        let suite = "overlay-test-\(UUID().uuidString)"
        let defaults: UserDefaults
        let clipboard: NSPasteboard
        let model: AppModel
        let controller: DictationPanelController

        init(resize: TimeInterval = 0.12, reduceMotion: Bool = false) {
            _ = NSApplication.shared
            FontRegistration.registerBundledFonts()
            defaults = UserDefaults(suiteName: suite)!
            clipboard = NSPasteboard.withUniqueName()
            model = AppModel(preferences: AppPreferences(defaults: defaults), pasteboard: clipboard, history: TranscriptionHistory(fileURL: FileManager.default.temporaryDirectory.appendingPathComponent("gpt-voice-test-\(UUID().uuidString)/history.json"))) { _ in
                "Overlay test text"
            }
            let timing = OverlayTiming(resize: resize, entrance: 0.02, exit: 0.2, reducedFade: 0.1,
                                       success: 0.08, noSpeech: 0.08, warning: 0.08, pasteHint: 0.08, help: 0.08)
            controller = DictationPanelController(model: model, timing: timing, reduceMotion: { reduceMotion })
        }

        func cleanup() {
            controller.shutdown()
            model.cleanup()
            clipboard.releaseGlobally()
            defaults.removePersistentDomain(forName: suite)
        }
    }
}
