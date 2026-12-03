import SwiftUI

/// Apply to glyphs before padding/backgrounds, so only their alpha casts a shadow.
/// Never shadow the full row: spaces between text and controls stay transparent.
private struct SubtitleGlyphShadow: ViewModifier {
    var includeOuter: Bool
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast

    func body(content: Content) -> some View {
        let stronger = reduceTransparency || contrast == .increased
        content
            .shadow(color: .black.opacity(stronger ? 0.95 : 0.80), radius: 1.2, x: 0, y: 0.5)
            .shadow(color: .black.opacity(includeOuter ? (stronger ? 0.45 : 0.24) : 0), radius: 11, x: 0, y: 1)
    }
}

extension View {
    func subtitleGlyphShadow(includeOuter: Bool = true) -> some View {
        modifier(SubtitleGlyphShadow(includeOuter: includeOuter))
    }
}

/// The broad icon shadow lives in the click-through display window, so it is not
/// cut off by the separate 34pt hit-target window.
struct SubtitleControlOuterShadow: View {
    let control: SubtitleControl
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        SubtitleControlGlyph(control: control)
            .foregroundStyle(Color.black.opacity(reduceTransparency || contrast == .increased ? 0.45 : 0.24))
            .blur(radius: 11)
            .offset(y: 1)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}
