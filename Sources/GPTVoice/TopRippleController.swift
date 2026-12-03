import AppKit
import Combine
import CoreGraphics
import CoreMedia
import MetalKit
import ScreenCaptureKit

enum TopRippleStatus: Equatable {
    case inactive
    case permissionRequired
    case starting
    case active
    case unavailable

    var detail: String? {
        switch self {
        case .inactive, .active: return nil
        case .permissionRequired: return "要让屏幕内容产生涟漪，请允许屏幕录制。"
        case .starting: return "正在启动屏幕涟漪…"
        case .unavailable: return "屏幕涟漪暂不可用，录音不受影响。"
        }
    }
}

/// A mouse-transparent, nonactivating band. Screen pixels exist only in RAM/GPU memory
/// while recording. This object never captures audio, writes a recording, or sends data.
@MainActor
final class TopRippleController: NSObject, ObservableObject {
    @Published private(set) var status: TopRippleStatus = .inactive
    @Published private(set) var isSimplified = false
    private let allowCapture: Bool
    private let panel = TopRipplePanel()
    private var renderer: TopRippleRenderer?
    private var metalView: TopRippleMetalView?
    private var previewImage: CGImage?
    private var screen: NSScreen?
    private var recording = false
    private var level: Float = 0
    private var requestedReduceMotion = false
    private var generation: UInt64 = 0
    private var startTask: Task<Void, Never>?
    private var startupTimeout: Task<Void, Never>?
    private var capture: TopRippleCapture?
    private var captureKey: CaptureKey?
    private var observers: [NSObjectProtocol] = []
    private var authorizationTimer: Timer?
    private var renderTimer: Timer?
    private var freshnessTimer: Timer?
    private var usesDiagnosticPointer = false
    private var diagnosticScreenPoint: CGPoint?
    private var captureStage = "idle"
    private var lastCaptureError: String?

    var diagnosticWindow: NSWindow { panel }
    var diagnosticPointerSnapshot: RipplePointerSnapshot {
        renderer?.pointerSnapshot(at: CACurrentMediaTime()) ?? .inactive
    }

    /// Uses the same global-AppKit to local-shader mapping as the real cursor.
    func diagnosticSetPointer(screenPoint: CGPoint?) {
        usesDiagnosticPointer = true
        diagnosticScreenPoint = screenPoint
        renderFrame()
    }

    func diagnosticUseSystemPointer() {
        usesDiagnosticPointer = false
        diagnosticScreenPoint = nil
    }

    static func pointerPosition(screenPoint: CGPoint, frame: CGRect) -> CGPoint? {
        guard screenPoint.x.isFinite, screenPoint.y.isFinite,
              frame.insetBy(dx: -RipplePointerState.featherRadius,
                            dy: -RipplePointerState.featherRadius).contains(screenPoint) else { return nil }
        return CGPoint(x: screenPoint.x - frame.minX, y: frame.maxY - screenPoint.y)
    }

    /// Read-only, non-content metadata for the live rendering checks.
    func diagnosticSnapshot() -> [String: Any] {
        var result: [String: Any] = ["status": String(describing: status), "stage": captureStage,
            "screenAccess": CGPreflightScreenCaptureAccess(), "simplified": isSimplified,
            "windowFrame": NSStringFromRect(panel.frame), "visible": panel.isVisible,
            "windowLevel": panel.level.rawValue, "layerScale": metalView?.layer?.contentsScale ?? 0,
            "drawableSize": NSStringFromSize(metalView?.drawableSize ?? .zero)]
        if let lastCaptureError { result["captureError"] = lastCaptureError }
        result["renderer"] = renderer?.diagnosticSnapshot() ?? [:]
        return result
    }

