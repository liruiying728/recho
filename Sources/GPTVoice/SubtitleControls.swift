import SwiftUI

enum SubtitleActionID: String, Hashable {
    case start, restart, discard, cancel, stop, dismiss, recovery
}

struct SubtitleControl: Identifiable {
    let id: SubtitleActionID
    let label: String
    var symbol: String?
    var title: String?
    var prominent = false
    let action: () -> Void
}

enum SubtitleMetrics {
    static let recordingWidth: CGFloat = 256
    static let expandedWidth: CGFloat = 364
    static let rowHeight: CGFloat = 34
    static let controlSize: CGFloat = 34
    static let actionSpacing: CGFloat = 4
    static let coordinateSpace = "recho-subtitle-window"
    static let contentInsets = EdgeInsets(top: 3, leading: 9, bottom: 3, trailing: 9)

    static func preferredWidth(state: DictationOverlayState, detail: String? = nil) -> CGFloat {
        if state == .ready { return 124 }
        if detail != nil || state.isHelp { return expandedWidth }
        switch state {
        case .message(_, .warning), .message(_, .noSpeech): return expandedWidth
        default: return recordingWidth
        }
    }
}

enum SubtitleControls {
    static func actions(state: DictationOverlayState, recoveryTitle: String?, interrupted: Bool,
                        actions: DictationOverlayActions) -> [SubtitleControl] {
        let dismiss = SubtitleControl(id: .dismiss, label: "关闭提示", symbol: "xmark", action: actions.dismiss)
        let start = SubtitleControl(id: .restart, label: "开始新录音", symbol: "mic", action: actions.start)
        switch state {
        case .hidden: return []
        case .ready:
            return [SubtitleControl(id: .start, label: "开始录音", symbol: "mic", title: "开始录音", action: actions.start)]
        case .recording:
            return [SubtitleControl(id: .discard, label: "丢弃本次录音，不转写", symbol: "xmark", action: actions.discard),
                    SubtitleControl(id: .stop, label: "结束录音并转写", symbol: "stop", prominent: true, action: actions.stop)]
        case .working(_, let cancellable):
            return cancellable
                ? [SubtitleControl(id: .cancel, label: "取消任务，保留已有录音", symbol: "xmark", action: actions.cancel)]
                : []
        case .message(_, .warning), .message(_, .noSpeech):
            var controls = [dismiss]
            if let recoveryTitle {
                controls.append(SubtitleControl(id: .recovery, label: recoveryTitle, title: recoveryTitle, action: actions.showHistory))
            }
            if interrupted { controls.append(start) }
            return controls
        case .message, .success, .notice:
            return interrupted ? [dismiss, start] : [dismiss]
        }
    }
}

/// The same compact control is rendered in previews and in the live button-only windows.
/// Its bounds are the complete click target; only glyphs cast a shadow.
struct SubtitleActionButton: View {
    let control: SubtitleControl
    var includeOuterShadow = true
    @ViewState private var hovered = false

    var body: some View {
        Button(action: control.action) {
            SubtitleControlGlyph(control: control)
            .foregroundStyle(Color.white)
            .subtitleGlyphShadow(includeOuter: includeOuterShadow)
            .contentShape(Rectangle())
        }
        .buttonStyle(SubtitleControlStyle(prominent: control.prominent, hovered: hovered,
                                          isIcon: control.title == nil && control.symbol != nil))
        .onHover { hovered = $0 }
        .help(control.label)
        .accessibilityLabel(control.label)
    }
}

struct SubtitleControlGlyph: View {
    let control: SubtitleControl

    var body: some View {
        Group {
            if let title = control.title, let symbol = control.symbol {
                Label(title, systemImage: symbol)
                    .font(.system(size: 13, weight: .medium))
                    .padding(.horizontal, 10)
                    .frame(height: SubtitleMetrics.controlSize)
            } else if let symbol = control.symbol {
                Image(systemName: symbol)
                    .font(.system(size: control.prominent ? 11 : 10, weight: .semibold))
                    .frame(width: SubtitleMetrics.controlSize, height: SubtitleMetrics.controlSize)
            } else {
                Text(control.title ?? control.label)
                    .font(.system(size: 12, weight: .medium))
                    .padding(.horizontal, 10)
                    .frame(height: SubtitleMetrics.controlSize)
            }
        }
    }
}

private struct SubtitleControlStyle: ButtonStyle {
    let prominent: Bool
    let hovered: Bool
    let isIcon: Bool

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background {
                if isIcon {
                    Circle().fill(Color.white.opacity(configuration.isPressed ? 0.28 : hovered ? 0.18 : prominent ? 0.10 : 0))
                        .padding(4)
                } else {
                    Capsule().fill(Color.white.opacity(configuration.isPressed ? 0.25 : hovered ? 0.17 : 0.09))
                        .padding(.vertical, 3)
                }
            }
    }
}

struct SubtitleActionFramePreference: PreferenceKey {
    static var defaultValue: [SubtitleActionID: CGRect] = [:]
    static func reduce(value: inout [SubtitleActionID: CGRect], nextValue: () -> [SubtitleActionID: CGRect]) {
        value.merge(nextValue(), uniquingKeysWith: { _, latest in latest })
    }
}
