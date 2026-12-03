import Foundation

/// What the overlay shows. Built from the model, or set explicitly for the Appearance preview.
enum DictationOverlayState: Equatable {
    case hidden
    case ready
    case recording(elapsed: TimeInterval, level: Float)
    case working(label: String, cancellable: Bool)
    case success(label: String)
    case message(label: String, kind: OverlayMessageKind)
    case notice(DictationOverlayNotice)

    init(phase: DictationPhase, elapsed: TimeInterval, level: Float, manualPasteHelpDismissed: Bool = true) {
        switch phase {
        case .idle:
            self = .hidden
        case .preparing:
            self = .working(label: "正在准备…", cancellable: true)
        case .recording:
            self = .recording(elapsed: elapsed, level: level)
        case .transcribing:
            self = .working(label: "正在转写…", cancellable: true)
        case .pasting:
            self = .working(label: "正在粘贴…", cancellable: false)
        case .finished(.pasted):
            self = .success(label: "已粘贴")
        case .finished(.previewed):
            self = .success(label: "试听结果已保存")
        case .finished(.copied(.accessibilityMissing)) where !manualPasteHelpDismissed:
            self = .notice(DictationOverlayNotice(title: "已保存并复制",
                message: "文字已保存，按 ⌘V 粘贴。自动粘贴需要允许辅助功能。"))
        case .finished(.copied):
            self = .message(label: "已保存 · 按 ⌘V 粘贴", kind: .info)
        case .finished(.preservedNewerClipboard):
            self = .message(label: "文字已保存 · 可从记录复制", kind: .info)
        case .failed(let failure):
            self = .message(label: failure.overlayMessage, kind: failure.kind == .noSpeech ? .noSpeech : .warning)
        }
    }

    var transitionID: String {
        switch self {
        case .hidden: return "hidden"
        case .ready: return "ready"
        case .recording: return "recording"
        case .working(let label, _): return "working-\(label)"
        case .success(let label): return "success-\(label)"
        case .message(let label, _): return "message-\(label)"
        case .notice: return "manual-paste-help"
        }
    }

    var isHelp: Bool {
        if case .notice = self { return true }
        return false
    }

    var announcement: String? {
        switch self {
        case .success(let label), .message(let label, _): return label
        case .notice(let notice): return "\(notice.title). \(notice.message)"
        case .hidden, .ready, .recording, .working: return nil
        }
    }

    static func format(_ seconds: TimeInterval) -> String {
        let total = Int(seconds)
        return String(format: "%02d:%02d", total / 60, total % 60)
    }
}
