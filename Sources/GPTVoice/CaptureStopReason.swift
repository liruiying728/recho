import Foundation

/// Why capture ended without a normal stop. Kept with the current operation until the next one starts.
enum CaptureStopReason: Equatable {
    case deviceFailure
    case maximumDuration
    case cancelled
    case discarded

    var overlayMessage: String {
        switch self {
        case .deviceFailure: return "录音设备或采集异常，已停止录音"
        case .maximumDuration: return "录音已达 5 分钟，已自动结束"
        case .cancelled: return "任务已取消"
        case .discarded: return "已丢弃本次录音"
        }
    }

    var interruptionDetail: String? {
        switch self {
        case .deviceFailure: return "录音设备或采集异常"
        case .maximumDuration, .cancelled, .discarded: return nil
        }
    }

    var isAutomatic: Bool { self != .cancelled && self != .discarded }
}