    init(allowCapture: Bool = true) {
        self.allowCapture = allowCapture
        super.init()
        do {
            guard let device = MTLCreateSystemDefaultDevice() else { throw TopRippleRenderer.RenderError.unavailable }
            let renderer = try TopRippleRenderer(device: device)
            let view = TopRippleMetalView(frame: .zero, device: device)
            view.colorPixelFormat = .bgra8Unorm
            view.clearColor = MTLClearColorMake(0, 0, 0, 0)
            view.preferredFramesPerSecond = 30
            view.framebufferOnly = true
            view.autoResizeDrawable = true
            view.autoresizingMask = [.width, .height]
            view.delegate = renderer
            view.wantsLayer = true
            view.layer?.isOpaque = false
            view.layer?.backgroundColor = NSColor.clear.cgColor
            view.isPaused = true
            view.enableSetNeedsDisplay = true
            panel.contentView = view
            self.renderer = renderer
            metalView = view
        } catch {
            panel.contentView = TopRippleFallbackView()
        }
        panel.onClose = { [weak self] in self?.stop() }
        observers.append(NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                guard let self, let screen = self.screen else { return }
                self.show(on: screen, level: self.level, recording: self.recording,
                          reduceMotion: NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
            }
        })
        observers.append(NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.screenConfigurationChanged() }
        })
        observers.append(NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.refreshAuthorization() }
        })
    }

    deinit {
        startTask?.cancel()
        startupTimeout?.cancel()
        authorizationTimer?.invalidate()
        renderTimer?.invalidate()
        freshnessTimer?.invalidate()
        capture?.invalidate()
        for observer in observers {
            NotificationCenter.default.removeObserver(observer)
            NSWorkspace.shared.notificationCenter.removeObserver(observer)
        }
    }

    func show(on screen: NSScreen, level: Float, recording: Bool, reduceMotion: Bool) {
        self.screen = screen
        self.recording = recording
        self.requestedReduceMotion = reduceMotion
        setLevel(level)
        let reduced = reduceMotion || NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        let opaque = NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
        isSimplified = reduced || opaque
        let height = min(140, screen.frame.height)
        let frame = NSRect(x: screen.frame.minX, y: screen.frame.maxY - height,
                           width: screen.frame.width, height: height)
        if frame != panel.frame { renderer?.clear() }
        panel.setFrame(frame, display: true)
        // A zero-sized initial MTKView can leave CAMetalLayer.contentsScale at 0
        // even while drawableSize is nonzero. Explicitly update both on every screen.
        metalView?.frame = NSRect(origin: .zero, size: frame.size)
        metalView?.layer?.contentsScale = screen.backingScaleFactor
        metalView?.drawableSize = CGSize(width: frame.width * screen.backingScaleFactor,
                                        height: frame.height * screen.backingScaleFactor)
        renderer?.configure(recording: recording, reduceMotion: reduced || opaque, reduceTransparency: opaque)
        // Sample the cursor on the main thread immediately before each draw.
        // The protection centre never trails an independent animation timer.
        metalView?.isPaused = true
        metalView?.enableSetNeedsDisplay = false
        if recording && !isSimplified && renderer != nil { startRendering() }
        else { renderTimer?.invalidate(); renderTimer = nil; renderFrame() }
        panel.orderFrontRegardless()

        guard renderer != nil else {
            endCapture()
            status = .unavailable
            return
        }
        // Preview frames are explicitly provided synthetic images. This path cannot start capture.
        if previewImage != nil {
            authorizationTimer?.invalidate(); authorizationTimer = nil
            endCapture()
            captureStage = "synthetic"
            status = isSimplified ? .inactive : .active
            return
        }
        guard recording && !isSimplified && allowCapture else {
            authorizationTimer?.invalidate(); authorizationTimer = nil
            endCapture()
            status = .inactive
            return
        }
        guard CGPreflightScreenCaptureAccess() else {
            endCapture()
            captureStage = "permission-required"
            status = .permissionRequired
            watchAuthorization()
            return
        }
        authorizationTimer?.invalidate(); authorizationTimer = nil
        let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber
        guard let number else {
            endCapture()
            status = .unavailable
            return
        }
        let key = CaptureKey(display: number.uint32Value, frame: frame, scale: screen.backingScaleFactor)
        if captureKey == key && (status == .starting || status == .active) { return }
        beginCapture(key: key)
    }

    func setLevel(_ level: Float) {
        self.level = level.isFinite ? min(1, max(0, level)) : 0
        renderer?.setLevel(self.level)
    }

    func stop() {
        authorizationTimer?.invalidate(); authorizationTimer = nil
        renderTimer?.invalidate(); renderTimer = nil
        screen = nil
        recording = false
        renderer?.configure(recording: false, reduceMotion: true,
                            reduceTransparency: NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency)
        endCapture()
        diagnosticUseSystemPointer()
        metalView?.isPaused = true
        metalView?.enableSetNeedsDisplay = true
        panel.orderOut(nil)
        status = .inactive
        captureStage = "stopped"
    }

    /// Invoke only from an explicit user action. show() never requests permission.
    func requestPermission() {
        guard allowCapture else { return }
        let granted = CGRequestScreenCaptureAccess()
        if !granted, let settings = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
            // A previously denied request need not show another prompt. The explicit button
            // still gives the user a useful next step in that case.
            NSWorkspace.shared.open(settings)
        }
        if let screen {
            show(on: screen, level: level, recording: recording, reduceMotion: requestedReduceMotion)
        } else {
            status = granted ? .inactive : .permissionRequired
        }
    }

    /// System Settings grants access after the original button action has returned.
    /// Poll only while a visible recording is waiting; never open a new permission prompt.
    private func watchAuthorization() {
        guard authorizationTimer == nil, recording, screen != nil, !isSimplified else { return }
        let timer = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refreshAuthorization() }
        }
        authorizationTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    private func refreshAuthorization() {
        guard recording, let screen, !isSimplified, status == .permissionRequired,
              CGPreflightScreenCaptureAccess() else { return }
        show(on: screen, level: level, recording: true, reduceMotion: requestedReduceMotion)
    }

    func setPreviewImage(_ image: CGImage?) {
        endCapture()
        previewImage = image
        do { try renderer?.setPreviewImage(image) }
        catch { status = .unavailable }
        if let screen {
            show(on: screen, level: level, recording: recording, reduceMotion: requestedReduceMotion)
        }
    }

    private func beginCapture(key: CaptureKey) {
        endCapture()
        lastCaptureError = nil
        captureStage = "enumerating"
        captureKey = key
        status = .starting
        let token = generation
        startTask = Task { [weak self] in
            do {
                let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
                guard let self, self.isCurrent(token), !Task.isCancelled,
                      let renderer = self.renderer else { return }
                guard let display = content.displays.first(where: { $0.displayID == key.display }) else {
                    self.failCapture(token: token)
                    return
                }
                let ownApps = content.applications.filter { $0.processID == ProcessInfo.processInfo.processIdentifier }
                // Exclude the entire application, including windows opened after this filter was created.
                // Fail closed if the process cannot be identified rather than capture our own result.
                guard !ownApps.isEmpty else {
                    self.lastCaptureError = "self-application-not-listed"
                    self.failCapture(token: token); return
                }
                let filter = SCContentFilter(display: display, excludingApplications: ownApps, exceptingWindows: [])
                let config = SCStreamConfiguration()
                let captureHeight = min(CGFloat(display.height), key.frame.height)
                // SCK's sourceRect and SCDisplay dimensions are logical points. Only output
                // width/height are pixels, so the backing scale is applied exactly once.
                config.sourceRect = CGRect(x: 0, y: 0, width: CGFloat(display.width), height: captureHeight)
                config.width = max(1, Int(CGFloat(display.width) * key.scale))
                config.height = max(1, Int(captureHeight * key.scale))
                config.minimumFrameInterval = CMTime(value: 1, timescale: 30)
                config.queueDepth = 3
                config.pixelFormat = kCVPixelFormatType_32BGRA
                config.colorSpaceName = CGColorSpace.sRGB
                config.showsCursor = false
                config.capturesAudio = false
                if #available(macOS 15.0, *) { config.captureMicrophone = false }
                let output = TopRippleCaptureOutput(renderer: renderer,
                    onFirstFrame: { [weak self] in
                        Task { @MainActor in self?.receivedFirstFrame(token: token) }
                    }, onFailure: { [weak self] in
                        Task { @MainActor in self?.failCapture(token: token) }
                    })
                let stream = SCStream(filter: filter, configuration: config, delegate: output)
                try stream.addStreamOutput(output, type: .screen, sampleHandlerQueue: output.queue)
                let capture = TopRippleCapture(stream: stream, output: output)
                self.capture = capture
                self.captureStage = "starting-stream"
                self.watchCaptureFreshness(token: token)
                try await stream.startCapture()
                guard self.isCurrent(token), !Task.isCancelled else {
                    capture.invalidate()
                    return
                }
                self.startTask = nil
                self.startupTimeout = Task { [weak self] in
                    try? await Task.sleep(nanoseconds: 3_000_000_000)
                    guard !Task.isCancelled, let self, self.isCurrent(token), self.status == .starting else { return }
                    self.failCapture(token: token)
                }
            } catch {
                guard let self, self.isCurrent(token), !Task.isCancelled else { return }
                let error = error as NSError
                self.lastCaptureError = "\(error.domain):\(error.code)"
                self.failCapture(token: token)
            }
        }
    }

    private func receivedFirstFrame(token: UInt64) {
        guard isCurrent(token) else { return }
        startupTimeout?.cancel()
        startupTimeout = nil
        captureStage = "streaming"
        lastCaptureError = nil
        status = .active
    }

    private func failCapture(token: UInt64) {
        guard isCurrent(token) else { return }
        endCapture()
        captureStage = "failed"
        status = CGPreflightScreenCaptureAccess() ? .unavailable : .permissionRequired
        if status == .permissionRequired { watchAuthorization() }
    }

    private func isCurrent(_ token: UInt64) -> Bool {
        token == generation && screen != nil && recording && !isSimplified && previewImage == nil
    }

    private func endCapture() {
        generation &+= 1
        startTask?.cancel()
        startTask = nil
        startupTimeout?.cancel()
        startupTimeout = nil
        freshnessTimer?.invalidate()
        freshnessTimer = nil
        capture?.invalidate()
        capture = nil
        captureKey = nil
        renderer?.clear()
    }

    private func startRendering() {
        if renderTimer == nil {
            let timer = Timer(timeInterval: 1.0 / 30.0, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.renderFrame() }
            }
            renderTimer = timer
            RunLoop.main.add(timer, forMode: .common)
        }
        renderFrame()
    }

    private func renderFrame() {
        guard let renderer, let metalView else { return }
        let global = usesDiagnosticPointer ? diagnosticScreenPoint : NSEvent.mouseLocation
        let position = recording && !isSimplified
            ? global.flatMap { Self.pointerPosition(screenPoint: $0, frame: panel.frame) } : nil
        renderer.setPointer(position: position, at: CACurrentMediaTime())
        metalView.draw()
    }

    private func watchCaptureFreshness(token: UInt64) {
        freshnessTimer?.invalidate()
        let timer = Timer(timeInterval: 0.25, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.isCurrent(token), let output = self.capture?.output,
                      output.expireStaleFrame(at: CACurrentMediaTime()) else { return }
                // Keep the stream alive: a subsequent complete frame can recover.
                // Never keep animating an image after capture stops responding.
                self.captureStage = "waiting-for-fresh-frame"
                self.lastCaptureError = "capture-heartbeat-timeout"
                self.status = .unavailable
            }
        }
        freshnessTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    private func screenConfigurationChanged() {
        guard let current = screen,
              let number = current.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else { return }
        guard let updated = NSScreen.screens.first(where: {
            ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber) == number
        }) else { stop(); return }
        show(on: updated, level: level, recording: recording, reduceMotion: requestedReduceMotion)
    }

    private struct CaptureKey: Equatable {
        let display: CGDirectDisplayID
        let frame: NSRect
        let scale: CGFloat
    }
}

