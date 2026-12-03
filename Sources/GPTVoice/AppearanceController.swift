import AppKit

/// Native surfaces follow the macOS appearance, including changes while running.
@MainActor
final class AppearanceController {
    init(preferences: AppPreferences) { NSApp.appearance = nil }
}
