import AppKit

/// Private clipboards and injected paste/AX operations only. Never posts keys or captures a microphone.
enum DeliverySafetySelfTest {
    @MainActor
    static func run(root: URL) async -> Int32 {
        _ = NSApplication.shared
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        var passed: [String] = []
        func expect(_ condition: @autoclosure () -> Bool, _ message: String) throws {
            if !condition() { throw NSError(domain: "DeliverySafetyTest", code: 1,
                                           userInfo: [NSLocalizedDescriptionKey: message]) }
        }
        func set(_ text: String) { board.clearContents(); board.setString(text, forType: .string) }
        do {
            set("original")
            var reads = 0
            let manual = ClipboardSnapshot.capture(board, captureContents: false) { _, _ in reads += 1; return nil }
            try expect(reads == 0 && !manual.canRestore, "manual mode read clipboard contents")
            passed.append("manual_capture_reads_only_clipboard_version")

            board.clearContents()
            board.setData(Data(repeating: 1, count: 16), forType: .png)
            let binary = ClipboardSnapshot.capture(board) { _, _ in reads += 1; return nil }
            try expect(reads == 0 && !binary.canRestore, "binary representations were materialized")
            let binaryVersion = board.changeCount
            binary.restore(to: board)
            try expect(board.changeCount == binaryVersion, "incomplete snapshot cleared clipboard")
            passed.append("unknown_binary_is_never_loaded_or_restored")

            set("plain")
            let oversized = ClipboardSnapshot.capture(board) { _, _ in Data(count: ClipboardSnapshot.maximumBytes + 1) }
            try expect(!oversized.canRestore, "oversized snapshot was accepted")
            passed.append("oversized_text_snapshot_is_rejected")

            let missing = ClipboardSnapshot.capture(board) { _, _ in nil }
            try expect(!missing.canRestore, "missing representation was accepted")
            passed.append("missing_representation_is_not_restorable")

            let before = board.changeCount
            let racing = ClipboardSnapshot.capture(board) { _, _ in set("newer during capture"); return Data("old".utf8) }
            try expect(racing.changeCount == before && !racing.canRestore,
                       "snapshot recorded the wrong clipboard generation")
            racing.restore(to: board)
            try expect(board.string(forType: .string) == "newer during capture", "snapshot overwrote newer clipboard")
            passed.append("capture_race_retains_original_version_and_preserves_new_content")

            set("exact\n\nclipboard")
            let complete = ClipboardSnapshot.capture(board)
            set("replacement")
            complete.restore(to: board)
            try expect(complete.canRestore && board.string(forType: .string) == "exact\n\nclipboard", "plain text snapshot lost data")
            passed.append("complete_plain_text_roundtrip_is_exact")

            var targetReads = 0
            let manualPaste = PasteCoordinator(pasteboard: board, captureTarget: { targetReads += 1; return nil },
                                               injectPaste: { false })
            manualPaste.beginSession(captureContents: false)
            let manualOutcome = await manualPaste.deliver(text: "原文\n\nEnglish", automaticPaste: false)
            try expect(manualOutcome == .copied(.automaticPasteOff) && targetReads == 0
                       && board.string(forType: .string) == "原文\n\nEnglish", "manual delivery queried target or changed text")
            passed.append("manual_delivery_skips_target_and_keeps_original_transcript")

            manualPaste.beginSession(captureContents: false)
            set("copied while recording")
            let changed = await manualPaste.deliver(text: "do not overwrite", automaticPaste: false)
            try expect(changed == .preservedNewerClipboard && board.string(forType: .string) == "copied while recording",
                       "manual delivery overwrote newer clipboard")
            passed.append("manual_delivery_preserves_newer_clipboard")

            board.clearContents(); board.setData(Data([1, 2, 3]), forType: .png)
            var injected = 0
            let fallback = PasteCoordinator(pasteboard: board, captureTarget: { nil },
                                             accessibilityTrusted: { true }, injectPaste: { injected += 1; return true })
            fallback.beginSession()
            let fallbackOutcome = await fallback.deliver(text: "safe manual text", automaticPaste: true)
            try expect(fallbackOutcome == .copied(.noTarget) && injected == 0,
                       "unsafe snapshot caused automatic paste")
            passed.append("unsafe_snapshot_falls_back_without_key_injection")

            let fakeTarget = PasteTarget(processID: 0, appName: "Injected test target", focusedElement: nil, focusedWindow: nil)
            set("prior clipboard")
            let focusRace = PasteCoordinator(pasteboard: board, captureTarget: { fakeTarget }, validateTarget: { _ in
                set("newer while AX checked"); return true
            }, accessibilityTrusted: { true }, injectPaste: { injected += 1; return true })
            focusRace.beginSession()
            let focusOutcome = await focusRace.deliver(text: "old result", automaticPaste: true)
            try expect(focusOutcome == .preservedNewerClipboard && injected == 0
                       && board.string(forType: .string) == "newer while AX checked", "AX wait race overwrote clipboard")
            passed.append("clipboard_is_rechecked_after_target_validation")

            set("restore this exact text")
            var injectionStarted = false
            let leased = PasteCoordinator(pasteboard: board, captureTarget: { fakeTarget }, validateTarget: { _ in true },
                                           accessibilityTrusted: { true }, injectPaste: { injectionStarted = true; return true },
                                           deliveryDelay: 30_000_000)
            leased.beginSession()
            let task = Task { await leased.deliver(text: "delivered result", automaticPaste: true) }
            let deadline = Date().addingTimeInterval(2)
            while !injectionStarted && Date() < deadline { await Task.yield() }
            try expect(injectionStarted && leased.isLeasePending, "mock delivery did not acquire clipboard lease")
            leased.copy("must not replace active delivery")
            try expect(board.string(forType: .string) == "delivered result", "explicit copy bypassed lease")
            let leaseOutcome = await task.value
            try expect(leaseOutcome == .pasted(appName: "Injected test target") && !leased.isLeasePending
                       && board.string(forType: .string) == "restore this exact text", "lease did not restore clipboard")
            passed.append("copy_cannot_replace_active_lease_and_restore_completes")

            output(["ok": true, "count": passed.count, "passed": passed])
            return 0
        } catch {
            output(["ok": false, "passed": passed, "error": error.localizedDescription])
            return 1
        }
    }

    private static func output(_ result: [String: Any]) {
        guard let data = try? JSONSerialization.data(withJSONObject: result, options: [.prettyPrinted, .sortedKeys]) else { return }
        FileHandle.standardOutput.write(data + Data("\n".utf8))
    }
}
