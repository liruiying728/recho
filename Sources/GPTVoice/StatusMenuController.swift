import AppKit
import Combine
import SwiftUI

/// Keeps the entire dictation interaction in one nonactivating panel under the menu bar.
@MainActor
final class StatusMenuController: NSObject {
    private let model: AppModel
    private let windows: WindowCoordinator
    private let statusItem: NSStatusItem
    private let panel = StatusPanel()
    private let presentation = StatusPanelPresentation()
    private var phaseObserver: AnyCancellable?
    private var localMonitor: Any?
    private var outsideMonitor: Any?
    private var resultDismissal: Task<Void, Never>?
    private var previousPhase: DictationPhase = .idle
    private var isShutdown = false

    var visiblePanel: NSWindow? { panel.isVisible ? panel : nil }
    var displayedState: StatusPanelState { presentation.state }
    var statusButton: NSStatusBarButton? { statusItem.button }

    init(model: AppModel, windows: WindowCoordinator) {
        self.model = model
        self.windows = windows
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        super.init()

        let hosting = StatusPanelHostingView(rootView: ThemedRoot(preferences: model.preferences) {
            StatusPanelContent(model: model, presentation: presentation,
                start: { [weak self] in self?.model.startDictation() },
                discard: { [weak self] in self?.model.discardCurrentRecording() },
                stop: { [weak self] in self?.model.stopDictation() },
                cancel: { [weak self] in self?.model.cancel() },
                showSettings: { [weak self] in self?.openSettings() },
                showMain: { [weak self] in self?.openMain() },
                recover: { [weak self] in self?.recover() },
                close: { [weak self] in self?.closePanel() },
                quit: { [weak self] in self?.quit() })
        })
        hosting.sizingOptions = []
        hosting.autoresizingMask = [.width, .height]
        panel.contentView = hosting
        statusItem.button?.target = self
        statusItem.button?.action = #selector(statusItemPressed)
        statusItem.isVisible = true
        phaseObserver = model.$phase
            .removeDuplicates()
            .sink { [weak self] phase in self?.update(for: phase) }
    }

    func update(for phase: DictationPhase) {
        guard !isShutdown else { return }
        let previous = previousPhase
        previousPhase = phase
        updateIcon(for: phase)
        resultDismissal?.cancel()
        resultDismissal = nil
        switch phase {
        case .idle:
            if previous == .recording && model.captureStopReason == .discarded {
                presentResult("已丢弃本次录音")
            } else if previous.canCancel && model.captureStopReason == .cancelled {
                presentResult("任务已取消")
            } else if presentation.state != .ready {
                presentation.state = .ready
                closePanel()
            }
        case .preparing:
            presentation.state = .working("正在准备…", cancellable: true)
            if !model.isPracticeSession { showPanel() }
        case .recording:
            presentation.state = .recording
            if panel.isVisible { showPanel() }
        case .transcribing, .pasting:
            let label: String
            switch model.captureStopReason {
            case .deviceFailure: label = "录音已中断，正在转录…"
            case .maximumDuration: label = "已达录音上限，正在转录…"
            default: label = "正在转录…"
            }
            presentation.state = .working(label, cancellable: phase.canCancel)
            if panel.isVisible { showPanel() }
        case .finished(let outcome):
            presentResult(outcome.statusPanelMessage)
        case .failed(let failure):
            presentation.state = .failure(failure)
            showPanel()
        }
    }

    private func updateIcon(for phase: DictationPhase) {
        let image: NSImage
        let description: String
        switch phase {
        case .recording:
            (image, description) = (RechoSymbol.recordingMenuBarImage, "Recho：正在录音")
        case .preparing, .transcribing, .pasting:
            (image, description) = (RechoSymbol.workingMenuBarImage, "Recho：正在处理")
        case .failed:
            (image, description) = (RechoSymbol.menuBarImage, "Recho：需要处理")
        case .idle, .finished:
            (image, description) = (RechoSymbol.menuBarImage, "Recho")
        }
        statusItem.button?.image = image
        statusItem.button?.toolTip = description
        statusItem.button?.setAccessibilityLabel(description)
    }

    @objc private func statusItemPressed() {
        togglePanel(allowKeyboardFocus: NSApp.currentEvent?.type == .keyDown)
    }

    func togglePanel(allowKeyboardFocus: Bool = false) {
        if panel.isVisible { closePanel(); return }
        model.refreshStatus()
        showPanel(allowKeyboardFocus: allowKeyboardFocus)
    }

