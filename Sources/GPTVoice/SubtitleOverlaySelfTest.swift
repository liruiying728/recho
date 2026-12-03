import AppKit
import QuartzCore
import ScreenCaptureKit

/// Tests production subtitle windows on an owned synthetic background.
/// Only application-local mouse events and current-process screenshots are used.
@MainActor
enum SubtitleOverlaySelfTest {
    static func run(root: URL) async -> Int32 {
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.accessory)
        var passed: [String] = []
        var diagnostics: [String: Any] = [:]
        let suite = "recho.subtitle-check.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        let clipboard = NSPasteboard.withUniqueName()
        let preferences = AppPreferences(defaults: defaults)
        preferences.automaticPaste = false
        preferences.manualPasteHelpDismissed = true
        preferences.soundCues = false
        let model = AppModel(preferences: preferences, pasteboard: clipboard,
            history: TranscriptionHistory(fileURL: root.appendingPathComponent("history.json")),
            archive: RecordingArchive(rootURL: root.appendingPathComponent("Recordings"))) { _ in
                "Synthetic subtitle check"
            }
        var stopped = 0
        var cancelled = 0
        let overrides = DictationOverlayActions(stop: { stopped += 1 }, cancel: {}, dismiss: {},
                                               discard: { cancelled += 1 })
        let controller = DictationPanelController(model: model,
            timing: OverlayTiming(entrance: 0.02, exit: 0.04, reducedFade: 0.02),
            reduceMotion: { true }, actionsOverride: overrides)
        let underlay = UnderlayWindow()
        let background = UnderlayView()
        underlay.contentView = background
        defer {
            controller.shutdown()
            underlay.close()
            model.cleanup()
            clipboard.releaseGlobally()
            defaults.removePersistentDomain(forName: suite)
        }
        do {
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            guard let screen = NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) }) ?? NSScreen.main else {
                throw CheckError("No screen is available")
            }
            underlay.setFrame(screen.visibleFrame, display: true)
            NSApp.activate(ignoringOtherApps: true)
            underlay.makeKeyAndOrderFront(nil)
            underlay.makeFirstResponder(background)
            try await pause(0.15)
            try expect(!controller.isVisible && controller.actionWindows.allSatisfy { !$0.isVisible },
                       "Standby displayed a top recording control")
            passed.append("standby_has_no_top_recording_control")
            controller.update(for: .recording)
            try await waitUntil { controller.actionFrames.count == 2 && controller.actionWindows.filter(\.isVisible).count == 2 }
            NSApp.updateWindows()
            CATransaction.flush()
            try await pause(0.15)
            let display = controller.displayWindow
            let frames = controller.actionFrames
            let actionWindows = controller.actionWindows
            try expect(display.frame.width < 340 && display.frame.height < 96,
                       "Normal recording still has a large card-sized window")
            try expect(display.frame.width > 180 && display.frame.height >= 36,
                       "Subtitle geometry is unexpectedly collapsed")
            try expect(display.ignoresMouseEvents && !display.hasShadow,
                       "The display scrim can intercept clicks or has a card shadow")
            try expect(!display.canBecomeKey && !display.canBecomeMain,
                       "Subtitle display can steal keyboard focus")
            passed.append("recording_is_compact_and_display_is_mouse_transparent")

            try expect(Set(frames.keys) == Set([.discard, .stop]), "Recording does not expose exactly cancel and stop")
            guard let cancel = frames[.discard], let stop = frames[.stop] else { throw CheckError("Recording action frames are missing") }
            diagnostics = windowDiagnostics(controller: controller, underlay: underlay, cancel: cancel, stop: stop)
            for rect in [cancel, stop] {
                try expect((31.5...36.5).contains(rect.width) && (31.5...36.5).contains(rect.height),
                           "A recording button is too small or exceeds the proposed hit area")
                try expect(display.frame.insetBy(dx: -0.5, dy: -0.5).contains(rect),
                           "A recording action is outside the visible subtitle")
            }
            try expect(!cancel.intersects(stop) && abs(stop.minX - cancel.maxX) >= 7.5,
                       "Recording button hit areas overlap or lack separation")
            try expect(cancel.midX < display.frame.midX && stop.midX > display.frame.midX
                       && abs((cancel.midX + stop.midX) / 2 - display.frame.midX) < 0.5,
                       "Recording controls are not symmetric around the centred timer")
            for window in actionWindows {
                try expect(!window.ignoresMouseEvents && !window.canBecomeKey && !window.canBecomeMain,
                           "An action window cannot receive clicks or can steal focus")
            }
            passed.append("two_recording_actions_have_separated_accessible_hit_areas")
            let cancelWindow = try actionWindow(containing: cancel, in: actionWindows)
            let stopWindow = try actionWindow(containing: stop, in: actionWindows)
            if #available(macOS 14.4, *) {
                let cancelImage = try await capture(window: cancelWindow, scale: screen.backingScaleFactor)
                let stopImage = try await capture(window: stopWindow, scale: screen.backingScaleFactor)
                try save(cancelImage, to: root.appendingPathComponent("cancel-window.png"))
                try save(stopImage, to: root.appendingPathComponent("stop-window.png"))
                let cancelPixels = pixelSummary(cancelImage)
                let stopPixels = pixelSummary(stopImage)
                diagnostics["cancelPixels"] = cancelPixels
                diagnostics["stopPixels"] = stopPixels
                try expect((cancelPixels["brightPixels"] as? Int ?? 0) > 4
                           && (stopPixels["brightPixels"] as? Int ?? 0) > 4,
                           "Button windows have a hit surface but their visible white glyphs were not rendered")
            }
            diagnostics.merge(windowDiagnostics(controller: controller, underlay: underlay,
                                                 cancel: cancel, stop: stop), uniquingKeysWith: { _, latest in latest })

            let transparentPoints = [
                NSPoint(x: display.frame.minX + 8, y: display.frame.midY),
                NSPoint(x: display.frame.midX, y: display.frame.midY),
                NSPoint(x: (cancel.maxX + stop.minX) / 2, y: cancel.midY)
            ]
            for point in transparentPoints {
                try expect(hitWindow(at: point) == underlay.windowNumber,
                           "Subtitle text, scrim, or action gap blocks the underlying window")
            }
            try expect(hitWindow(at: NSPoint(x: stop.midX, y: stop.midY)) == stopWindow.windowNumber,
                       "Stop hit area does not reach its action window")
            try expect(hitWindow(at: NSPoint(x: cancel.midX, y: cancel.midY)) == cancelWindow.windowNumber,
                       "Cancel hit area does not reach its action window")
            var paddingHits: [String: Int] = [:]
            for (name, rect, window) in [("cancel", cancel, cancelWindow), ("stop", stop, stopWindow)] {
                let inset = rect.insetBy(dx: 2, dy: 2)
                let points = [NSPoint(x: inset.minX, y: inset.minY), NSPoint(x: inset.maxX, y: inset.minY),
                              NSPoint(x: inset.minX, y: inset.maxY), NSPoint(x: inset.maxX, y: inset.maxY),
                              NSPoint(x: inset.midX, y: inset.minY), NSPoint(x: inset.midX, y: inset.maxY),
                              NSPoint(x: inset.minX, y: inset.midY), NSPoint(x: inset.maxX, y: inset.midY)]
                for (index, point) in points.enumerated() {
                    let hit = hitWindow(at: point)
                    paddingHits["\(name)-\(index)"] = hit
                    diagnostics["paddingHits"] = paddingHits
                    try expect(hit == window.windowNumber,
                               "\(name) button padding does not provide its full advertised click area at point \(index)")
                }
            }
            passed.append("window_server_routes_only_action_rectangles_to_overlay")

            // Screenshot collection may take long enough for another application
            // to activate. Establish the focus precondition immediately before
            // dispatching local clicks, rather than attributing earlier changes
            // to the controls under test.
            NSApp.activate(ignoringOtherApps: true)
            underlay.makeKeyAndOrderFront(nil)
            underlay.makeFirstResponder(background)
            try await waitUntil { underlay.isKeyWindow && underlay.firstResponder === background }
            try await postLocalClick(to: stopWindow)
            try expect(stopped == 1 && cancelled == 0, "Stop did not invoke exactly its own callback once")
            try await postLocalClick(to: cancelWindow)
            try expect(stopped == 1 && cancelled == 1, "Cancel did not invoke exactly its own callback once")
            diagnostics["keyWindowAfterClicks"] = NSApp.keyWindow?.windowNumber ?? -1
            diagnostics["expectedKeyWindow"] = underlay.windowNumber
            diagnostics["appActiveAfterClicks"] = NSApp.isActive
            try expect(underlay.isKeyWindow && underlay.firstResponder === background,
                       "Overlay action stole the input window's keyboard focus")
            passed.append("native_local_clicks_trigger_once_and_preserve_keyboard_focus")

            var previewNames: [String] = []
            if #available(macOS 14.4, *) {
                for mode in UnderlayView.Mode.allCases {
                    background.mode = mode
                    background.needsDisplay = true
                    background.displayIfNeeded()
                    try await pause(0.08)
                    let image = try await composite(underlay: underlay, display: display,
                                                    controls: actionWindows, scale: screen.backingScaleFactor)
                    let name = "subtitle-\(mode.rawValue).png"
                    try save(image, to: root.appendingPathComponent(name))
                    previewNames.append(name)
                }
                passed.append("owned_white_dark_and_busy_background_previews_saved")
            }

            controller.dismiss()
            try await waitUntil { controller.displayedState == .hidden && !controller.isVisible }
            try expect(actionWindows.allSatisfy { !$0.isVisible }, "A hidden subtitle left an invisible click-blocking button window")
            try expect(hitWindow(at: NSPoint(x: stop.midX, y: stop.midY)) == underlay.windowNumber,
                       "Dismissed stop control still blocks the underlying window")
            controller.shutdown()
            controller.update(for: .recording)
            try await pause(0.1)
            try expect(!controller.isVisible && controller.actionWindows.allSatisfy { !$0.isVisible },
                       "Shutdown revived subtitle controls")
            passed.append("dismiss_and_shutdown_remove_all_action_windows")
            report(["ok": true, "count": passed.count, "passed": passed,
                    "diagnostics": diagnostics,
                    "previews": previewNames, "microphoneCapture": false, "desktopCapture": false,
                    "globalMouseEvents": false, "networkRequests": false])
            return 0
        } catch {
            report(["ok": false, "passed": passed, "error": error.localizedDescription,
                    "diagnostics": diagnostics,
                    "microphoneCapture": false, "desktopCapture": false, "globalMouseEvents": false,
                    "networkRequests": false])
            return 1
        }
    }

    private static func hitWindow(at point: NSPoint) -> Int {
        NSWindow.windowNumber(at: point, belowWindowWithWindowNumber: 0)
    }

    private static func windowDiagnostics(controller: DictationPanelController, underlay: NSWindow,
                                          cancel: NSRect, stop: NSRect) -> [String: Any] {
        func snapshot(_ window: NSWindow) -> [String: Any] {
            ["number": window.windowNumber, "frame": NSStringFromRect(window.frame),
             "level": window.level.rawValue, "alpha": window.alphaValue,
             "visible": window.isVisible, "ignoresMouseEvents": window.ignoresMouseEvents,
             "parent": window.parent?.windowNumber ?? -1,
             "contentBounds": NSStringFromRect(window.contentView?.bounds ?? .zero),
             "contentAlpha": window.contentView?.alphaValue ?? 0,
             "layerScale": window.contentView?.layer?.contentsScale ?? 0,
             "canBecomeKey": window.canBecomeKey, "canBecomeMain": window.canBecomeMain]
        }
        let primaryTop = NSScreen.screens.first?.frame.maxY ?? 0
        let stopPoint = NSPoint(x: stop.midX, y: stop.midY)
        let cancelPoint = NSPoint(x: cancel.midX, y: cancel.midY)
        let invertedStop = NSPoint(x: stopPoint.x, y: primaryTop - stopPoint.y)
        let invertedCancel = NSPoint(x: cancelPoint.x, y: primaryTop - cancelPoint.y)
        return ["display": snapshot(controller.displayWindow),
                "underlay": snapshot(underlay),
                "actions": controller.actionWindows.map(snapshot),
                "actionFrames": Dictionary(uniqueKeysWithValues: controller.actionFrames.map {
                    ($0.key.rawValue, NSStringFromRect($0.value))
                }),
                "stopPoint": NSStringFromPoint(stopPoint),
                "cancelPoint": NSStringFromPoint(cancelPoint),
                "rawStopHit": hitWindow(at: stopPoint), "rawCancelHit": hitWindow(at: cancelPoint),
                "invertedStopHit": hitWindow(at: invertedStop), "invertedCancelHit": hitWindow(at: invertedCancel)]
    }

    private static func pixelSummary(_ image: CGImage) -> [String: Any] {
        guard let context = CGContext(data: nil, width: image.width, height: image.height,
                bitsPerComponent: 8, bytesPerRow: image.width * 4,
                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue), let pixels = context.data else {
            return ["error": "pixel-normalization-failed"]
        }
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        let data = pixels.assumingMemoryBound(to: UInt8.self)
        let count = image.width * image.height
        let visible = (0..<count).filter { data[$0 * 4 + 3] > 0 }.count
        let bright = (0..<count).filter {
            data[$0 * 4] > 180 && data[$0 * 4 + 1] > 180 && data[$0 * 4 + 2] > 180 && data[$0 * 4 + 3] > 180
        }.count
        let centre = ((image.height / 2) * image.width + image.width / 2) * 4
        return ["width": image.width, "height": image.height, "nonzeroAlphaPixels": visible, "brightPixels": bright,
                "centreRGBA": (0..<4).map { Int(data[centre + $0]) }]
    }

    private static func actionWindow(containing rect: NSRect, in windows: [NSWindow]) throws -> NSWindow {
        guard let window = windows.first(where: { $0.frame.contains(NSPoint(x: rect.midX, y: rect.midY)) }) else {
            throw CheckError("No action window matches the published button frame")
        }
        return window
    }

    /// These events remain in this NSApplication queue and do not move the hardware pointer.
    private static func postLocalClick(to window: NSWindow) async throws {
        guard NSApp.windows.contains(where: { $0 === window }), window.isVisible else {
            throw CheckError("Refusing to dispatch an event outside this test application's windows")
        }
        let point = NSPoint(x: window.frame.width / 2, y: window.frame.height / 2)
        let timestamp = ProcessInfo.processInfo.systemUptime
        guard let down = NSEvent.mouseEvent(with: .leftMouseDown, location: point, modifierFlags: [],
            timestamp: timestamp, windowNumber: window.windowNumber, context: nil, eventNumber: 401,
            clickCount: 1, pressure: 1),
              let up = NSEvent.mouseEvent(with: .leftMouseUp, location: point, modifierFlags: [],
            timestamp: timestamp + 0.02, windowNumber: window.windowNumber, context: nil, eventNumber: 402,
            clickCount: 1, pressure: 0) else { throw CheckError("Could not create application-local mouse events") }
        NSApp.postEvent(down, atStart: false)
        NSApp.postEvent(up, atStart: false)
        try await pause(0.15)
    }

    @available(macOS 14.4, *)
    private static func capture(window: NSWindow, scale: CGFloat) async throws -> CGImage {
        let number = CGWindowID(window.windowNumber)
        let content: SCShareableContent = try await withCheckedThrowingContinuation { continuation in
            SCShareableContent.getCurrentProcessShareableContent { content, error in
                if let error { continuation.resume(throwing: error) }
                else if let content { continuation.resume(returning: content) }
                else { continuation.resume(throwing: CheckError("Current-process capture returned no content")) }
            }
        }
        guard let own = content.windows.first(where: { $0.windowID == number }) else {
            throw CheckError("Own subtitle test window not listed for capture")
        }
        let config = SCStreamConfiguration()
        config.width = max(1, Int(window.frame.width * scale))
        config.height = max(1, Int(window.frame.height * scale))
        config.showsCursor = false
        config.ignoreShadowsSingleWindow = true
        return try await withCheckedThrowingContinuation { continuation in
            SCScreenshotManager.captureImage(contentFilter: SCContentFilter(desktopIndependentWindow: own),
                                            configuration: config) { image, error in
                if let error { continuation.resume(throwing: error) }
                else if let image { continuation.resume(returning: image) }
                else { continuation.resume(throwing: CheckError("Own subtitle window capture returned no image")) }
            }
        }
    }

    @available(macOS 14.4, *)
    private static func composite(underlay: NSWindow, display: NSWindow,
                                  controls: [NSWindow], scale: CGFloat) async throws -> CGImage {
        let background = try await capture(window: underlay, scale: scale)
        let crop = CGRect(x: (display.frame.minX - underlay.frame.minX) * scale,
                          y: (underlay.frame.maxY - display.frame.maxY) * scale,
                          width: display.frame.width * scale, height: display.frame.height * scale)
        guard let base = background.cropping(to: crop),
              let context = CGContext(data: nil, width: base.width, height: base.height, bitsPerComponent: 8,
                bytesPerRow: base.width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            throw CheckError("Could not create a synthetic subtitle preview")
        }
        let target = CGRect(x: 0, y: 0, width: base.width, height: base.height)
        context.draw(base, in: target)
        context.draw(try await capture(window: display, scale: scale), in: target)
        for window in controls where window.isVisible {
            let rect = CGRect(x: (window.frame.minX - display.frame.minX) * scale,
                              y: (window.frame.minY - display.frame.minY) * scale,
                              width: window.frame.width * scale, height: window.frame.height * scale)
            context.draw(try await capture(window: window, scale: scale), in: rect)
        }
        guard let image = context.makeImage() else { throw CheckError("Synthetic preview image could not be finalized") }
        return image
    }

    private static func save(_ image: CGImage, to destination: URL) throws {
        guard let data = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else {
            throw CheckError("Synthetic subtitle PNG could not be encoded")
        }
        try data.write(to: destination)
    }
    private static func pause(_ seconds: TimeInterval) async throws {
        try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
    }
    private static func waitUntil(_ condition: () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(3)
        while !condition() && Date() < deadline { try await pause(0.01) }
        try expect(condition(), "Subtitle overlay did not settle before the deadline")
    }
    private static func expect(_ condition: Bool, _ message: String) throws {
        if !condition { throw CheckError(message) }
    }
    private static func report(_ value: [String: Any]) {
        if let data = try? JSONSerialization.data(withJSONObject: value, options: [.prettyPrinted, .sortedKeys]) {
            FileHandle.standardOutput.write(data + Data("\n".utf8))
        }
    }
    private struct CheckError: LocalizedError {
        let errorDescription: String?
        init(_ message: String) { errorDescription = message }
    }

    private final class UnderlayWindow: NSWindow {
        init() {
            super.init(contentRect: .zero, styleMask: [.borderless], backing: .buffered, defer: false)
            isReleasedWhenClosed = false
            level = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 1)
            backgroundColor = .white
            title = "Recho 字幕交互检查 · 合成背景"
        }
        override var canBecomeKey: Bool { true }
        override var canBecomeMain: Bool { true }
    }
    private final class UnderlayView: NSView {
        enum Mode: String, CaseIterable { case white, dark, busy }
        var mode = Mode.white
        override var acceptsFirstResponder: Bool { true }
        override var isOpaque: Bool { true }
        override func draw(_ dirtyRect: NSRect) {
            switch mode {
            case .white: NSColor.white.setFill(); bounds.fill()
            case .dark: NSColor(calibratedWhite: 0.06, alpha: 1).setFill(); bounds.fill()
            case .busy:
                NSColor.white.setFill(); bounds.fill()
                NSColor.black.setFill()
                for y in stride(from: 0, to: Int(bounds.height), by: 12) {
                    for x in stride(from: 0, to: Int(bounds.width), by: 12) where (x / 12 + y / 12) % 2 == 0 {
                        NSRect(x: x, y: y, width: 12, height: 12).fill()
                    }
                }
            }
        }
    }
}
