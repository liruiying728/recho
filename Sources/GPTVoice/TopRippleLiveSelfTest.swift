import AppKit
import CoreVideo
import MetalKit
import ScreenCaptureKit

/// Captures only this process's synthetic water window. No desktop or microphone capture.
@MainActor
enum TopRippleLiveSelfTest {
    static func run(root: URL) async -> Int32 {
        var passed: [String] = []
        var responseMetrics: [String: Double] = [:]
        let ripple = TopRippleController(allowCapture: false)
        defer { ripple.stop() }
        do {
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            try verifyResponseCurve()
            passed.append("ordinary_input_is_sensitive_monotonic_and_silence_settles")
            responseMetrics = try verifyRenderedResponse()
            passed.append("ordinary_speech_refraction_is_stronger_than_previous_formula")
            passed.append("strong_waves_ease_at_capture_edges_and_bottom_is_transparent")
            passed.append("offscreen_reduced_transparency_has_no_effect")
            try verifyPointerRendering(root: root)
            passed.append("pointer_core_is_transparent_and_feather_is_soft_without_added_color")
            passed.append("pointer_outer_edge_adds_subtle_refraction")
            passed.append("pointer_follows_immediately_and_old_position_refills")
            passed.append("pointer_leave_and_reset_restore_original_water")
            try verifyPointerCoordinates()
            passed.append("pointer_geometry_supports_negative_displays_and_safe_approach_margin")
            try verifyCaptureFreshness()
            passed.append("unchanged_capture_idle_heartbeats_keep_a_current_frame")
            passed.append("silent_capture_timeout_clears_frame_and_idle_cannot_resurrect_it")
            passed.append("new_complete_frame_recovers_but_invalidated_callbacks_stay_cleared")
            guard #available(macOS 14.4, *), let screen = NSScreen.main else { throw CheckError("Native window capture unavailable") }
            ripple.setPreviewImage(makePattern())
            ripple.show(on: screen, level: 0.8, recording: true, reduceMotion: false)
            ripple.diagnosticSetPointer(screenPoint: nil)
            try await Task.sleep(nanoseconds: 500_000_000)
            let window = ripple.diagnosticWindow
            try expect(abs(window.frame.maxY - screen.frame.maxY) < 0.5,
                       "Water surface shifted below the physical screen edge")
            try expect(window.level == .statusBar && window.ignoresMouseEvents && !window.canBecomeKey,
                       "Water surface level, click-through, or focus behavior changed")
            passed.append("physical_top_alignment_and_noninteractive_window")
            let metadata = ripple.diagnosticSnapshot()
            try expect((metadata["layerScale"] as? CGFloat ?? 0) > 0,
                       "Live layer has zero contentsScale")
            let first = try await capture(window: window, scale: screen.backingScaleFactor)
            let firstBytes = bytes(first)
            let visible = stride(from: 3, to: firstBytes.count, by: 4).filter { firstBytes[$0] > 0 }.count
            let tinted = stride(from: 0, to: firstBytes.count, by: 4).filter {
                max(abs(Int(firstBytes[$0]) - Int(firstBytes[$0 + 1])),
                    abs(Int(firstBytes[$0 + 1]) - Int(firstBytes[$0 + 2]))) > 2
            }.count
            try expect((ripple.isSimplified || visible > 1_000) && tinted == 0,
                       "Actual window is unexpectedly transparent or adds a colored line")
            try save(first, to: root.appendingPathComponent("live-water-window.png"))
            passed.append("actual_window_refraction_has_no_added_color")
            try await Task.sleep(nanoseconds: 400_000_000)
            let second = try await capture(window: window, scale: screen.backingScaleFactor)
            let secondBytes = bytes(second)
            if !ripple.isSimplified {
                let loudStrength = difference(firstBytes, secondBytes)
                try expect(loudStrength > 0.05, "Actual window animation is frozen")
                ripple.setLevel(0)
                try await Task.sleep(nanoseconds: 1_500_000_000)
                let quiet = bytes(try await capture(window: window, scale: screen.backingScaleFactor))
                try await Task.sleep(nanoseconds: 400_000_000)
                let settled = bytes(try await capture(window: window, scale: screen.backingScaleFactor))
                let quietStrength = difference(quiet, settled)
                try expect(loudStrength > quietStrength * 3,
                           "Silent water did not become substantially calmer than speaking")
                passed.append("speaking_motion_is_stronger_than_settled_silence")
            }
            passed.append("actual_window_animation_or_system_reduced_motion")
            let renderer = ripple.diagnosticSnapshot()["renderer"] as? [String: Any] ?? [:]
            try expect((renderer["completedDraws"] as? Int ?? 0) > 0 && renderer["gpuError"] == nil,
                       "Live GPU commands did not complete")
            passed.append("live_gpu_commands_complete_without_error")
            if !ripple.isSimplified {
                try await verifyOwnedButtonInteraction(ripple: ripple, screen: screen, root: root)
                passed.append("transparent_pointer_region_exposes_owned_button_and_local_click")
            }
            ripple.show(on: screen, level: 0.8, recording: true, reduceMotion: true)
            ripple.diagnosticSetPointer(screenPoint: nil)
            try await Task.sleep(nanoseconds: 150_000_000)
            let reduced = bytes(try await capture(window: window, scale: screen.backingScaleFactor))
            try expect(stride(from: 3, to: reduced.count, by: 4).allSatisfy { reduced[$0] == 0 },
                       "Reduced motion left a replacement line or water animation")
            passed.append("reduced_motion_has_no_replacement_line")
            ripple.stop()
            try await Task.sleep(nanoseconds: 100_000_000)
            try expect(!window.isVisible && ripple.status == .inactive,
                       "Stopped water window remained visible")
            try expect(ripple.diagnosticPointerSnapshot.current == nil
                       && ripple.diagnosticPointerSnapshot.trails.isEmpty,
                       "Stopping water left an old pointer hole or refill trail")
            ripple.show(on: screen, level: 0.7, recording: true, reduceMotion: false)
            ripple.diagnosticSetPointer(screenPoint: nil)
            try await Task.sleep(nanoseconds: 200_000_000)
            let resumed = bytes(try await capture(window: window, scale: screen.backingScaleFactor))
            try expect(stride(from: 3, to: resumed.count, by: 4).contains { resumed[$0] > 0 },
                       "Restarted water window became transparent")
            passed.append("stop_and_restart_preserve_visible_rendering")
            report(["ok": true, "count": passed.count, "passed": passed,
                    "responseMetrics": responseMetrics,
                    "diagnostics": ripple.diagnosticSnapshot(), "syntheticOnly": true,
                    "desktopCapture": false, "microphoneCapture": false])
            return 0
        } catch {
            report(["ok": false, "passed": passed, "error": error.localizedDescription,
                    "responseMetrics": responseMetrics,
                    "diagnostics": ripple.diagnosticSnapshot()])
            return 1
        }
    }

