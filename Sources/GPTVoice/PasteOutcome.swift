import Foundation

/// The result of delivering a transcript. The caller keeps the original transcript in memory in all cases.
enum PasteOutcome: Equatable {
    /// The practice result is visible in the app. The clipboard was not changed.
    case previewed
    enum ManualReason: Equatable {
        case automaticPasteOff
        case accessibilityMissing
        case targetChanged
        case noTarget
        case injectionFailed
    }

    /// Text was pasted into the original app.
    case pasted(appName: String?)
    /// Text is on the clipboard. The user must paste it.
    case copied(ManualReason)
    /// The clipboard changed during dictation. It was not replaced. Offer Copy.
    case preservedNewerClipboard

    var statusPanelMessage: String {
        switch self {
        case .previewed: return "试录完成"
        case .pasted: return "转录成功，已粘贴"
        case .copied: return "转录成功，按 ⌘V 粘贴"
        case .preservedNewerClipboard: return "转录成功，可从记录复制"
        }
    }

    var message: String {
        switch self {
        case .previewed:
            return "试听文字已保存，剪贴板未更改。"
        case .pasted(let name):
            return name.map { "Pasted into \($0)." } ?? "Pasted."
        case .copied(.automaticPasteOff):
            return "文字已保存并复制，按 ⌘V 粘贴。"
        case .copied(.accessibilityMissing):
            return "文字已保存并复制，按 ⌘V 粘贴。自动粘贴需要辅助功能权限。"
        case .copied(.targetChanged):
            return "文字已保存并复制。目标应用已变化，请按 ⌘V 手动粘贴。"
        case .copied(.noTarget):
            return "文字已保存并复制，按 ⌘V 粘贴。"
        case .copied(.injectionFailed):
            return "自动粘贴未完成，文字已保存并复制，按 ⌘V 粘贴。"
        case .preservedNewerClipboard:
            return "期间复制了其他内容，剪贴板未覆盖。文字已保存，可在记录中复制。"
        }
    }

}
