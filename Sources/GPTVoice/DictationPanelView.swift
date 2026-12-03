import SwiftUI

/// The display is click-through. Separate button windows use the reported action frames.
struct DictationPanelView: View {
    @ObservedObject var presentation: OverlayPresentation
    let actions: DictationOverlayActions
    var externalControls = false
    var onActionFramesChanged: (([SubtitleActionID: CGRect]) -> Void)?

    var body: some View {
        TopDictationContent(state: presentation.state, detail: presentation.detail,
                            interrupted: presentation.interrupted, flash: presentation.interruptionFlash,
                            recoveryTitle: presentation.recoveryTitle, actions: actions,
                            externalControls: externalControls)
            .coordinateSpace(name: SubtitleMetrics.coordinateSpace)
            .onPreferenceChange(SubtitleActionFramePreference.self) { frames in
                onActionFramesChanged?(frames)
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Recho 录音状态")
    }
}

/// Shared layout for the live display and static previews.
struct TopDictationContent: View {
    let state: DictationOverlayState
    var detail: String?
    var interrupted = false
    var flash = false
    var recoveryTitle: String? = "查看记录"
    let actions: DictationOverlayActions
    var externalControls = false

    private let alertColor = Color(red: 1, green: 0.43, blue: 0.39)
    private var shape: RoundedRectangle {
        RoundedRectangle(cornerRadius: 21, style: .continuous)
    }

    var body: some View {
        if state != .hidden {
            content
                .padding(SubtitleMetrics.contentInsets)
                .frame(maxWidth: .infinity)
                .background {
                    shape.fill(LinearGradient(colors: [Color(white: 0.15), Color(white: 0.075)],
                                              startPoint: .top, endPoint: .bottom))
                }
                .overlay {
                    shape.fill(alertColor.opacity(flash ? 0.16 : 0))
                        .allowsHitTesting(false)
                }
                .overlay {
                    shape.strokeBorder(interrupted ? alertColor.opacity(flash ? 1 : 0.52)
                                       : Color.white.opacity(0.18), lineWidth: flash ? 2 : 1)
                        .allowsHitTesting(false)
                }
                .foregroundStyle(.white)
        }
    }

    @ViewBuilder private var content: some View {
        switch state {
        case .ready:
            if let start = controls.first { controlView(start).frame(maxWidth: .infinity) }
        case .recording(let elapsed, let level):
            HStack(spacing: 6) {
                if let discard = controls.first(where: { $0.id == .discard }) { controlView(discard) }
                Spacer(minLength: 0)
                LevelMeterView(level: level).frame(width: 28, height: 14)
                    .environment(\.appAccent, Color.white.opacity(0.84))
                    .accessibilityHidden(true)
                Circle().fill(alertColor).frame(width: 5, height: 5)
                    .accessibilityHidden(true)
                Text("录音中").font(.system(size: 13, weight: .medium))
                    .fixedSize()
                Rectangle().fill(.white.opacity(0.20)).frame(width: 1, height: 13)
                    .accessibilityHidden(true)
                Text(DictationOverlayState.format(elapsed))
                    .font(.system(size: 13, design: .monospaced))
                    .monospacedDigit()
                    .fixedSize()
                    .accessibilityLabel("已录音 \(DictationOverlayState.format(elapsed))")
                Spacer(minLength: 0)
                if let stop = controls.first(where: { $0.id == .stop }) { controlView(stop) }
            }
            .frame(minHeight: SubtitleMetrics.rowHeight)
        default:
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    status
                    Spacer(minLength: 3)
                    HStack(spacing: SubtitleMetrics.actionSpacing) {
                        ForEach(controls.filter { $0.id != .recovery }) { controlView($0) }
                    }
                }
                .frame(minHeight: SubtitleMetrics.rowHeight)
                if let detail, !interrupted { subtitle(detail).padding(.horizontal, 5) }
                if case .notice(let notice) = state { subtitle(notice.message).padding(.horizontal, 5) }
                if let recovery = controls.first(where: { $0.id == .recovery }) {
                    controlView(recovery)
                }
            }
            .padding(.vertical, detail != nil || state.isHelp ? 4 : 0)
        }
    }

    private var controls: [SubtitleControl] {
        SubtitleControls.actions(state: state, recoveryTitle: recoveryTitle,
                                 interrupted: interrupted, actions: actions)
    }

    private var title: String {
        if interrupted { return "录音已中断" }
        switch state {
        case .working(let label, _), .success(let label), .message(let label, _): return label
        case .notice(let notice): return notice.title
        case .hidden, .ready, .recording: return ""
        }
    }

    private var status: some View {
        HStack(spacing: 8) {
            if interrupted {
                Image(systemName: "exclamationmark.circle").font(.system(size: 15, weight: .medium))
                    .foregroundStyle(alertColor)
                    .accessibilityHidden(true)
            } else if case .working = state {
                ProgressView().controlSize(.mini).tint(.white).frame(width: 12, height: 12)
                    .accessibilityHidden(true)
            } else if case .message(_, .warning) = state {
                Image(systemName: "exclamationmark.triangle").font(.system(size: 12))
                    .foregroundStyle(alertColor).accessibilityHidden(true)
            } else if case .success = state {
                Image(systemName: "checkmark").font(.system(size: 12, weight: .semibold))
                    .accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.system(size: 13, weight: .semibold))
                    .fixedSize(horizontal: false, vertical: true)
                if interrupted, let detail { subtitle(detail) }
            }
        }
        .padding(.leading, 5)
    }

    private func subtitle(_ text: String) -> some View {
        Text(text).font(.system(size: 12))
            .foregroundStyle(.white.opacity(0.82))
            .fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder private func controlView(_ control: SubtitleControl) -> some View {
        if externalControls {
            SubtitleActionButton(control: control)
                .hidden()
                .accessibilityHidden(true)
                .allowsHitTesting(false)
                .background {
                    GeometryReader { proxy in
                        Color.clear.preference(key: SubtitleActionFramePreference.self,
                            value: [control.id: proxy.frame(in: .named(SubtitleMetrics.coordinateSpace))])
                    }
                }
        } else {
            SubtitleActionButton(control: control)
        }
    }
}
