import AppKit
import ApplicationServices
import Carbon.HIToolbox
import DictationCore

/// Serial owner of the clipboard lease and paste delivery.
/// Call `beginSession()` when recording starts and `deliver(text:automaticPaste:)` when the transcript arrives.
@MainActor
final class PasteCoordinator {
    /// Time that the target app gets to read the pasteboard before the old content returns.
    static let restoreDelay: UInt64 = 750_000_000

    private let pasteboard: NSPasteboard
    private var target: PasteTarget?
    private var snapshot: ClipboardSnapshot?
    private var delivery: Task<PasteOutcome, Never>?

    private let captureTarget: () -> PasteTarget?
    private let validateTarget: (PasteTarget) -> Bool
    private let accessibilityTrusted: () -> Bool
    private let injectPaste: () -> Bool
    private let deliveryDelay: UInt64

    init(pasteboard: NSPasteboard = .general,
         captureTarget: @escaping () -> PasteTarget? = { PasteTarget.captureFrontmost() },
         validateTarget: @escaping (PasteTarget) -> Bool = { $0.isStillFrontmost() },
         accessibilityTrusted: @escaping () -> Bool = { AccessibilityPermission.check() },
         injectPaste: (() -> Bool)? = nil,
         deliveryDelay: UInt64? = nil) {
        self.pasteboard = pasteboard
        self.captureTarget = captureTarget
        self.validateTarget = validateTarget
        self.accessibilityTrusted = accessibilityTrusted
        self.injectPaste = injectPaste ?? { PasteCoordinator.postCommandV() }
        self.deliveryDelay = deliveryDelay ?? Self.restoreDelay
    }

    /// True while a paste or a clipboard restore is pending. Block new recordings while true.
    var isLeasePending: Bool { delivery != nil }

    /// Waits for any pending paste and clipboard restore to finish.
    func waitForLease() async {
        while let pending = delivery { _ = await pending.value }
    }

    /// Captures the paste target and the clipboard. Call at recording start.
    func beginSession(captureContents: Bool = true) {
        guard !isLeasePending else { return }
        snapshot = ClipboardSnapshot.capture(pasteboard, captureContents: captureContents)
        target = captureContents && snapshot?.canRestore == true ? captureTarget() : nil
    }

    /// Drops the captured target and clipboard, for example after Cancel.
    func endSession() {
        target = nil
        snapshot = nil
    }

    /// Explicit user Copy. Writes the original transcript.
    @discardableResult
    func copy(_ text: String) -> Bool {
        guard !isLeasePending else { return false }
        pasteboard.clearContents()
        return pasteboard.setString(text, forType: .string)
    }

    /// Delivers a transcript once. Never replaces a clipboard that changed since `beginSession()`.
    func deliver(text: String, automaticPaste: Bool) async -> PasteOutcome {
        await waitForLease()
        let task = Task { () -> PasteOutcome in
            let outcome = await self.performDelivery(text: text, automaticPaste: automaticPaste)
            self.endSession()
            self.delivery = nil
            return outcome
        }
        delivery = task
        return await task.value
    }

    private func performDelivery(text: String, automaticPaste: Bool) async -> PasteOutcome {
        if let snapshot, pasteboard.changeCount != snapshot.changeCount {
            return .preservedNewerClipboard
        }
        let reason: PasteOutcome.ManualReason?
        if !automaticPaste {
            reason = .automaticPasteOff
        } else if !accessibilityTrusted() {
            reason = .accessibilityMissing
        } else if target == nil || snapshot?.canRestore != true {
            reason = .noTarget
        } else if target.map(validateTarget) != true {
            reason = .targetChanged
        } else {
            reason = nil
        }
        // AX validation can wait on another process. Recheck after it before touching the clipboard.
        if let snapshot, pasteboard.changeCount != snapshot.changeCount {
            return .preservedNewerClipboard
        }
        if let reason {
            write(text)
            return .copied(reason)
        }

        let ownedChange = write(TranscriptText.forAutomaticPaste(text))
        guard injectPaste() else {
            // Keep the transcript on the clipboard for manual recovery.
            return .copied(.injectionFailed)
        }
        try? await Task.sleep(nanoseconds: deliveryDelay)
        if pasteboard.changeCount == ownedChange, let snapshot {
            snapshot.restore(to: pasteboard)
        }
        return .pasted(appName: target?.appName)
    }

    @discardableResult
    private func write(_ text: String) -> Int {
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
        return pasteboard.changeCount
    }

    /// Posts Command+V with explicit flags. Never posts Return.
    private static func postCommandV() -> Bool {
        let source = CGEventSource(stateID: .privateState)
        let key = CGKeyCode(kVK_ANSI_V)
        guard let down = CGEvent(keyboardEventSource: source, virtualKey: key, keyDown: true),
              let up = CGEvent(keyboardEventSource: source, virtualKey: key, keyDown: false) else { return false }
        down.flags = .maskCommand
        up.flags = .maskCommand
        down.post(tap: .cghidEventTap)
        up.post(tap: .cghidEventTap)
        return true
    }
}