    private struct CheckError: LocalizedError {
        var errorDescription: String?
        init(_ message: String) { errorDescription = message }
    }
    private static func expect(_ condition: Bool, _ message: String) throws {
        if !condition { throw CheckError(message) }
    }

    private static func verifyResponseCurve() throws {
        let inputs: [Float] = [0.12, 0.2, 0.3, 0.4, 0.5, 0.64]
        let values = inputs.map(RippleMotionResponse.target(for:))
        try expect(zip(values, values.dropFirst()).allSatisfy { $0.0 < $0.1 },
                   "Ordinary speech levels no longer produce increasing response")
        try expect(RippleMotionResponse.target(for: 0) == 0
                   && RippleMotionResponse.target(for: 0.12) == 0
                   && RippleMotionResponse.target(for: .nan) == 0
                   && RippleMotionResponse.target(for: .infinity) == 0
                   && RippleMotionResponse.target(for: 0.8) == 1,
                   "Visual noise gate, invalid input, or saturation changed unexpectedly")
        var response = RippleMotionResponse()
        for frame in 0..<60 { response.advance(inputLevel: 0.4, at: Double(frame) / 30) }
        try expect(response.level > 0.5 && response.level < 0.7,
                   "Normal speaking never reached a useful visual response")
        let phase = response.phase
        for frame in 60..<105 { response.advance(inputLevel: 0, at: Double(frame) / 30) }
        try expect(response.level < 0.01 && response.phase > phase,
                   "Silence did not settle, or phase reset instead of continuing smoothly")
    }

