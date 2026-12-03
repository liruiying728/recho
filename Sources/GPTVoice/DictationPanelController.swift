import AppKit
import Combine
import QuartzCore
import SwiftUI

/// Owns a fixed-top click-through capsule and its separate interactive buttons.
@MainActor
final class DictationPanelController: NSObject, NSWindowDelegate {
    private static let edgeInset: CGFloat = 12
    private let panel: DictationPanel
    private let hosting: NSHostingView<ThemedRoot<DictationPanelView>>
    private let presentation: OverlayPresentation
    private let model: AppModel
    private let timing: OverlayTiming
    private let reduceMotion: () -> Bool
    private let showHistory: () -> Void
    private let controls: SubtitleControlWindows
    private let actionsOverride: DictationOverlayActions?
    private var localActionFrames: [SubtitleActionID: CGRect] = [:]
    private var phaseObserver: AnyCancellable?
    private var meterObserver: AnyCancellable?
    private var notifications: [NSObjectProtocol] = []
    private var hideTimer: Timer?
    private var generation = 0
    private var activePhase: DictationPhase = .idle
    private var activeScreen: NSScreen?
    private var isShutdown = false
    private var flashTimer: Timer?

    var isVisible: Bool { panel.isVisible }
    var isExiting: Bool { presentation.exiting }
    var opacity: CGFloat { panel.alphaValue }
    var displayedState: DictationOverlayState { presentation.state }
    var displayedDetail: String? { presentation.detail }
    var frame: NSRect { panel.frame }
    var displayWindow: NSWindow { panel }
    var actionFrames: [SubtitleActionID: NSRect] { controls.screenFrames }
    var actionWindows: [NSWindow] { controls.windows }
    private(set) var targetFrame: NSRect = .zero

    #if DEBUG
    var promoScreen: NSScreen?
    func promoSetMeter(elapsed: TimeInterval, level: Float) {
        guard case .recording = presentation.state, !presentation.exiting else { return }
        presentation.state = .recording(elapsed: elapsed, level: level)
    }
    #endif