    private func showPanel(allowKeyboardFocus: Bool = false) {
        let size = NSSize(width: StatusPanelState.width, height: presentation.state.height)
        if panel.isVisible {
            let origin = NSPoint(x: panel.frame.minX, y: panel.frame.maxY - size.height)
            panel.setFrame(NSRect(origin: origin, size: size), display: true)
            return
        }
        guard let button = statusItem.button, let window = button.window, let screen = window.screen else { return }
        let anchor = window.convertToScreen(button.convert(button.bounds, to: nil))
        let visible = screen.visibleFrame.insetBy(dx: 8, dy: 0)
        let x = min(max(anchor.midX - size.width / 2, visible.minX), visible.maxX - size.width)
        let y = max(visible.minY, min(anchor.minY, visible.maxY) - size.height - 5)
        panel.setFrame(NSRect(origin: NSPoint(x: x, y: y), size: size), display: true)
        panel.allowsKeyboardFocus = allowKeyboardFocus
        panel.orderFrontRegardless()
        monitorOutsideClicks()
        if allowKeyboardFocus { panel.makeKey() }
    }

    private func presentResult(_ text: String) {
        presentation.state = .result(text)
        showPanel()
        NSAccessibility.post(element: NSApplication.shared, notification: .announcementRequested,
                             userInfo: [.announcement: text, .priority: NSAccessibilityPriorityLevel.medium.rawValue])
        resultDismissal = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            guard !Task.isCancelled else { return }
            self?.closePanel()
        }
    }

    private func monitorOutsideClicks() {
        let clickEvents: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        outsideMonitor = NSEvent.addGlobalMonitorForEvents(matching: clickEvents) { [weak self] _ in
            MainActor.assumeIsolated { self?.closePanel() }
        }
        localMonitor = NSEvent.addLocalMonitorForEvents(matching: [clickEvents, .keyDown]) { [weak self] event in
            let consume = MainActor.assumeIsolated {
                guard let self else { return false }
                if event.type == .keyDown {
                    if event.keyCode == 53 { self.closePanel(); return event.window === self.panel }
                } else if event.window !== self.panel && event.window !== self.statusItem.button?.window {
                    self.closePanel()
                }
                return false
            }
            return consume ? nil : event
        }
    }

    private func closePanel() {
        resultDismissal?.cancel()
        resultDismissal = nil
        if let localMonitor { NSEvent.removeMonitor(localMonitor) }
        if let outsideMonitor { NSEvent.removeMonitor(outsideMonitor) }
        localMonitor = nil
        outsideMonitor = nil
        panel.orderOut(nil)
        panel.allowsKeyboardFocus = false
        switch presentation.state {
        case .result, .failure: presentation.state = .ready
        case .ready, .recording, .working: break
        }
    }

    func shutdown() {
        guard !isShutdown else { return }
        isShutdown = true
        phaseObserver?.cancel()
        closePanel()
        NSStatusBar.system.removeStatusItem(statusItem)
    }

    private func recover() {
        guard case .failure(let failure) = presentation.state else { return }
        switch failure.recovery {
        case .microphoneSettings:
            closePanel()
            model.openMicrophoneSettings()
        case .signInThenRetry: openSettings()
        case .retry, .none: openMain()
        }
    }

    private func openSettings() {
        closePanel()
        windows.showSettings()
    }

    private func openMain() {
        closePanel()
        windows.showMain()
    }
    private func quit() { closePanel(); NSApp.terminate(nil) }
}

enum StatusPanelState: Equatable {
    case ready
    case recording
    case working(String, cancellable: Bool)
    case result(String)
    case failure(DictationFailure)

    static let width: CGFloat = 220

    var height: CGFloat {
        switch self {
        case .ready: return 92
        case .failure: return 124
        case .recording, .working, .result: return 56
        }
    }
}

private final class StatusPanelPresentation: ObservableObject {
    @Published var state: StatusPanelState = .ready
}

private final class StatusPanel: NSPanel {
    var allowsKeyboardFocus = false

    init() {
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                   backing: .buffered, defer: false)
        isFloatingPanel = true
        becomesKeyOnlyIfNeeded = true
        hidesOnDeactivate = false
        isOpaque = false
        hasShadow = true
        backgroundColor = .clear
        level = .popUpMenu
        collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary, .transient, .ignoresCycle]
        setAccessibilityLabel("Recho 录音面板")
    }

    override var canBecomeKey: Bool { allowsKeyboardFocus }
    override var canBecomeMain: Bool { false }
}

