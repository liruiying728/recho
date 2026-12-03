import Foundation

public enum DictationError: LocalizedError {
    case signInRequired
    case invalidCredentials
    case refreshUnavailable
    case refreshFailed
    case signInFailed
    case invalidAudio
    case audioTooLarge
    case service(Int)
    case invalidResponse
    case emptyTranscript

    public var errorDescription: String? {
        switch self {
        case .signInRequired: return "请通过 Codex CLI 登录 ChatGPT：codex login"
        case .invalidCredentials: return "无法读取 Codex 登录，请重新登录 ChatGPT。"
        case .refreshUnavailable: return "请安装 Codex CLI，以便刷新 ChatGPT 登录。"
        case .refreshFailed: return "无法刷新 ChatGPT 登录，请重新登录。"
        case .signInFailed: return "ChatGPT 登录未完成，请重试登录。"
        case .invalidAudio: return "请选择有效的音频文件。"
        case .audioTooLarge: return "录音必须小于 20 MB；原文件仍保留。"
        case .service(401): return "ChatGPT 登录已过期，请重新登录。"
        case .service(403): return "ChatGPT 拒绝了此听写请求（HTTP 403），请检查账号访问权限。"
        case .service(429): return "ChatGPT 请求受限，请稍后重试。"
        case .service(let code): return "ChatGPT 未能完成转写（HTTP \(code)）。"
        case .invalidResponse: return "ChatGPT 返回的转写结果无法读取。"
        case .emptyTranscript: return "没有识别出语音，原录音已保留。"
        }
    }
}
