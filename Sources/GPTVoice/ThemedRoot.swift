import SwiftUI

/// Applies the saved accent and the default body font to a SwiftUI root, and updates both live.
/// Light and dark come from `NSApp.appearance`, set by `AppearanceController`.
struct ThemedRoot<Content: View>: View {
    @ObservedObject var preferences: AppPreferences
    let content: Content

    init(preferences: AppPreferences, @ViewBuilder content: () -> Content) {
        self.preferences = preferences
        self.content = content()
    }

    var body: some View {
        content
            .font(.body)
            .environment(\.appAccent, Color.accentColor)
            .environment(\.appAccentFill, Color.accentColor)
            .environment(\.appAccentOnFill, Color.white)
            .tint(Color.accentColor)
    }
}
