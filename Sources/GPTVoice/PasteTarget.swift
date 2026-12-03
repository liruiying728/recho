import AppKit
import ApplicationServices

/// The app and, when Accessibility allows it, the focused element and window at recording start.
struct PasteTarget {
    let processID: pid_t
    let appName: String?
    let focusedElement: AXUIElement?
    let focusedWindow: AXUIElement?

    /// Captures the frontmost app. Returns nil when this app is frontmost.
    static func captureFrontmost() -> PasteTarget? {
        guard let app = NSWorkspace.shared.frontmostApplication,
              app.processIdentifier != ProcessInfo.processInfo.processIdentifier else { return nil }
        let pid = app.processIdentifier
        guard AccessibilityPermission.check(), let focus = focusedAttributes(of: pid) else { return nil }
        return PasteTarget(processID: pid, appName: app.localizedName,
                           focusedElement: focus.element, focusedWindow: focus.window)
    }

    /// True when the same process is frontmost and any captured focus still matches.
    func isStillFrontmost() -> Bool {
        guard NSWorkspace.shared.frontmostApplication?.processIdentifier == processID else { return false }
        guard focusedElement != nil, focusedWindow != nil,
              let now = Self.focusedAttributes(of: processID) else { return false }
        if let focusedWindow {
            guard CFEqual(focusedWindow, now.window) else { return false }
        }
        if let focusedElement {
            guard CFEqual(focusedElement, now.element) else { return false }
        }
        // Focus queries can wait on another process; the user may switch apps during that wait.
        return NSWorkspace.shared.frontmostApplication?.processIdentifier == processID
    }

    private static func focusedAttributes(of pid: pid_t) -> (element: AXUIElement, window: AXUIElement)? {
        let app = AXUIElementCreateApplication(pid)
        // A hung target must not stall the recording UI for the default multi-second AX timeout.
        guard AXUIElementSetMessagingTimeout(app, 0.2) == .success,
              let element = copyElement(app, kAXFocusedUIElementAttribute),
              let window = copyElement(app, kAXFocusedWindowAttribute) else { return nil }
        return (element, window)
    }

    private static func copyElement(_ owner: AXUIElement, _ attribute: String) -> AXUIElement? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(owner, attribute as CFString, &value) == .success,
              let value, CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return (value as! AXUIElement)
    }
}