    private static func verifyPointerCoordinates() throws {
        let frame = CGRect(x: -1920, y: 300, width: 1920, height: 140)
        let point = CGPoint(x: -1000, y: 400)
        try expect(TopRippleController.pointerPosition(screenPoint: point, frame: frame) == CGPoint(x: 920, y: 40),
                   "Pointer geometry assumes a primary screen origin or uses the wrong vertical direction")
        let margin = RipplePointerState.featherRadius / 2
        try expect(TopRippleController.pointerPosition(screenPoint: CGPoint(x: frame.maxX + margin, y: frame.midY), frame: frame)
                   == CGPoint(x: frame.width + margin, y: frame.height / 2),
                   "Water cannot begin retreating before the pointer reaches its horizontal edge")
        try expect(TopRippleController.pointerPosition(screenPoint: CGPoint(x: frame.midX, y: frame.maxY + margin), frame: frame)
                   == CGPoint(x: frame.width / 2, y: -margin),
                   "Water cannot begin retreating before the pointer enters from above")
        try expect(TopRippleController.pointerPosition(screenPoint: CGPoint(x: frame.midX, y: frame.minY - margin * 3), frame: frame) == nil
                   && TopRippleController.pointerPosition(screenPoint: CGPoint(x: CGFloat.nan, y: 400), frame: frame) == nil,
                   "Far-away or invalid pointer positions create a spurious protection region")
    }

    /// Tests both the heartbeat state and the actual output-to-renderer path.
    /// The pixel buffer is newly allocated synthetic memory, not screen content.
    private static func verifyCaptureFreshness() throws {
        var freshness = RippleCaptureFreshness()
        freshness.receivedFrame(at: 0)
        freshness.receivedIdle(at: 0.8)
        try expect(!freshness.expire(at: 1.5) && freshness.hasFrame,
                   "An unchanged but responsive capture was mistaken for a frozen stream")
        try expect(freshness.expire(at: 1.9) && !freshness.hasFrame,
                   "A silent capture stall did not expire its old frame")
        freshness.receivedIdle(at: 2)
        try expect(!freshness.hasFrame && !freshness.expire(at: 3.5),
                   "Idle heartbeat resurrected a frame that was already discarded")

        guard let device = MTLCreateSystemDefaultDevice() else { throw CheckError("No Metal device for frame-freshness check") }
        let renderer = try TopRippleRenderer(device: device)
        var buffer: CVPixelBuffer?
        guard CVPixelBufferCreate(kCFAllocatorDefault, 4, 4, kCVPixelFormatType_32BGRA, nil, &buffer) == kCVReturnSuccess,
              let buffer else { throw CheckError("Could not allocate synthetic screen-frame memory") }
        var completeCallbacks = 0
        var failureCallbacks = 0
        let output = TopRippleCaptureOutput(renderer: renderer,
            onFirstFrame: { completeCallbacks += 1 }, onFailure: { failureCallbacks += 1 })
        func hasFrame() -> Bool { renderer.diagnosticSnapshot()["hasScreenFrame"] as? Bool ?? false }
        output.handleFrame(status: .complete, image: buffer, at: 0)
        try expect(hasFrame() && completeCallbacks == 1, "A complete frame did not reach the production renderer")
        output.handleFrame(status: .idle, image: nil, at: 0.8)
        try expect(!output.expireStaleFrame(at: 1.5) && hasFrame(),
                   "Production idle status unnecessarily removed an unchanged current frame")
        try expect(output.expireStaleFrame(at: 1.9) && !hasFrame(),
                   "Production capture timeout left old pixels in the renderer")
        output.handleFrame(status: .idle, image: nil, at: 2)
        try expect(!hasFrame(), "Idle status repopulated a stale renderer frame")
        output.handleFrame(status: .complete, image: buffer, at: 2.1)
        try expect(hasFrame() && completeCallbacks == 2,
                   "A fresh complete frame did not restore rendering and notify recovery")
        output.invalidate()
        output.handleFrame(status: .complete, image: buffer, at: 3)
        output.handleFrame(status: .idle, image: nil, at: 3.1)
        try expect(!hasFrame() && completeCallbacks == 2 && failureCallbacks == 0
                   && !output.expireStaleFrame(at: 4.5),
                   "An invalidated capture callback revived old pixels or notified a false recovery")
    }

