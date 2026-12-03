import SwiftUI

/// Static appearance preview using the live recording capsule.
struct DictationOverlayView: View {
    let state: DictationOverlayState
    let actions: DictationOverlayActions

    var body: some View {
        TopDictationContent(state: state, actions: actions)
            .frame(width: SubtitleMetrics.preferredWidth(state: state))
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Recho 录音状态预览")
    }
}
