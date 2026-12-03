import AppKit
import SwiftUI

/// Small borderless icon action for secondary, repeatable actions such as "check again".
/// Always has an accessible name and a tooltip.
struct QuietIconButton: View {
    let symbol: String
    let label: String
    var size: CGFloat = 26
    let action: () -> Void

    @ViewState private var hovering = false
    @FocusState private var focused: Bool

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: size > 26 ? 16 : 11, weight: .medium))
                .foregroundStyle(.secondary)
                .frame(width: size, height: size)
                .background(RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(hovering || focused ? AppPalette.well : .clear))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focused($focused)
        .onHover { hovering = $0 }
        .help(label)
        .accessibilityLabel(label)
    }
}
