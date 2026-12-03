import AppKit
import SwiftUI

/// System material respects appearance, contrast and Reduce Transparency.
struct OverlaySurface<SurfaceShape: InsettableShape>: ViewModifier {
    let shape: SurfaceShape
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast
    func body(content: Content) -> some View {
        content
            .background {
                if reduceTransparency { shape.fill(Color(nsColor: .windowBackgroundColor)) }
                else if #available(macOS 26.0, *) {
                    Color.clear.glassEffect(.regular, in: shape)
                } else { shape.fill(.regularMaterial) }
            }
            .overlay(shape.strokeBorder(Color(nsColor: .separatorColor), lineWidth: contrast == .increased ? 1.5 : 0.5))
            .clipShape(shape)
    }
}

/// A semantic system material that blurs the desktop behind a window.
struct WindowMaterial: View {
    let material: NSVisualEffectView.Material
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    var body: some View {
        if reduceTransparency {
            Color(nsColor: .windowBackgroundColor)
        } else {
            EffectView(material: material)
        }
    }

    private struct EffectView: NSViewRepresentable {
        let material: NSVisualEffectView.Material

        func makeNSView(context: Context) -> NSVisualEffectView {
            let view = NSVisualEffectView()
            view.blendingMode = .behindWindow
            view.state = .active
            view.material = material
            return view
        }

        func updateNSView(_ view: NSVisualEffectView, context: Context) {
            view.material = material
        }
    }
}
