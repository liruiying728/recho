import AppKit

/// Verifies real window/menu integration using a private store and clipboard. Never starts recording.
enum NativeWindowChecks {
    @MainActor static func run(root: URL) -> Int32 {
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.accessory)
        NSApp.finishLaunching()
        let clipboard = NSPasteboard.withUniqueName()
        let model = AppModel(pasteboard: clipboard, history: TranscriptionHistory(fileURL: root.appendingPathComponent("history.json")),
                             archive: RecordingArchive(rootURL: root.appendingPathComponent("Recordings")))
        let windows = WindowCoordinator(model: model)
        let status = StatusMenuController(model: model, windows: windows)
        let overlay = DictationPanelController(model: model)
        NSApp.mainMenu = MainMenuBuilder.make(windows: windows)
        defer {
            status.shutdown()
            overlay.shutdown()
            for window in NSApp.windows where window.isVisible { window.close() }
            model.cleanup()
            clipboard.releaseGlobally()
        }
        var passed: [String] = []
        func expect(_ condition: @autoclosure () -> Bool, _ message: String) throws {
            guard condition() else { throw NSError(domain: "NativeWindowCheck", code: 1, userInfo: [NSLocalizedDescriptionKey: message]) }
        }
        func waitForWindowFocus(_ window: NSWindow) {
            let deadline = Date().addingTimeInterval(1)
            while (!window.isKeyWindow || !NSApp.isActive) && Date() < deadline {
                dispatchEvents(until: Date().addingTimeInterval(0.05))
            }
        }
        func focusDescription(of window: NSWindow) -> String {
            let frontmost = NSWorkspace.shared.frontmostApplication
            return "panel visible: \(status.visiblePanel != nil), target key: \(window.isKeyWindow), app active: \(NSApp.isActive), frontmost: \(frontmost?.bundleIdentifier ?? "unknown") (\(frontmost?.processIdentifier ?? -1)), Recho PID: \(ProcessInfo.processInfo.processIdentifier), key window: \(NSApp.keyWindow?.title ?? "none")"
        }
        do {
            try expect(status.visiblePanel == nil && !overlay.isVisible, "startup displayed an unsolicited panel")
            RunLoop.main.run(until: Date().addingTimeInterval(0.5))
            let activeBefore = NSWorkspace.shared.frontmostApplication
            let rechoPID = ProcessInfo.processInfo.processIdentifier
            try expect(activeBefore != nil && activeBefore?.processIdentifier != rechoPID, "no other foreground app was available to verify focus")
            guard let statusButton = status.statusButton, let statusAction = statusButton.action else {
                throw NSError(domain: "NativeWindowCheck", code: 1, userInfo: [NSLocalizedDescriptionKey: "status item button missing"])
            }
            try expect(NSApp.sendAction(statusAction, to: statusButton.target, from: statusButton), "status item action could not be dispatched")
            RunLoop.main.run(until: Date().addingTimeInterval(0.2))
            try expect(status.visiblePanel != nil, "custom recording panel did not open")
            let activeAfter = NSWorkspace.shared.frontmostApplication
            try expect(activeAfter?.processIdentifier == activeBefore?.processIdentifier,
                       "opening the status panel changed the foreground app from \(activeBefore?.bundleIdentifier ?? "unknown") to \(activeAfter?.bundleIdentifier ?? "unknown")")
            try expect(!NSApp.windows.contains { $0.title == "Recho" && $0.isVisible }, "opening the status panel opened history")
            guard let anchoredPanel = status.visiblePanel else {
                throw NSError(domain: "NativeWindowCheck", code: 1, userInfo: [NSLocalizedDescriptionKey: "status panel missing"])
            }
            try expect(!anchoredPanel.canBecomeKey && !anchoredPanel.isKeyWindow,
                       "opening the status panel with the mouse accepted keyboard focus")
            let topEdge = anchoredPanel.frame.maxY
            status.update(for: .recording)
            try expect(status.displayedState == .recording && status.visiblePanel === anchoredPanel,
                       "recording did not reuse the visible panel")
            try expect(abs(anchoredPanel.frame.maxY - topEdge) < 0.5,
                       "recording changed the vertical anchor from \(topEdge) to \(anchoredPanel.frame.maxY)")
            try expect(statusButton.image === RechoSymbol.recordingMenuBarImage, "recording missed the dot")
            status.update(for: .transcribing)
            try expect(status.displayedState == .working("正在转录…", cancellable: true)
                       && status.visiblePanel === anchoredPanel && abs(anchoredPanel.frame.maxY - topEdge) < 0.5
                       && statusButton.image === RechoSymbol.workingMenuBarImage, "transcription changed the panel or missed the arc")
            status.update(for: .finished(.copied(.automaticPasteOff)))
            try expect(status.displayedState == .result("转录成功，按 ⌘V 粘贴")
                       && status.visiblePanel === anchoredPanel && abs(anchoredPanel.frame.maxY - topEdge) < 0.5
                       && statusButton.image === RechoSymbol.menuBarImage, "completion did not use the same anchored panel")
            try expect(PasteOutcome.pasted(appName: nil).statusPanelMessage == "转录成功，已粘贴"
                       && PasteOutcome.preservedNewerClipboard.statusPanelMessage == "转录成功，可从记录复制",
                       "completion copy does not match clipboard behavior")
            status.togglePanel()
            try expect(status.visiblePanel == nil && status.displayedState == .ready,
                       "closing the result did not reset the panel")
            passed.append("recording_transcription_and_result_share_a_nonactivating_menu_anchor")

            try expect(NSApp.activationPolicy() == .accessory, "quiet launch should not occupy the Dock")
            try expect(NSApp.sendAction(statusAction, to: statusButton.target, from: statusButton), "status item action could not be dispatched")
            RunLoop.main.run(until: Date().addingTimeInterval(0.15))
            guard let readyPanel = status.visiblePanel else {
                throw NSError(domain: "NativeWindowCheck", code: 1, userInfo: [NSLocalizedDescriptionKey: "status panel did not reopen"])
            }
            guard let readyRecordsButton = findButton("打开主窗口", in: readyPanel.contentView) else {
                throw NSError(domain: "NativeWindowCheck", code: 1, userInfo: [NSLocalizedDescriptionKey: "the status panel's window button is missing"])
            }
            readyRecordsButton.performClick(nil)
            RunLoop.main.run(until: Date().addingTimeInterval(0.25))
            guard let main = NSApp.windows.first(where: { $0.title == "Recho" && $0.isVisible }) else {
                throw NSError(domain: "NativeWindowCheck", code: 1, userInfo: [NSLocalizedDescriptionKey: "main window missing"])
            }
            waitForWindowFocus(main)
            try expect(status.visiblePanel == nil && main.isKeyWindow
                       && NSWorkspace.shared.frontmostApplication?.processIdentifier == rechoPID,
                       "opening records from a background Recho did not focus its main window (\(focusDescription(of: main)))")
            passed.append("status_panel_records_action_activates_a_background_recho")
            try expect(main.titlebarAppearsTransparent && main.titlebarSeparatorStyle == .none
                       && main.styleMask.contains(.fullSizeContentView), "records header breaks the window material")
            try expect(main.frame.size == NSSize(width: 800, height: 600), "default records window is not 800 × 600")
            try expect(NSApp.activationPolicy() == .regular, "opening the main window did not enable the Dock icon")
            try expect(main.toolbar?.items.isEmpty != false, "obsolete records toolbar remains")
            let fileMenu = NSApp.mainMenu?.items.compactMap(\.submenu).first { $0.title == "文件" }
            try expect(fileMenu?.items.contains { $0.action == #selector(WindowCoordinator.importAudio) } == true,
                       "audio import is missing from the File menu")
            passed.append("native_800_by_600_records_window_and_file_import")
            windows.showMain()
            try expect(NSApp.windows.filter { $0.title == "Recho" && $0.isVisible }.count == 1, "duplicate main window")
            main.miniaturize(nil)
            RunLoop.main.run(until: Date().addingTimeInterval(0.45))
            try expect(main.isMiniaturized && NSApp.activationPolicy() == .regular, "minimizing removed the Dock icon")
            try expect(windows.reopenMainIfAvailable(), "Dock reopen did not find the minimized window")
            RunLoop.main.run(until: Date().addingTimeInterval(0.45))
            try expect(!main.isMiniaturized && main.isVisible, "Dock reopen did not restore the same window")
            passed.append("main_window_is_reused")

            guard let settings = NSApp.mainMenu?.items.first?.submenu?.items.first(where: { $0.keyEquivalent == "," }) else {
                throw NSError(domain: "NativeWindowCheck", code: 1, userInfo: [NSLocalizedDescriptionKey: "settings menu shortcut missing"])
            }
            try expect(settings.action != nil && NSApp.sendAction(settings.action!, to: settings.target, from: settings), "settings menu action failed")
            RunLoop.main.run(until: Date().addingTimeInterval(0.5))
            let settingsWindow = NSApp.windows.first { $0.title == "设置" && $0.isVisible }
            try expect(settingsWindow != nil && settingsWindow !== main && main.isVisible, "settings replaced the records window")
            let settingsSize = settingsWindow?.frame.size ?? .zero
            try expect(settingsSize.width == 460 && (332...350).contains(settingsSize.height),
                       "default settings window is not approximately 460 × 340: \(settingsSize)")
            passed.append("command_comma_opens_independent_settings")
            windows.showSettings()
            try expect(NSApp.windows.filter { $0.title == "设置" && $0.isVisible }.count == 1, "duplicate settings window")
            settingsWindow?.close()
            try expect(main.isVisible && model.canStart, "closing settings affected dictation")
            passed.append("settings_reuse_and_close_preserve_main_and_recording_state")
            windows.showSettings()
            RunLoop.main.run(until: Date().addingTimeInterval(0.2))
            try expect(NSApp.windows.contains { $0.title == "设置" && $0.isVisible }, "settings could not reopen after close")
            let panel = DictationPanel()
            try expect(!panel.canBecomeKey && !panel.canBecomeMain, "recording panel can steal keyboard focus")
            try expect(model.archive.records.isEmpty && model.phase == .idle, "UI navigation created recording or changed task state")
            passed.append("window_reopen_and_nonactivating_panel_preserve_idle_state")

            status.togglePanel()
            RunLoop.main.run(until: Date().addingTimeInterval(0.15))
            guard let recordingPanel = status.visiblePanel else {
                throw NSError(domain: "NativeWindowCheck", code: 1, userInfo: [NSLocalizedDescriptionKey: "status panel did not reopen"])
            }
            guard let recordsButton = findButton("打开主窗口", in: recordingPanel.contentView) else {
                throw NSError(domain: "NativeWindowCheck", code: 1, userInfo: [NSLocalizedDescriptionKey: "the status panel's window button is missing"])
            }
            recordsButton.performClick(nil)
            RunLoop.main.run(until: Date().addingTimeInterval(0.25))
            try expect(status.visiblePanel == nil, "the status panel's window icon did not dismiss the panel")
            waitForWindowFocus(main)
            try expect(main.isKeyWindow, "the status panel's window icon did not focus the records window (\(focusDescription(of: main)))")
            passed.append("status_panel_icon_opens_history_with_one_press")

            status.togglePanel(allowKeyboardFocus: true)
            try expect(status.visiblePanel?.canBecomeKey == true && status.visiblePanel?.isKeyWindow == true,
                       "opening the status panel from the keyboard did not focus it")
            status.togglePanel()
            try expect(status.visiblePanel == nil, "closing the keyboard-focused status panel left it visible")
            main.makeKey()
            passed.append("keyboard_opening_can_focus_the_status_panel")

            let sample = try SyntheticPCM.make(root: root)
            let audio = try model.archive.createRecording()
            try Data(contentsOf: sample).write(to: audio)
            let transcript = "完整原文\n第二行 👨‍👩‍👧‍👦\n第三行\n第四行\n第五行"
            try model.archive.saveTranscript(transcript, for: audio)
            RunLoop.main.run(until: Date().addingTimeInterval(0.25))
            let content = main.contentView!.bounds
            click(in: main, at: NSPoint(x: content.maxX - 113, y: content.maxY - 107))
            try expect(clipboard.string(forType: .string) == transcript, "the row's Copy button did not copy the full transcript")
            passed.append("record_row_copies_full_text_to_private_clipboard")

            if let view = main.contentView {
                try saveView(view, to: root.appendingPathComponent("collapsed.png"))
                click(in: main, at: NSPoint(x: 52, y: content.maxY - 136))
                try saveView(view, to: root.appendingPathComponent("expanded.png"))
            }

            click(in: main, at: NSPoint(x: content.maxX - 116, y: content.maxY - 56))
            guard let dialog = main.sheets.first ?? NSApp.modalWindow,
                  let cancel = findButton("取消", in: dialog.contentView) else {
                throw NSError(domain: "NativeWindowCheck", code: 1,
                              userInfo: [NSLocalizedDescriptionKey: "clear all did not present a confirmation dialog"])
            }
            try expect(FileManager.default.fileExists(atPath: audio.path), "the confirmation opened after deleting the recording")
            cancel.performClick(nil)
            RunLoop.main.run(until: Date().addingTimeInterval(0.3))
            try expect(main.sheets.isEmpty && FileManager.default.fileExists(atPath: audio.path)
                       && model.archive.records.count == 1, "cancelling clear all removed recording data")
            passed.append("clear_all_requires_confirmation_and_cancel_keeps_the_audio")
            main.close()
            try expect(NSApp.activationPolicy() == .accessory && !windows.reopenMainIfAvailable(),
                       "closing the main window did not restore menu-bar-only mode")
            passed.append("closing_main_window_removes_the_dock_icon")
            report(["ok": true, "count": passed.count, "passed": passed,
                    "toolbar": main.toolbar?.items.map { ["label": $0.label, "enabled": $0.isEnabled] } ?? []])
            return 0
        } catch {
            report(["ok": false, "passed": passed, "error": error.localizedDescription]); return 1
        }
    }

