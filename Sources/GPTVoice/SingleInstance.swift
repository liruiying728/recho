import AppKit

/// Prevents a second GUI instance from registering a second shortcut.
enum SingleInstance {
    /// A normal duplicate launch leaves the running instance undisturbed.
    static func forwardToRunningInstance(_ options: LaunchOptions) -> Bool {
        guard let bundleID = Bundle.main.bundleIdentifier else { return false }
        let ownPID = ProcessInfo.processInfo.processIdentifier
        let others = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
            .filter { $0.processIdentifier != ownPID && !$0.isTerminated }
        guard !others.isEmpty else { return false }
        let name: Notification.Name
        switch options {
        case .showSettings: name = LaunchOptions.showSettingsNotification
        case .showOnboarding: name = LaunchOptions.showOnboardingNotification
        case .normal: return true
        case .transcribeAndPaste, .practiceAudio: return false
        }
        DistributedNotificationCenter.default().postNotificationName(name, object: nil, userInfo: nil,
                                                                     deliverImmediately: true)
        return true
    }
}
