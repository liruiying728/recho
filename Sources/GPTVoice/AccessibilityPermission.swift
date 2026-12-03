import ApplicationServices

/// Read only. Do not probe another app or prompt when automatic paste is disabled.
enum AccessibilityPermission {
    static func check() -> Bool { AXIsProcessTrusted() }
}