    @MainActor private static func findButton(_ title: String, in view: NSView?) -> NSButton? {
        guard let view else { return nil }
        if let button = view as? NSButton, button.title == title || button.accessibilityLabel() == title { return button }
        return view.subviews.lazy.compactMap { findButton(title, in: $0) }.first
    }

    @MainActor private static func saveView(_ view: NSView, to url: URL) throws {
        guard let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
        view.cacheDisplay(in: view.bounds, to: bitmap)
        try bitmap.representation(using: .png, properties: [:])?.write(to: url)
    }

    @MainActor private static func click(in window: NSWindow, at point: NSPoint) {
        let timestamp = ProcessInfo.processInfo.systemUptime
        for (index, type) in [NSEvent.EventType.leftMouseDown, .leftMouseUp].enumerated() {
            if let event = NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                                             timestamp: timestamp + Double(index) * 0.01,
                                             windowNumber: window.windowNumber, context: nil,
                                             eventNumber: index, clickCount: 1, pressure: index == 0 ? 1 : 0) {
                NSApp.postEvent(event, atStart: false)
            }
        }
        dispatchEvents(until: Date().addingTimeInterval(0.25))
    }

    @MainActor private static func dispatchEvents(until deadline: Date) {
        while Date() < deadline,
              let event = NSApp.nextEvent(matching: .any, until: deadline, inMode: .default, dequeue: true) {
            NSApp.sendEvent(event)
        }
    }

    private static func report(_ result: [String: Any]) {
        if let data = try? JSONSerialization.data(withJSONObject: result, options: [.prettyPrinted, .sortedKeys]) {
            FileHandle.standardOutput.write(data + Data("\n".utf8))
        }
    }
}
