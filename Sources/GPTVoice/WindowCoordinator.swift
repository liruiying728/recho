import AppKit
import UniformTypeIdentifiers

/// Independent native document, settings and setup windows. One of each at a time.
@MainActor
final class WindowCoordinator: NSObject {
    static var recordsContentSize: NSSize {
        let frame = NSRect(x: 0, y: 0, width: 800, height: 600)
        return NSWindow.contentRect(forFrameRect: frame, styleMask: [.titled, .fullSizeContentView]).size
    }

    static var settingsContentSize: NSSize {
        // Newer system tabs occupy a taller title bar once the window is displayed.
        let height: CGFloat
        if #available(macOS 26.0, *) { height = 320 } else { height = 340 }
        let frame = NSRect(x: 0, y: 0, width: 460, height: height)
        return NSWindow.contentRect(forFrameRect: frame, styleMask: .titled).size
    }

    private let model: AppModel
    private var main: HostingWindowController?
    private var settings: HostingWindowController?
    private var onboarding: HostingWindowController?

    init(model: AppModel) { self.model = model; super.init() }

    @objc func showMain() {
        if NSApp.activationPolicy() != .regular { NSApp.setActivationPolicy(.regular) }
        if let main {
            if main.window?.isMiniaturized == true { main.window?.deminiaturize(nil) }
            main.present()
            return
        }
        let controller = HostingWindowController(title: "Recho", size: Self.recordsContentSize,
            minSize: NSSize(width: 480, height: 340), unifiedSurface: true,
            rootView: ThemedRoot(preferences: model.preferences) {
                EchoView(model: model, importAudio: { [weak self] in self?.importAudio() },
                         openSettings: { [weak self] in self?.showSettings() })
            }) { [weak self] in
                self?.main = nil
                NSApp.setActivationPolicy(.accessory)
            }
        main = controller
        controller.present()
    }

    func reopenMainIfAvailable() -> Bool {
        guard main != nil else { return false }
        showMain()
        return true
    }

    @objc func importAudio() {
        guard model.canStart else { return }
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.wav, .mpeg4Audio]
        panel.allowsMultipleSelection = false
        panel.message = "录音会先复制到本地记录，原文件不会被修改。"
        if panel.runModal() == .OK, let url = panel.url { model.transcribeFile(url) }
    }

    @objc func showSettings() {
        if let settings { settings.present(); return }
        let controller = HostingWindowController(title: "设置", size: Self.settingsContentSize,
            minSize: NSSize(width: 430, height: 285),
            rootView: ThemedRoot(preferences: model.preferences) { NativeSettingsView(model: model) }) { [weak self] in
                self?.settings = nil
            }
        settings = controller
        controller.window?.styleMask.remove(.miniaturizable)
        controller.present()
    }

    @objc func showOnboarding() {
        if let onboarding { onboarding.present(); return }
        let controller = HostingWindowController(title: "设置 Recho", size: NSSize(width: 640, height: 520),
            minSize: NSSize(width: 600, height: 480),
            rootView: ThemedRoot(preferences: model.preferences) {
                OnboardingView(model: model) { [weak self] in self?.onboarding?.close() }
            }) { [weak self] in self?.model.endPractice(); self?.onboarding = nil }
        onboarding = controller
        controller.present()
    }

}
