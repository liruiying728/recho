import AppKit
import SwiftUI

/// The display window ignores all mouse events. Only these small, separate button
/// windows receive clicks; returning nil from an NSView hitTest would not suffice.
@MainActor
final class SubtitleControlWindows {
    private let parent: NSWindow
    private var panels: [SubtitleActionID: SubtitleButtonPanel] = [:]
    private var localFrames: [SubtitleActionID: CGRect] = [:]
    private var controls: [SubtitleControl] = []

    init(parent: NSWindow) { self.parent = parent }

    var windows: [NSWindow] { Array(panels.values) }
    var screenFrames: [SubtitleActionID: NSRect] {
        panels.filter { $0.value.isVisible && !$0.value.ignoresMouseEvents }.mapValues(\.frame)
    }

    func update(controls: [SubtitleControl], frames: [SubtitleActionID: CGRect], visible: Bool) {
        self.controls = controls
        localFrames = frames
        let ids = Set(controls.map(\.id))
        for id in Array(panels.keys) where !ids.contains(id) {
            if let panel = panels.removeValue(forKey: id) {
                panel.orderOut(nil)
            }
        }
        guard visible else { hide(); return }
        for control in controls {
            guard let rect = frames[control.id], rect.width > 0, rect.height > 0 else { continue }
            let panel = panels[control.id] ?? SubtitleButtonPanel(control: control)
            if panels[control.id] == nil {
                panels[control.id] = panel
            }
            panel.update(control)
            panel.level = NSWindow.Level(rawValue: parent.level.rawValue + 1)
            panel.ignoresMouseEvents = false
            panel.setFrame(screenRect(rect), display: true)
            panel.alphaValue = 1
            panel.orderFrontRegardless()
        }
        // A state change may temporarily have no layout result for a new action.
        for (id, panel) in panels where frames[id] == nil { panel.orderOut(nil) }
    }

    func synchronizeFrame() {
        for (id, panel) in panels {
            guard let rect = localFrames[id] else { continue }
            panel.setFrame(screenRect(rect), display: true)
        }
    }

    func fade(to alpha: CGFloat, duration: TimeInterval, acceptsClicks: Bool) {
        for panel in panels.values {
            panel.ignoresMouseEvents = !acceptsClicks
            NSAnimationContext.runAnimationGroup { context in
                context.duration = duration
                panel.animator().alphaValue = alpha
            }
        }
    }

    func hide() {
        for panel in panels.values {
            panel.ignoresMouseEvents = true
            panel.orderOut(nil)
        }
    }

    func shutdown() {
        for panel in panels.values {
            panel.orderOut(nil)
        }
        panels.removeAll()
        localFrames.removeAll()
        controls.removeAll()
    }

    private func screenRect(_ rect: CGRect) -> NSRect {
        NSRect(x: parent.frame.minX + rect.minX, y: parent.frame.maxY - rect.maxY,
               width: rect.width, height: rect.height)
    }
}

@MainActor
private final class SubtitleButtonPanel: NSPanel {
    private let hosting: SubtitleButtonHostingView

    init(control: SubtitleControl) {
        hosting = SubtitleButtonHostingView(rootView: SubtitleActionButton(control: control, includeOuterShadow: false))
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel, .fullSizeContentView],
                   backing: .buffered, defer: false)
        isReleasedWhenClosed = false
        isFloatingPanel = true
        level = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 2)
        hidesOnDeactivate = false
        becomesKeyOnlyIfNeeded = true
        isOpaque = false
        // The WindowServer skips completely transparent pixels before NSView hit
        // testing. A nearly invisible fill preserves the full 34-point click target.
        backgroundColor = NSColor.black.withAlphaComponent(0.015)
        hasShadow = false
        allowsToolTipsWhenApplicationIsInactive = true
        animationBehavior = .none
        isMovable = false
        collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary, .transient, .ignoresCycle]
        hosting.sizingOptions = []
        hosting.autoresizingMask = [.width, .height]
        contentView = hosting
        setAccessibilityLabel(control.label)
    }

    func update(_ control: SubtitleControl) {
        hosting.rootView = SubtitleActionButton(control: control, includeOuterShadow: false)
        setAccessibilityLabel(control.label)
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

private final class SubtitleButtonHostingView: NSHostingView<SubtitleActionButton> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}
