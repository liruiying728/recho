import Foundation

/// The single dictation operation state. Only one operation runs at a time.
enum DictationPhase: Equatable {
    case idle
    /// Waiting for microphone permission or a pending clipboard lease.
    case preparing
    case recording
    case transcribing
    case pasting
    case finished(PasteOutcome)
    case failed(DictationFailure)

    /// True while an operation owns the microphone, network, or clipboard.
    var isBusy: Bool {
        switch self {
        case .preparing, .recording, .transcribing, .pasting: return true
        case .idle, .finished, .failed: return false
        }
    }

    var canCancel: Bool {
        switch self {
        case .preparing, .recording, .transcribing: return true
        default: return false
        }
    }

    var statusText: String {
        switch self {
        case .idle: return "准备就绪"
        case .preparing: return "正在准备…"
        case .recording: return "正在录音…"
        case .transcribing: return "正在转写…"
        case .pasting: return "正在粘贴…"
        case .finished(let outcome): return outcome.message
        case .failed(let failure): return failure.message
        }
    }
}
