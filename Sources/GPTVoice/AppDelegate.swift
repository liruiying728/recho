import AppKit

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private let options: LaunchOptions
    private let model: AppModel
    private let windows: WindowCoordinator
    private var statusMenu: StatusMenuController?
    private var appearance: AppearanceController?
    private var verificationTrace: VerificationTrace?
    private var observers: [NSObjectProtocol] = []
    private let diagnosticDirectory: URL?

    init(options: LaunchOptions) {
        self.options = options
        if AppHealth.reportDestination != nil {
            let root = FileManager.default.temporaryDirectory.appendingPathComponent("echo-gui-health-\(UUID().uuidString)")
            diagnosticDirectory = root
            model = AppModel(history: TranscriptionHistory(fileURL: root.appendingPathComponent("history.json")),
                             archive: RecordingArchive(rootURL: root.appendingPathComponent("Recordings")))
        } else {
            diagnosticDirectory = nil
            model = AppModel()
        }
        windows = WindowCoordinator(model: model)
        super.init()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        if AppHealth.reportDestination != nil {
            NSApp.setActivationPolicy(.prohibited)
            Task { await AppHealth.runGUIReport(model) }
            return
        }
        NSApp.setActivationPolicy(.accessory)
        NSApp.mainMenu = MainMenuBuilder.make(windows: windows)
        appearance = AppearanceController(preferences: model.preferences)
        statusMenu = StatusMenuController(model: model, windows: windows)
        model.refreshStatus()
        observeOtherLaunches()

        switch options {
        case .showOnboarding:
            windows.showOnboarding()
        case .showSettings:
            windows.showSettings()
        case .transcribeAndPaste(let url):
            verificationTrace = VerificationTrace(model: model)
            if let expected = ProcessInfo.processInfo.environment["CODEX_DICTATION_EXPECT_TARGET"],
               NSWorkspace.shared.frontmostApplication?.bundleIdentifier != expected {
                FileHandle.standardError.write(Data("Verification stopped: the expected target app is not in front.\n".utf8))
                NSApp.terminate(nil)
                return
            }
            model.transcribeFile(url)
        case .practiceAudio(let url):
            verificationTrace = VerificationTrace(model: model)
            model.transcribeFile(url, forPractice: true)
            windows.showOnboarding()
        case .normal:
            break
        }
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        model.refreshStatus()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        windows.reopenMainIfAvailable()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func applicationWillTerminate(_ notification: Notification) {
        statusMenu?.shutdown()
        if let diagnosticDirectory { try? FileManager.default.removeItem(at: diagnosticDirectory) }
    }

    /// Waits for a pending clipboard restore so the old clipboard returns before quitting.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        statusMenu?.shutdown()
        model.beginShutdown()
        guard model.isPasteLeasePending || model.phase == .pasting || model.history.isUpdating
                || model.archive.isArchiving || model.isDeletingRecording else {
            model.cleanup()
            return .terminateNow
        }
        Task {
            await model.waitForDeliveryAndHistory()
            model.cleanup()
            NSApp.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }

    private func observeOtherLaunches() {
        let center = DistributedNotificationCenter.default()
        observers.append(center.addObserver(forName: LaunchOptions.showSettingsNotification, object: nil,
                                            queue: nil) { [weak self] _ in
            DispatchQueue.main.async { self?.windows.showSettings() }
        })
        observers.append(center.addObserver(forName: LaunchOptions.showOnboardingNotification, object: nil,
                                            queue: nil) { [weak self] _ in
            DispatchQueue.main.async { self?.windows.showOnboarding() }
        })
    }
}
