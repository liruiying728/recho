import Foundation

struct OverlayTiming {
    var resize: TimeInterval = 0.24
    var entrance: TimeInterval = 0.16
    var exit: TimeInterval = 0.18
    var reducedFade: TimeInterval = 0.1
    var success: TimeInterval = 3
    var noSpeech: TimeInterval = 2
    var warning: TimeInterval = 3
    var pasteHint: TimeInterval = 3
    var help: TimeInterval = 7.5

    func hold(for state: DictationOverlayState) -> TimeInterval? {
        switch state {
        case .success: return success
        case .message(_, .noSpeech), .message(_, .warning): return nil
        case .message(_, .info): return pasteHint
        case .notice: return nil
        case .hidden, .ready, .recording, .working: return nil
        }
    }
}