    /// A synthetic checker lets us distinguish a real alpha hole from merely
    /// sampling an unwarped captured image. No desktop pixels are involved.
    private static func verifyPointerRendering(root: URL) throws {
        let width = 960, height = 140
        let size = CGSize(width: width, height: height)
        let fixture = makeFinePattern(width: width, height: height)
        let phase: Float = 0.8
        let baseImage = try TopRippleRenderer.renderPreview(background: fixture, size: size, time: phase, level: 0.4)
        let base = bytes(baseImage)
        let topFirst = base[(width / 2) * 4 + 3] > 250
        func index(_ x: Int, _ y: Int) -> Int {
            ((topFirst ? y : height - 1 - y) * width + x) * 4
        }
        func render(_ pointer: RipplePointerSnapshot) throws -> CGImage {
            try TopRippleRenderer.renderPreview(background: fixture, size: size, time: phase,
                                                level: 0.4, pointer: pointer)
        }
        let a = CGPoint(x: 240, y: 40), b = CGPoint(x: 640, y: 40)
        var state = RipplePointerState()
        state.update(position: a, at: 0)
        let enteredImage = try render(state.snapshot(at: 0))
        let entered = bytes(enteredImage)
        for y in stride(from: 8, through: 72, by: 8) {
            for x in stride(from: 208, through: 272, by: 8) {
                try expect(entered[index(x, y) + 3] == 0,
                           "Pointer core still covers the real application with captured pixels")
            }
        }
        let feather = entered[index(314, 40) + 3]
        try expect(feather > 0 && feather < 255,
                   "Pointer edge is a hard cut rather than a transparent feather")
        try expect(entered[index(390, 40) + 3] == base[index(390, 40) + 3],
                   "Pointer hole unexpectedly fades water far outside its intended region")
        try expect(stride(from: 0, to: entered.count, by: 4).allSatisfy {
            max(abs(Int(entered[$0]) - Int(entered[$0 + 1])),
                abs(Int(entered[$0 + 1]) - Int(entered[$0 + 2]))) <= 2
        }, "Pointer displacement adds color to a grayscale source")

        // Compare unpremultiplied grayscale at the soft edge. Alpha alone must
        // not be mistaken for the added, subtle water-surface displacement.
        var perturbed = 0
        for y in stride(from: 8, to: 62, by: 2) {
            for x in stride(from: 300, to: 342, by: 2) {
                let offset = index(x, y)
                let alpha = Double(entered[offset + 3])
                guard alpha >= 64, base[offset + 3] >= 250 else { continue }
                let unpremultiplied = Double(entered[offset]) * 255 / alpha
                if abs(unpremultiplied - Double(base[offset])) > 12 { perturbed += 1 }
            }
        }
        try expect(perturbed > 3, "Pointer edge is only an alpha mask, with no water perturbation")

        state.update(position: b, at: 0.02)
        let moved = state.snapshot(at: 0.02)
        try expect(moved.current?.position == b && moved.current?.strength == 1,
                   "Pointer hole eases behind the cursor instead of protecting the new location immediately")
        let movedBytes = bytes(try render(moved))
        try expect(movedBytes[index(640, 40) + 3] == 0,
                   "The new pointer centre is not immediately transparent")
        let returningImage = try render(state.snapshot(at: 0.12))
        let returning = bytes(returningImage)
        try expect(returning[index(240, 40) + 3] > movedBytes[index(240, 40) + 3]
                   && returning[index(240, 40) + 3] < base[index(240, 40) + 3],
                   "The old pointer location does not smoothly refill")
        state.update(position: nil, at: 0.13)
        let left = state.snapshot(at: 0.5)
        try expect(left.current == nil && left.trails.isEmpty,
                   "Pointer exit leaves a permanent transparent hole")
        try expect(bytes(try render(left)) == base, "Water did not return to its original rendering after pointer exit")
        state.update(position: a, at: 0.6)
        state.reset()
        let reset = state.snapshot(at: 0.6)
        try expect(reset.current == nil && reset.trails.isEmpty && bytes(try render(reset)) == base,
                   "Pointer reset leaves stale displacement or transparency")
        try save(enteredImage, to: root.appendingPathComponent("pointer-open.png"))
        try save(returningImage, to: root.appendingPathComponent("pointer-refill.png"))
    }

