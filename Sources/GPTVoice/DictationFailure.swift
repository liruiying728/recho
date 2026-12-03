import DictationCore
import Foundation

/// A user-facing failure with one recovery path.
struct DictationFailure: Equatable {
    enum Kind: Equatable {
        case noSpeech
        case other
    }

    enum Recovery: Equatable {
        /// The audio is kept. Retry sends it again.
        case retry
        /// The audio is kept. Sign in, then Retry.
        case signInThenRetry
        /// Turn on the microphone in System Settings.
        case microphoneSettings
        /// Nothing to retry.
        case none
    }

    let message: String
    let recovery: Recovery
    let overlayMessage: String
    let kind: Kind

    var keepsAudio: Bool { recovery == .retry || recovery == .signInThenRetry }

    init(message: String, recovery: Recovery, overlayMessage: String = "任务已停止 · 已保留录音", kind: Kind = .other) {
        self.message = message
        self.recovery = recovery
        self.overlayMessage = overlayMessage
        self.kind = kind
    }

    /// Maps a transcription error to plain recovery text.
    init(transcriptionError error: Error) {
        switch error {
        case DictationError.signInRequired, DictationError.invalidCredentials,
             DictationError.refreshFailed, DictationError.service(401):
            self.init(message: "ChatGPT 登录已失效。请在“连接与设置”重新登录，再重试。",
                      recovery: .signInThenRetry, overlayMessage: "需要登录 ChatGPT")
        case DictationError.refreshUnavailable:
            self.init(message: "请安装 Codex CLI 并登录 ChatGPT，再重试。",
                      recovery: .signInThenRetry, overlayMessage: "需要登录 ChatGPT")
        case DictationError.audioTooLarge:
            self.init(message: "录音超过上传大小限制。原录音已保留，请打开检查。", recovery: .none,
                      overlayMessage: "录音过长 · 已保留")
        case DictationError.invalidAudio:
            self.init(message: "无法读取这段录音，原文件已保留。", recovery: .none,
                      overlayMessage: "录音无法读取")
        case DictationError.emptyTranscript:
            self.init(message: "没有识别出语音，原录音仍保留，可以打开检查或重新转写。", recovery: .none,
                      overlayMessage: "未识别出语音 · 已保留录音", kind: .noSpeech)
        case DictationError.service(429):
            self.init(message: "ChatGPT 暂时限制了请求。录音已保留，请稍后重试。", recovery: .retry,
                      overlayMessage: "稍后重试 · 已保留录音")
        case let error as DictationError:
            self.init(message: "\(error.localizedDescription) 原录音已保留，可以重试。", recovery: .retry,
                      overlayMessage: "转写未完成 · 已保留录音")
        case is URLError:
            self.init(message: "无法连接 ChatGPT。录音已保留，检查网络后重试。", recovery: .retry,
                      overlayMessage: "连接失败 · 已保留录音")
        default:
            self.init(message: "转写未完成。录音已保留，可以稍后重试。", recovery: .retry,
                      overlayMessage: "转写未完成 · 已保留录音")
        }
    }

    init(captureError error: AudioCaptureError, audioKept: Bool) {
        switch error {
        case .microphoneDenied:
            self.init(message: "麦克风权限未开启，请在系统设置中允许。",
                      recovery: .microphoneSettings, overlayMessage: "请允许麦克风")
        case .deviceFailed where audioKept:
            self.init(message: "麦克风已中断。现有录音已保留，可以重试转写。",
                      recovery: .retry, overlayMessage: "录音中断 · 已保留")
        case .storageFailed:
            self.init(message: error.localizedDescription, recovery: .none,
                      overlayMessage: "录音文件创建失败")
        default:
            self.init(message: error.localizedDescription + " 请检查后重新开始录音。", recovery: .none,
                      overlayMessage: "麦克风不可用")
        }
    }
}