private final class TopRippleCapture {
    let stream: SCStream
    let output: TopRippleCaptureOutput
    init(stream: SCStream, output: TopRippleCaptureOutput) { self.stream = stream; self.output = output }
    func invalidate() {
        output.invalidate()
        stream.stopCapture { _ in }
    }
    deinit { invalidate() }
}

/// SCK calls this on a dedicated serial queue. The lock prevents an already-enqueued old
/// frame from repopulating the renderer after stop() has cleared it.
final class TopRippleCaptureOutput: NSObject, SCStreamOutput, SCStreamDelegate {
    let queue = DispatchQueue(label: "com.lry.recho.top-ripple-frames", qos: .userInteractive)
    private let renderer: TopRippleRenderer
    private let onFirstFrame: () -> Void
    private let onFailure: () -> Void
    private let lock = NSLock()
    private var invalidated = false
    private var hasFrame = false
    private var freshness = RippleCaptureFreshness()

    init(renderer: TopRippleRenderer, onFirstFrame: @escaping () -> Void, onFailure: @escaping () -> Void) {
        self.renderer = renderer
        self.onFirstFrame = onFirstFrame
        self.onFailure = onFailure
    }

    func invalidate() {
        lock.lock()
        invalidated = true
        renderer.setFrame(nil)
        lock.unlock()
    }