    init(model: AppModel, timing: OverlayTiming = OverlayTiming(),
         reduceMotion: @escaping () -> Bool = { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion },
         showHistory: @escaping () -> Void = {},
         actionsOverride: DictationOverlayActions? = nil) {
        self.model = model
        self.timing = timing
        self.reduceMotion = reduceMotion
        self.showHistory = showHistory
        self.actionsOverride = actionsOverride
        let presentation = OverlayPresentation()
        self.presentation = presentation
        let panel = DictationPanel()
        self.panel = panel
        controls = SubtitleControlWindows(parent: panel)
        hosting = NSHostingView(rootView: ThemedRoot(preferences: model.preferences) {
            DictationPanelView(presentation: presentation, actions: .preview)
        })
        super.init()
        hosting.sizingOptions = []
        hosting.autoresizingMask = [.width, .height]
        hosting.rootView = ThemedRoot(preferences: model.preferences) {
            DictationPanelView(presentation: presentation, actions: actions,
                              externalControls: true, onActionFramesChanged: { [weak self] frames in
                guard let self, !self.isShutdown else { return }
                self.localActionFrames = frames
                self.updateControlWindows()
            })
        }
        panel.contentView = hosting
        panel.delegate = self
        phaseObserver = model.$phase.dropFirst().sink { [weak self] in self?.update(for: $0) }
        meterObserver = model.$elapsed.combineLatest(model.$level).sink { [weak self] elapsed, level in
            guard let self, self.activePhase == .recording,
                  case .recording(let previous, _) = self.presentation.state, elapsed >= previous else { return }
            self.presentation.state = .recording(elapsed: elapsed, level: level)
        }
        notifications.append(NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.refreshScreen() }
            })
        notifications.append(NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.refreshScreen() }
            })
        update(for: model.phase)
    }

    /// Phase changes never depend on the timing of a previous exit animation.
    func update(for phase: DictationPhase) {
        guard !isShutdown else { return }
        let previous = activePhase
        activePhase = phase
        generation += 1
        cancelTimer()
        if phase == .preparing { activeScreen = nil }
        if phase == .idle {
            presentation.interrupted = false
            clearInterruptionFlash()
            presentation.recoveryTitle = nil
            presentation.detail = nil
            if previous == .recording && model.captureStopReason == .discarded {
                show(.message(label: "已丢弃本次录音", kind: .info))
                scheduleDismiss(after: timing.success)
            } else if previous.canCancel && model.captureStopReason == .cancelled {
                presentation.detail = "已有录音仍保留在记录中。"
                show(.message(label: "任务已取消", kind: .info))
                scheduleDismiss(after: timing.pasteHint)
            } else { hide() }
            return
        }
        let interruption = model.captureStopReason?.interruptionDetail
        let enteringInterruption = interruption != nil && !presentation.interrupted
        presentation.interrupted = interruption != nil
        if enteringInterruption { flashInterruption() }
        if interruption == nil { clearInterruptionFlash() }
        presentation.detail = detail(for: phase, interruption: interruption)
        if case .failed(let failure) = phase {
            presentation.recoveryTitle = failure.recovery == .microphoneSettings ? "打开系统设置"
                : (failure.keepsAudio || failure.kind == .noSpeech || !model.archive.records.isEmpty ? "查看记录" : nil)
        } else { presentation.recoveryTitle = "查看记录" }
        let state = DictationOverlayState(phase: phase, elapsed: model.elapsed, level: model.level,
                                         manualPasteHelpDismissed: model.preferences.manualPasteHelpDismissed)
        show(state)
        // Unexpected automatic endings remain visible until acknowledged or a new task starts.
        if model.captureStopReason?.isAutomatic != true, let hold = timing.hold(for: state) {
            scheduleDismiss(after: hold)
        }
    }

    func dismissHelp() {
        guard presentation.state.isHelp else { return }
        dismiss()
    }

    func dismiss() {
        guard presentation.state != .hidden, !presentation.exiting else { return }
        if presentation.state.isHelp { model.preferences.manualPasteHelpDismissed = true }
        generation += 1
        cancelTimer()
        hide()
    }

    func shutdown() {
        isShutdown = true
        generation += 1
        cancelTimer()
        clearInterruptionFlash()
        phaseObserver?.cancel(); meterObserver?.cancel()
        for observer in notifications {
            NotificationCenter.default.removeObserver(observer)
            NSWorkspace.shared.notificationCenter.removeObserver(observer)
        }
        notifications.removeAll()
        controls.shutdown()
        panel.orderOut(nil)
        presentation.state = .hidden
        presentation.exiting = false
    }

    private var actions: DictationOverlayActions {
        if let actionsOverride { return actionsOverride }
        return DictationOverlayActions(stop: { [weak model] in model?.stopDictation() },
            cancel: { [weak model] in
                guard let model, model.phase.canCancel, model.phase != .recording else { return }
                model.cancel()
            }, dismiss: { [weak self] in self?.dismiss() },
            start: { [weak model] in model?.startDictation() },
            discard: { [weak model] in model?.discardCurrentRecording() },
            showHistory: { [weak self] in
                guard let self else { return }
                if case .failed(let failure) = self.activePhase, failure.recovery == .microphoneSettings {
                    self.model.openMicrophoneSettings()
                } else { self.showHistory() }
            })
    }

    private func detail(for phase: DictationPhase, interruption: String?) -> String? {
        if let interruption {
            switch phase {
            case .transcribing: return "\(interruption) · 正在转写已录部分"
            case .pasting: return "\(interruption) · 正在处理已录部分"
            case .finished(let outcome): return "\(interruption) · \(outcome.message)"
            case .failed(let failure): return "\(interruption) · \(failure.message)"
            default: return interruption
            }
        }
        let reason = model.captureStopReason == .maximumDuration ? CaptureStopReason.maximumDuration.overlayMessage : nil
        switch phase {
        case .transcribing, .pasting: return reason
        case .finished(let outcome):
            return [reason, outcome.message].compactMap { $0 }.joined(separator: "。")
        case .failed(let failure):
            return [reason, failure.message].compactMap { $0 }.joined(separator: "。")
        default: return nil
        }
    }

    private func flashInterruption() {
        guard !reduceMotion() else { return }
        presentation.interruptionFlash = true
        let timer = Timer(timeInterval: 0.16, target: self, selector: #selector(endFlash(_:)),
                          userInfo: nil, repeats: false)
        flashTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    @objc private func endFlash(_ timer: Timer) {
        guard timer === flashTimer else { return }
        flashTimer = nil
        withAnimation(reduceMotion() ? nil : .easeOut(duration: 0.46)) {
            presentation.interruptionFlash = false
        }
    }

    private func clearInterruptionFlash() {
        flashTimer?.invalidate()
        flashTimer = nil
        presentation.interruptionFlash = false
    }

    private func refreshScreen() {
        guard !isShutdown, panel.isVisible, !presentation.exiting else { return }
        activeScreen = NSScreen.screens.first { $0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? UInt32
            == activeScreen?.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? UInt32 }
            ?? NSScreen.main
        if reduceMotion() { clearInterruptionFlash() }
        layout(animate: false)
    }

    private func show(_ state: DictationOverlayState) {
        let wasVisible = panel.isVisible
        if activeScreen == nil {
            let mouse = NSEvent.mouseLocation
            #if DEBUG
            let preferred = promoScreen
            #else
            let preferred: NSScreen? = nil
            #endif
            activeScreen = preferred ?? NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) } ?? NSScreen.main
        }
        let isOnSameScreen = panel.screen?.frame == activeScreen?.frame
        presentation.exiting = false
        presentation.state = state
        layout(animate: wasVisible && isOnSameScreen && !reduceMotion())
        if !wasVisible { panel.alphaValue = 0 }
        panel.orderFrontRegardless()
        updateControlWindows()
        NSAnimationContext.runAnimationGroup { context in
            context.duration = reduceMotion() ? timing.reducedFade : timing.entrance
            panel.animator().alphaValue = 1
        }
        controls.fade(to: 1, duration: reduceMotion() ? timing.reducedFade : timing.entrance,
                      acceptsClicks: true)
        let workingAnnouncement: String?
        if case .working(let label, _) = state { workingAnnouncement = label } else { workingAnnouncement = nil }
        let announcement = presentation.interrupted ? "录音已中断"
            : state.announcement ?? workingAnnouncement ?? (activePhase == .recording ? "录音中" : nil)
        if let announcement {
            NSAccessibility.post(element: NSApplication.shared, notification: .announcementRequested,
                                 userInfo: [.announcement: [announcement, presentation.detail].compactMap { $0 }.joined(separator: "。"),
                                            .priority: NSAccessibilityPriorityLevel.high.rawValue])
        }
    }

    private func layout(animate: Bool) {
        let screen = activeScreen ?? NSScreen.main
        var visible = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1024, height: 768)
        if let screen {
            // Reserve the menu-bar row even when it is temporarily hidden.
            let topInset = max(screen.safeAreaInsets.top, NSStatusBar.system.thickness)
            visible.size.height = min(visible.maxY, screen.frame.maxY - topInset) - visible.minY
        }
        let preferred = SubtitleMetrics.preferredWidth(state: presentation.state, detail: presentation.detail)
        let width = min(preferred, max(0, visible.width - 32))
        let measuring = NSHostingView(rootView: ThemedRoot(preferences: model.preferences) {
            TopDictationContent(state: presentation.state, detail: presentation.detail,
                                interrupted: presentation.interrupted,
                                recoveryTitle: presentation.recoveryTitle, actions: .preview)
                .frame(width: width)
        })
        measuring.layoutSubtreeIfNeeded()
        let height = ceil(measuring.fittingSize.height)
        let center = screen?.frame.midX ?? visible.midX
        let left = min(max(center - width / 2, visible.minX), visible.maxX - width)
        targetFrame = NSRect(x: left, y: visible.maxY - Self.edgeInset - height,
                             width: width, height: height)
        if animate {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = timing.resize
                context.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                panel.animator().setFrame(targetFrame, display: true)
            }
        } else { panel.setFrame(targetFrame, display: true) }
        controls.synchronizeFrame()
    }

    private func updateControlWindows() {
        let specs = SubtitleControls.actions(state: presentation.state, recoveryTitle: presentation.recoveryTitle,
            interrupted: presentation.interrupted, actions: actions)
        controls.update(controls: specs, frames: localActionFrames,
                        visible: panel.isVisible && !presentation.exiting && !isShutdown)
    }

    func windowDidMove(_ notification: Notification) { controls.synchronizeFrame() }
    func windowDidResize(_ notification: Notification) { controls.synchronizeFrame() }

    private func scheduleDismiss(after interval: TimeInterval) {
        let timer = Timer(timeInterval: interval, target: self, selector: #selector(hideTimerFired(_:)), userInfo: nil, repeats: false)
        hideTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    @objc private func hideTimerFired(_ timer: Timer) {
        guard timer === hideTimer else { return }
        hideTimer = nil
        hide()
    }

    private func cancelTimer() { hideTimer?.invalidate(); hideTimer = nil }

    private func hide() {
        let current = generation
        presentation.exiting = true
        guard panel.isVisible else { finishHide(generation: current); return }
        controls.fade(to: 0, duration: reduceMotion() ? timing.reducedFade : timing.exit,
                      acceptsClicks: false)
        NSAnimationContext.runAnimationGroup { context in
            context.duration = reduceMotion() ? timing.reducedFade : timing.exit
            panel.animator().alphaValue = 0
        } completionHandler: { [weak self] in
            DispatchQueue.main.async { self?.finishHide(generation: current) }
        }
    }

    private func finishHide(generation: Int) {
        guard self.generation == generation, presentation.exiting else { return }
        controls.hide()
        clearInterruptionFlash()
        presentation.interrupted = false
        presentation.detail = nil
        presentation.recoveryTitle = nil
        panel.orderOut(nil)
        presentation.state = .hidden
        presentation.exiting = false
    }
}
