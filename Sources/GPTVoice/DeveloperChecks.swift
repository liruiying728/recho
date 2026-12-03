import AppKit
import SwiftUI
import ScreenCaptureKit

enum DeveloperChecks {
    /// Uses a private test clipboard and caller-supplied local storage. Never records the microphone.
    @MainActor
    static func flow(audio: URL, root: URL) async -> Int32 {
        _ = NSApplication.shared
        let archive = RecordingArchive(rootURL: root.appendingPathComponent("Recordings"))
        let history = TranscriptionHistory(fileURL: root.appendingPathComponent("history.json"))
        let defaults = UserDefaults(suiteName: "local.echo-dictation.verification")!
        let preferences = AppPreferences(defaults: defaults)
        preferences.automaticPaste = false
        let clipboard = NSPasteboard.withUniqueName()
        defer { clipboard.releaseGlobally(); defaults.removePersistentDomain(forName: "local.echo-dictation.verification") }
        let model = AppModel(preferences: preferences, pasteboard: clipboard, history: history, archive: archive)
        defer { model.cleanup() }
        model.transcribeFile(audio)
        let deadline = Date().addingTimeInterval(180)
        while model.phase.isBusy && Date() < deadline {
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
        let restored = RecordingArchive(rootURL: archive.rootURL)
        let latest = restored.records.first
        let saved = latest?.text
        let success = saved?.isEmpty == false && saved == clipboard.string(forType: .string)
            && latest?.state == .ready && latest.map { restored.audioExists(for: $0.id) } == true
        let result: [String: Any] = [
            "ok": success,
            "phase": model.statusText,
            "textPersistedAfterReload": saved != nil,
            "privateClipboardMatches": saved != nil && saved == clipboard.string(forType: .string),
            "audioRetained": latest.map { restored.audioExists(for: $0.id) } ?? false,
            "transcript": saved ?? "",
            "recordCount": restored.records.count
        ]
        var report = result
        report["audioFormat"] = latest.map { restored.audioURL(for: $0.id).pathExtension } ?? ""
        let data = try! JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys])
        FileHandle.standardOutput.write(data + Data("\n".utf8))
        return success ? 0 : 1
    }

    @MainActor
    static func snapshot(to destination: URL) -> Int32 {
        let environment = ProcessInfo.processInfo.environment
        let surface = environment["ECHO_SNAPSHOT_SURFACE"] ?? "main"
        if surface == "overlay" {
            return snapshotOverlay(to: destination, state: environment["ECHO_SNAPSHOT_STATE"])
        }
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.accessory)
        let directory = destination.deletingLastPathComponent().appendingPathComponent("preview-data")
        let archive = RecordingArchive(rootURL: directory.appendingPathComponent("Recordings"))
        if archive.records.isEmpty, environment["ECHO_SNAPSHOT_EMPTY"] != "1",
           let sample = try? SyntheticPCM.make(root: directory), let audio = try? Data(contentsOf: sample) {
            if let url = try? archive.createRecording(), (try? audio.write(to: url)) != nil {
                try? archive.mark(url, state: .failed, message: "网络连接中断。原录音已保留，连接恢复后可以重试。")
            }
            if let url = try? archive.createRecording(), (try? audio.write(to: url)) != nil {
                try? archive.saveTranscript("先把今天讨论的需求整理成三条。", for: url)
            }
            if let url = try? archive.createRecording(), (try? audio.write(to: url)) != nil {
                let longText = String(repeating: "这段文字用于检查长记录换行和按钮是否对齐。", count: 4)
                let longWord = String(repeating: "RechoTranscript", count: 7)
                try? archive.saveTranscript("\(longText)\n\(longWord) 👨‍👩‍👧‍👦", for: url)
            }
        }
        let history = TranscriptionHistory(fileURL: directory.appendingPathComponent("history.json"))
        let model = AppModel(history: history, archive: archive)
        defer { model.cleanup() }
        NSApp.finishLaunching()
        let dark = ProcessInfo.processInfo.environment["ECHO_SNAPSHOT_DARK"] == "1"
        let appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        NSApp.appearance = appearance
        let controller: HostingWindowController?
        var statusMenu: StatusMenuController?
        defer { statusMenu?.shutdown() }
        switch surface {
        case "menu-bar":
            let menu = StatusMenuController(model: model, windows: WindowCoordinator(model: model))
            RunLoop.main.run(until: Date().addingTimeInterval(0.1))
            menu.togglePanel()
            switch environment["ECHO_SNAPSHOT_STATE"] {
            case "recording": menu.update(for: .recording)
            case "transcribing": menu.update(for: .transcribing)
            case "success": menu.update(for: .finished(.copied(.automaticPasteOff)))
            default: break
            }
            statusMenu = menu
            controller = nil
        case "ripple":
            controller = HostingWindowController(title: "Recho · 合成水波检查", size: NSSize(width: 1200, height: 640),
                rootView: TopRipplePreview(dark: dark)) {}
        case "settings":
            let tab = NativeSettingsView.Tab(rawValue: environment["ECHO_SNAPSHOT_STATE"] ?? "") ?? .general
            controller = HostingWindowController(title: "设置", size: WindowCoordinator.settingsContentSize,
                minSize: NSSize(width: 430, height: 285),
                rootView: NativeSettingsView(model: model, initialTab: tab)) {}
        case "onboarding":
            controller = HostingWindowController(title: "设置 Recho", size: NSSize(width: 640, height: 520),
                rootView: OnboardingView(model: model, onFinish: {})) {}
        default:
            let compact = ProcessInfo.processInfo.environment["ECHO_SNAPSHOT_COMPACT"] == "1"
            controller = HostingWindowController(title: "Recho",
                size: compact ? NSSize(width: 480, height: 340) : WindowCoordinator.recordsContentSize,
                minSize: NSSize(width: 480, height: 340), unifiedSurface: true,
                rootView: EchoView(model: model)) {}
        }
        guard let window = controller?.window ?? statusMenu?.visiblePanel else { return 1 }
        window.appearance = appearance
        controller?.present()
        RunLoop.main.run(until: Date().addingTimeInterval(1))
        if #available(macOS 14.4, *) {
            var finished = false
            var result: CGImage?
            // The current-process API is explicitly limited to our windows and requires no screen permission.
            SCShareableContent.getCurrentProcessShareableContent { content, error in
                DispatchQueue.main.async {
                    guard error == nil, let ownWindow = content?.windows.first(where: { $0.windowID == CGWindowID(window.windowNumber) }) else {
                        finished = true; return
                    }
                    let filter = SCContentFilter(desktopIndependentWindow: ownWindow)
                    let config = SCStreamConfiguration()
                    config.width = Int(window.frame.width * 2)
                    config.height = Int(window.frame.height * 2)
                    config.showsCursor = false
                    config.ignoreShadowsSingleWindow = true
                    SCScreenshotManager.captureImage(contentFilter: filter, configuration: config) { image, _ in
                        DispatchQueue.main.async { result = image; finished = true }
                    }
                }
            }
            let deadline = Date().addingTimeInterval(10)
            while !finished && Date() < deadline {
                RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.05))
            }
            window.orderOut(nil)
            guard let result, let png = NSBitmapImageRep(cgImage: result).representation(using: .png, properties: [:]) else { return 1 }
            do { try png.write(to: destination); return 0 } catch { return 1 }
        }
        guard let view = window.contentView?.superview else { return 1 }
        view.layoutSubtreeIfNeeded()
        guard let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return 1 }
        view.cacheDisplay(in: view.bounds, to: bitmap)
        window.orderOut(nil)
        guard let png = bitmap.representation(using: .png, properties: [:]) else { return 1 }
        do { try png.write(to: destination); return 0 } catch { return 1 }
    }

    @MainActor
    private static func snapshotOverlay(to destination: URL, state mode: String?) -> Int32 {
        let state: DictationOverlayState
        let detail: String?
        let interrupted = mode == "interrupted"
        switch mode {
        case "idle":
            state = .ready
            detail = nil
        case "interrupted":
            state = .message(label: "已保存 · 按 ⌘V 粘贴", kind: .info)
            detail = "录音设备或采集异常 · 已保存 · 按 ⌘V 粘贴"
        default:
            state = .recording(elapsed: 12, level: 0.6)
            detail = nil
        }
        let renderer = ImageRenderer(content:
            TopDictationContent(state: state, detail: detail, interrupted: interrupted, actions: .preview)
                .frame(width: SubtitleMetrics.preferredWidth(state: state, detail: detail))
        )
        renderer.scale = 2
        guard let image = renderer.cgImage,
              let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else {
            return 1
        }
        do { try png.write(to: destination); return 0 }
        catch { return 1 }
    }
}
