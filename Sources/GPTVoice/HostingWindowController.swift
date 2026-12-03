import AppKit
import SwiftUI

/// Standard macOS titled window hosting SwiftUI content and its native toolbar.
/// Showing it activates the app because the user asked for it.
@MainActor
final class HostingWindowController: NSWindowController, NSWindowDelegate {
    private let onClose: () -> Void

    init<Content: View>(title: String, size: NSSize, minSize: NSSize = NSSize(width: 640, height: 520),
                        unifiedSurface: Bool = false,
                        rootView: Content, onClose: @escaping () -> Void) {
        self.onClose = onClose
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable],
                              backing: .buffered, defer: false)
        // Keep the native title bar, traffic lights and toolbar layout.
        window.title = title
        window.titleVisibility = .visible
        window.titlebarAppearsTransparent = false
        window.titlebarSeparatorStyle = .automatic
        window.toolbarStyle = .unified
        window.toolbar = nil
        window.isMovableByWindowBackground = false
        window.backgroundColor = .windowBackgroundColor
        if unifiedSurface {
            window.styleMask.insert(.fullSizeContentView)
            window.titleVisibility = .hidden
            window.titlebarAppearsTransparent = true
            window.titlebarSeparatorStyle = .none
            window.isOpaque = false
            window.backgroundColor = .clear
        }
        window.isReleasedWhenClosed = false
        // Open on the user's current desktop instead of switching to the Space where it was last shown.
        window.collectionBehavior.insert(.moveToActiveSpace)
        window.contentMinSize = minSize
        let hosting = NSHostingController(rootView: rootView)
        window.contentViewController = hosting
        window.setContentSize(size)
        window.center()
        super.init(window: window)
        window.delegate = self
    }

    required init?(coder: NSCoder) { nil }

    func present() {
        showWindow(nil)
        window?.makeKeyAndOrderFront(nil)
        if !NSApp.isActive {
            if #available(macOS 14, *) {
                NSApp.activate()
            } else {
                NSApp.activate(ignoringOtherApps: true)
            }
        }
    }

    func windowWillClose(_ notification: Notification) {
        // Ends a shortcut capture so the saved shortcut is registered again.
        window?.makeFirstResponder(nil)
        onClose()
    }
}