    func expireStaleFrame(at time: TimeInterval) -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard !invalidated, freshness.expire(at: time) else { return false }
        renderer.setFrame(nil)
        hasFrame = false
        return true
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen, sampleBuffer.isValid,
              let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
              let raw = attachments.first?[.status] as? Int,
              let frameStatus = SCFrameStatus(rawValue: raw) else { return }
        handleFrame(status: frameStatus, image: sampleBuffer.imageBuffer, at: CACurrentMediaTime())
    }

    /// Also accepts synthetic frames for lifecycle checks; never starts a capture.
    func handleFrame(status frameStatus: SCFrameStatus, image: CVPixelBuffer?, at time: TimeInterval) {
        if frameStatus == .idle {
            lock.lock()
            if !invalidated { freshness.receivedIdle(at: time) }
            lock.unlock()
            return
        }
        if frameStatus == .blank || frameStatus == .suspended {
            // These are transient stream states. Drop the stale screen image while
            // keeping the stream able to deliver the next complete frame.
            lock.lock()
            if !invalidated {
                renderer.setFrame(nil)
                freshness = RippleCaptureFreshness()
                hasFrame = false
            }
            lock.unlock()
            return
        }
        if frameStatus == .stopped {
            invalidate()
            onFailure()
            return
        }
        guard frameStatus == .complete || frameStatus == .started,
              let image else { return }
        lock.lock()
        guard !invalidated else { lock.unlock(); return }
        freshness.receivedFrame(at: time)
        renderer.setFrame(image)
        let first = !hasFrame
        hasFrame = true
        lock.unlock()
        if first { onFirstFrame() }
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        lock.lock()
        let shouldReport = !invalidated
        invalidated = true
        renderer.setFrame(nil)
        lock.unlock()
        if shouldReport { onFailure() }
    }
}

private final class TopRipplePanel: NSPanel {
    var onClose: (() -> Void)?
    init() {
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel, .fullSizeContentView],
                   backing: .buffered, defer: true)
        isFloatingPanel = true
        // isFloatingPanel resets the level to .floating; assign the intended level last.
        level = .statusBar
        hidesOnDeactivate = false
        becomesKeyOnlyIfNeeded = true
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        ignoresMouseEvents = true
        isMovable = false
        animationBehavior = .none
        collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary, .transient, .ignoresCycle]
        setAccessibilityElement(false)
    }
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
        // This noninteractive band intentionally covers the physical top edge.
        // AppKit's normal menu-bar constraint would move it down and misalign capture.
        frameRect
    }
    override func close() { onClose?(); super.close() }
}

private final class TopRippleMetalView: MTKView {
    override var isOpaque: Bool { false }
}

private final class TopRippleFallbackView: NSView {
    override var isOpaque: Bool { false }
}
