import SwiftUI

/// Native control inside the nonactivating recording panel.
struct OverlayIconButton: View {
    let symbol: String
    let label: String
    var prominent = false
    let action: () -> Void
    var body: some View {
        Group {
            if prominent {
                button.buttonStyle(.borderedProminent)
            } else {
                button.buttonStyle(.bordered)
            }
        }.controlSize(.small).help(label).accessibilityLabel(label)
    }
    private var button: some View {
        Button(action: action) {
            Image(systemName: symbol).frame(width: 12, height: 16)
        }
    }
}
