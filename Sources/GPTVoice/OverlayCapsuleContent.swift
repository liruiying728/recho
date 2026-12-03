import SwiftUI

/// Shared content for the live, resizing shell and the static preview.
struct OverlayCapsuleContent: View {
    let state: DictationOverlayState
    let actions: DictationOverlayActions

    @ViewBuilder var body: some View {
        switch state {
        case .recording(let elapsed, let level):
            Circle().fill(Color.red).frame(width: 7, height: 7)
                .accessibilityLabel("正在录音")
            LevelMeterView(level: level).frame(width: 36, height: 18)
            Text(DictationOverlayState.format(elapsed))
                .font(.system(.body, design: .monospaced))
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .accessibilityLabel("Elapsed \(DictationOverlayState.format(elapsed))")
            OverlayIconButton(symbol: "xmark", label: "停止任务并保留录音", action: actions.cancel)
            OverlayIconButton(symbol: "stop.fill", label: "结束录音并转写", prominent: true, action: actions.stop)
        case .working(let label, let cancellable):
            // Secondary-label ring: visible on light and dark surfaces, unlike the small system spinner.
            ProgressView().controlSize(.small)
                .frame(width: 16, height: 16)
            Text(label)
                .font(.body)
                .lineLimit(1)
                .frame(minWidth: 96, alignment: .leading)
            if cancellable {
                OverlayIconButton(symbol: "xmark", label: "停止任务并保留录音", action: actions.cancel)
            } else {
                Color.clear.frame(width: 6, height: 24)
            }
        case .success(let label):
            Image(systemName: "checkmark.circle.fill")
                .foregroundStyle(Color.green)
                .accessibilityHidden(true)
            Text(label)
                .font(.body)
                .lineLimit(1)
                .padding(.trailing, 8)
        case .message(let label, let kind):
            Image(systemName: kind == .noSpeech ? "waveform.slash" :
                    kind == .warning ? "exclamationmark.circle" : "doc.on.clipboard")
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            Text(label)
                .font(.body)
                .lineLimit(1)
                .padding(.trailing, 8)
        case .hidden, .ready, .notice:
            EmptyView()
        }
    }
}