private final class StatusPanelHostingView: NSHostingView<ThemedRoot<StatusPanelContent>> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

private struct StatusPanelRecordsButton: NSViewRepresentable {
    let action: () -> Void

    func makeNSView(context: Context) -> RecordsButton {
        let button = RecordsButton()
        let configuration = NSImage.SymbolConfiguration(pointSize: 16, weight: .medium)
        button.image = NSImage(systemSymbolName: "macwindow", accessibilityDescription: nil)?
            .withSymbolConfiguration(configuration)
        button.imagePosition = .imageOnly
        button.isBordered = false
        button.contentTintColor = .secondaryLabelColor
        button.toolTip = "打开主窗口"
        button.setAccessibilityLabel(button.toolTip)
        button.target = button
        button.action = #selector(RecordsButton.openRecords)
        return button
    }

    func updateNSView(_ button: RecordsButton, context: Context) {
        button.onOpen = action
    }

    final class RecordsButton: NSButton {
        var onOpen: (() -> Void)?

        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

        @objc func openRecords() { onOpen?() }
    }
}

private struct StatusPanelContent: View {
    @ObservedObject var model: AppModel
    @ObservedObject var presentation: StatusPanelPresentation
    let start: () -> Void
    let discard: () -> Void
    let stop: () -> Void
    let cancel: () -> Void
    let showSettings: () -> Void
    let showMain: () -> Void
    let recover: () -> Void
    let close: () -> Void
    let quit: () -> Void
    @ViewState private var recordsHovered = false

    var body: some View {
        content
            .padding(.horizontal, 12)
            .frame(width: StatusPanelState.width, height: presentation.state.height)
            .background { WindowMaterial(material: .popover) }
            .clipShape(RoundedRectangle(cornerRadius: 14))
            .overlay { RoundedRectangle(cornerRadius: 14).strokeBorder(AppPalette.hairline).allowsHitTesting(false) }
    }

    @ViewBuilder private var content: some View {
        switch presentation.state {
        case .ready:
            VStack(spacing: 6) {
                Button(action: start) {
                    Image(systemName: "mic")
                        .font(.system(size: 17, weight: .semibold))
                        .frame(width: 168, height: 36)
                        .modifier(OverlaySurface(shape: Capsule()))
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("开始录音")
                .help("开始录音")
                .disabled(!model.canStart)

                HStack(spacing: 0) {
                    QuietIconButton(symbol: "gearshape", label: "设置", size: 30, action: showSettings)
                        .frame(maxWidth: .infinity)
                    StatusPanelRecordsButton(action: showMain)
                        .frame(width: 30, height: 30)
                        .background(RoundedRectangle(cornerRadius: 7).fill(recordsHovered ? AppPalette.well : .clear))
                        .onHover { recordsHovered = $0 }
                        .frame(maxWidth: .infinity)
                    QuietIconButton(symbol: "power", label: "退出 Recho", size: 30, action: quit)
                        .frame(maxWidth: .infinity)
                }
            }
        case .recording:
            HStack(spacing: 0) {
                QuietIconButton(symbol: "xmark", label: "丢弃本次录音", size: 32, action: discard)
                Text(DictationOverlayState.format(model.elapsed))
                    .font(.system(size: 16, weight: .medium).monospacedDigit())
                    .frame(maxWidth: .infinity)
                QuietIconButton(symbol: "stop.fill", label: "结束并转录", size: 32, action: stop)
            }
        case .working(let label, let cancellable):
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text(label).font(.system(size: 13)).lineLimit(2)
                if cancellable {
                    QuietIconButton(symbol: "xmark", label: "取消任务", size: 28, action: cancel)
                }
            }
        case .result(let text):
            Text(text).font(.system(size: 13)).multilineTextAlignment(.center)
        case .failure(let failure):
            VStack(spacing: 8) {
                Text(failure.overlayMessage).font(.system(size: 13, weight: .semibold))
                Text(failure.message).font(.system(size: 11)).foregroundStyle(.secondary)
                    .lineLimit(3).multilineTextAlignment(.center)
                    .help(failure.message)
                HStack {
                    Button("关闭", action: close)
                    Button(recoveryTitle(for: failure), action: recover)
                }
                .controlSize(.small)
            }
        }
    }

    private func recoveryTitle(for failure: DictationFailure) -> String {
        switch failure.recovery {
        case .microphoneSettings: return "打开系统设置"
        case .signInThenRetry: return "打开设置"
        case .retry, .none: return "查看记录"
        }
    }
}