    @available(macOS 14.4, *)
    private static func verifyOwnedButtonInteraction(ripple: TopRippleController, screen: NSScreen, root: URL) async throws {
        let water = ripple.diagnosticWindow
        let underlay = PointerCheckWindow(contentRect: water.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        underlay.isReleasedWhenClosed = false
        underlay.level = NSWindow.Level(rawValue: water.level.rawValue - 1)
        underlay.backgroundColor = .white
        underlay.isOpaque = true
        let receiver = PointerClickReceiver()
        let button = NSButton(title: "合成点击", target: receiver, action: #selector(PointerClickReceiver.clicked))
        let logical = CGPoint(x: water.frame.width / 2, y: 40)
        button.frame = NSRect(x: logical.x - 44, y: water.frame.height - logical.y - 12, width: 88, height: 24)
        let content = NSView(frame: NSRect(origin: .zero, size: water.frame.size))
        content.addSubview(button)
        underlay.contentView = content
        defer { underlay.close(); ripple.diagnosticUseSystemPointer() }
        NSApp.activate(ignoringOtherApps: true)
        underlay.makeKeyAndOrderFront(nil)
        let global = CGPoint(x: water.frame.minX + logical.x, y: water.frame.maxY - logical.y)
        ripple.diagnosticSetPointer(screenPoint: global)
        try await Task.sleep(nanoseconds: 180_000_000)
        let snapshot = ripple.diagnosticPointerSnapshot
        try expect(snapshot.current?.position == logical,
                   "Global AppKit pointer coordinates did not map to the shader's top-left logical coordinates")
        let image = try await capture(window: water, scale: screen.backingScaleFactor)
        let pixels = bytes(image)
        let topFirst = pixels[3] > 250
        let pixelX = min(image.width - 1, Int(logical.x * screen.backingScaleFactor))
        let topY = min(image.height - 1, Int(logical.y * screen.backingScaleFactor))
        let pixelY = topFirst ? topY : image.height - 1 - topY
        try expect(pixels[(pixelY * image.width + pixelX) * 4 + 3] == 0,
                   "Actual pointer window does not reveal the real owned button")
        try expect(water.ignoresMouseEvents
                   && NSWindow.windowNumber(at: global, belowWindowWithWindowNumber: 0) == underlay.windowNumber,
                   "Pointer protection region intercepts clicks instead of passing through to the owned window")
        let local = NSPoint(x: logical.x, y: water.frame.height - logical.y)
        let stamp = ProcessInfo.processInfo.systemUptime
        guard let down = NSEvent.mouseEvent(with: .leftMouseDown, location: local, modifierFlags: [], timestamp: stamp,
                windowNumber: underlay.windowNumber, context: nil, eventNumber: 921, clickCount: 1, pressure: 1),
              let up = NSEvent.mouseEvent(with: .leftMouseUp, location: local, modifierFlags: [], timestamp: stamp + 0.02,
                windowNumber: underlay.windowNumber, context: nil, eventNumber: 922, clickCount: 1, pressure: 0) else {
            throw CheckError("Could not construct owned-window click events")
        }
        NSApp.postEvent(down, atStart: false)
        NSApp.postEvent(up, atStart: false)
        try await Task.sleep(nanoseconds: 150_000_000)
        try expect(receiver.clicks == 1, "The real owned button beneath the pointer hole did not receive exactly one click")
        try save(image, to: root.appendingPathComponent("pointer-live-window.png"))
        ripple.diagnosticSetPointer(screenPoint: nil)
        try await Task.sleep(nanoseconds: 350_000_000)
        try expect(ripple.diagnosticPointerSnapshot.current == nil && ripple.diagnosticPointerSnapshot.trails.isEmpty,
                   "Leaving the actual water window did not finish refilling")
    }

    @MainActor private final class PointerClickReceiver: NSObject {
        var clicks = 0
        @objc func clicked(_ sender: Any?) { clicks += 1 }
    }
    private final class PointerCheckWindow: NSWindow {
        override var canBecomeKey: Bool { true }
        override var canBecomeMain: Bool { true }
    }

    private static func makeFinePattern(width: Int, height: Int) -> CGImage {
        var pixels = [UInt8](repeating: 255, count: width * height * 4)
        for y in 0..<height {
            for x in 0..<width {
                let value: UInt8 = (x / 6 + y / 6) % 2 == 0 ? 255 : 0
                let offset = (y * width + x) * 4
                pixels[offset] = value; pixels[offset + 1] = value; pixels[offset + 2] = value
            }
        }
        let provider = CGDataProvider(data: Data(pixels) as CFData)!
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                       space: CGColorSpace(name: CGColorSpace.sRGB)!,
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
    }

    /// Read source coordinates back through a synthetic color ramp. Comparing
    /// displacement, rather than busy-pattern frame differences, measures actual
    /// refraction strength without confusing a faster phase with larger waves.
    private static func verifyRenderedResponse() throws -> [String: Double] {
        let width = 960, height = 140
        let fixture = makeCoordinateRamp(width: width, height: height)
        let size = CGSize(width: width, height: height)
        let firstPhase: Float = 0.7, secondPhase: Float = 1.25
        let first = bytes(try TopRippleRenderer.renderPreview(background: fixture, size: size,
            time: firstPhase, level: 0.4))
        let second = bytes(try TopRippleRenderer.renderPreview(background: fixture, size: size,
            time: secondPhase, level: 0.4))
        // CGContext's byte order can vertically flip the CGImage; opaque top
        // versus transparent bottom identifies orientation without assumptions.
        let topFirst = first[width / 2 * 4 + 3] > 250
        var observed = 0.0, previous = 0.0, count = 0
        for y in stride(from: 24, to: 60, by: 2) {
            let row = topFirst ? y : height - 1 - y
            for x in stride(from: 20, to: width - 20, by: 3) {
                let index = (row * width + x) * 4
                observed += Double(abs(Int(first[index + 1]) - Int(second[index + 1])))
                    * Double(height - 1) / 255
                previous += abs(legacyVerticalDisplacement(x: Double(x) + 0.5, y: Double(y) + 0.5,
                                                          phase: Double(firstPhase), input: 0.4)
                                - legacyVerticalDisplacement(x: Double(x) + 0.5, y: Double(y) + 0.5,
                                                             phase: Double(secondPhase), input: 0.4))
                count += 1
            }
        }
        let ratio = observed / max(0.001, previous)
        try expect(ratio > 2 && ratio < 3.5,
                   "Normal speech displacement did not increase roughly 2–3x; measured \(ratio)")

        let edgeA = bytes(try TopRippleRenderer.renderPreview(background: fixture, size: size,
            time: firstPhase, level: 1))
        let edgeB = bytes(try TopRippleRenderer.renderPreview(background: fixture, size: size,
            time: secondPhase, level: 1))
        let topRow = topFirst ? 0 : height - 1
        let bottomRow = topFirst ? height - 1 : 0
        for x in 0..<width {
            let top = (topRow * width + x) * 4
            try expect(abs(Int(edgeA[top + 1]) - Int(edgeB[top + 1])) <= 1,
                       "Strong waves stretch the physical top sampling row")
            try expect(edgeA[(bottomRow * width + x) * 4 + 3] == 0,
                       "Water bottom is not fully transparent")
        }
        for y in 0..<height {
            for x in [0, width - 1] {
                let index = (y * width + x) * 4
                try expect(abs(Int(edgeA[index]) - Int(edgeB[index])) <= 1,
                           "Strong waves stretch a side sampling column")
            }
        }
        let reduced = bytes(try TopRippleRenderer.renderPreview(background: fixture, size: size,
            time: firstPhase, level: 1, reduceTransparency: true))
        try expect(stride(from: 3, to: reduced.count, by: 4).allSatisfy { reduced[$0] == 0 },
                   "Reduced transparency still draws water")
        return ["ordinaryVerticalDisplacementRatio": ratio,
                "ordinaryMeanPhaseDisplacement": observed / Double(count),
                "previousMeanPhaseDisplacement": previous / Double(count)]
    }

    /// Historical reference from 0.2.11, used only to validate the requested
    /// strength increase. Production rendering has one shader and one curve.
    private static func legacyVerticalDisplacement(x: Double, y: Double, phase: Double, input: Double) -> Double {
        let value = min(1, max(0, (input - 0.12) / 0.66))
        let level = value * value * (3 - 2 * value)
        let ripple = y * 0.125 - phase * 3.6 + sin(x * 0.009 + phase * 0.7) * 1.7
        let slow = sin(x * 0.008 + phase * 1.4)
        return (sin(ripple) * 11 + slow * 3) * (0.008 + level * 0.992) * exp(-y / 48)
    }

    private static func makeCoordinateRamp(width: Int, height: Int) -> CGImage {
        var pixels = [UInt8](repeating: 255, count: width * height * 4)
        for y in 0..<height {
            for x in 0..<width {
                let index = (y * width + x) * 4
                pixels[index] = UInt8(x * 255 / (width - 1))
                pixels[index + 1] = UInt8(y * 255 / (height - 1))
                pixels[index + 2] = 0
            }
        }
        let provider = CGDataProvider(data: Data(pixels) as CFData)!
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
                       bytesPerRow: width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
    }
    private static func makePattern() -> CGImage {
        let context = CGContext(data: nil, width: 1200, height: 140, bitsPerComponent: 8,
            bytesPerRow: 4800, space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.setFillColor(NSColor.white.cgColor)
        context.fill(CGRect(x: 0, y: 0, width: 1200, height: 140))
        context.setFillColor(NSColor.black.cgColor)
        for x in stride(from: 0, to: 1200, by: 40) { context.fill(CGRect(x: x, y: 0, width: 20, height: 140)) }
        return context.makeImage()!
    }
    private static func bytes(_ image: CGImage) -> [UInt8] {
        let context = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8,
            bytesPerRow: image.width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return Array(UnsafeBufferPointer(start: context.data!.assumingMemoryBound(to: UInt8.self),
                                        count: image.width * image.height * 4))
    }
    private static func difference(_ lhs: [UInt8], _ rhs: [UInt8]) -> Double {
        guard lhs.count == rhs.count, !lhs.isEmpty else { return .infinity }
        let total = zip(lhs, rhs).reduce(0.0) { $0 + Double(abs(Int($1.0) - Int($1.1))) }
        return total / Double(lhs.count)
    }
    @available(macOS 14.4, *)
    private static func capture(window: NSWindow, scale: CGFloat) async throws -> CGImage {
        let number = CGWindowID(window.windowNumber)
        let content: SCShareableContent = try await withCheckedThrowingContinuation { continuation in
            SCShareableContent.getCurrentProcessShareableContent { content, error in
                if let error { continuation.resume(throwing: error) }
                else if let content { continuation.resume(returning: content) }
                else { continuation.resume(throwing: CheckError("No current-process capture content")) }
            }
        }
        guard let ownWindow = content.windows.first(where: { $0.windowID == number }) else {
            throw CheckError("Own water window missing")
        }
        let config = SCStreamConfiguration()
        config.width = Int(window.frame.width * scale)
        config.height = Int(window.frame.height * scale)
        config.showsCursor = false
        config.ignoreShadowsSingleWindow = true
        return try await withCheckedThrowingContinuation { continuation in
            SCScreenshotManager.captureImage(contentFilter: SCContentFilter(desktopIndependentWindow: ownWindow),
                                            configuration: config) { image, error in
                if let error { continuation.resume(throwing: error) }
                else if let image { continuation.resume(returning: image) }
                else { continuation.resume(throwing: CheckError("Own-window capture returned no image")) }
            }
        }
    }
    private static func save(_ image: CGImage, to url: URL) throws {
        guard let data = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else {
            throw CheckError("Synthetic PNG could not be created")
        }
        try data.write(to: url)
    }
    private static func report(_ value: [String: Any]) {
        if let data = try? JSONSerialization.data(withJSONObject: value, options: [.prettyPrinted, .sortedKeys]) {
            FileHandle.standardOutput.write(data + Data("\n".utf8))
        }
    }
}
