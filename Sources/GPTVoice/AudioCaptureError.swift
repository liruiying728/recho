import Foundation

enum AudioCaptureError: LocalizedError, Equatable {
    case microphoneDenied
    case alreadyRecording
    case notRecording
    case cancelled
    case startFailed
    case deviceFailed
    case storageFailed(String)

    var errorDescription: String? {
        switch self {
        case .microphoneDenied: return "Microphone access is off. Turn it on in System Settings."
        case .alreadyRecording: return "A recording is already active."
        case .notRecording: return "No recording is active."
        case .cancelled: return "Recording was cancelled."
        case .startFailed: return "麦克风权限已允许，但录音设备未能启动。请检查系统输入设备。"
        case .deviceFailed: return "The microphone stopped working. Your audio up to this point is kept."
        case .storageFailed(let detail): return "无法创建本地录音文件（\(detail)）。这不是麦克风授权问题。"
        }
    }
}
