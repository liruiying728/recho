import Foundation

/// Overlay callbacks. The Appearance preview passes `.preview`, which does nothing.
struct DictationOverlayActions {
    var stop: () -> Void
    var cancel: () -> Void
    var dismiss: () -> Void
    var start: () -> Void = {}
    var discard: () -> Void = {}
    var showHistory: () -> Void = {}

    static let preview = DictationOverlayActions(stop: {}, cancel: {}, dismiss: {})
}
