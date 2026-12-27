import AppKit
import DotoCore
import SwiftUI

/// Whether a window's content is on stage. The windows themselves never move sideways: they end at the
/// screen edge and clip their content, so nothing spills onto a display to the right.
@MainActor @Observable final class Stage {
    var isShown = false
    /// Where on the panel's height its ring was, from 0 at the top. The panel grows from there and returns there.
    var origin = 0.5
    /// Counts openings, so views can react to each one.
    var openings = 0
}

class EdgeWindow: NSPanel {
    let stage = Stage()
    /// The latest decision. `stage.isShown` follows a moment later.
    fileprivate var isWanted = false

    init(content: some View) {
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        level = .statusBar
        // Follow the user to every space, including over full-screen apps.
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        animationBehavior = .none
        acceptsMouseMovedEvents = true
        // doto is never the active app, and by default the first click in an inactive app's window does
        // nothing. Let gestures have it, so the first click on a row counts.
        #if DEBUG
        let content = content.modifier(DrivenAccess())
        #endif
        let host = NSHostingView(rootView: content.environment(stage).allowsWindowActivationEvents())
        host.sizingOptions = []
        contentView = host
    }

    private var isPressed = false

    override func sendEvent(_ event: NSEvent) {
        if event.type == .leftMouseDown { isPressed = true }
        if event.type == .leftMouseUp { isPressed = false }
        super.sendEvent(event)
    }

    /// A menu takes the release of the click that opened it. SwiftUI then still sees a button held down
    /// and ignores the next click, so release it here, away from any control.
    func menuDidClose() {
        DispatchQueue.main.async { [self] in
            guard isPressed, NSEvent.pressedMouseButtons & 1 == 0 else { return }
            let release = NSEvent.mouseEvent(with: .leftMouseUp, location: CGPoint(x: -1, y: -1), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 0)
            if let release { sendEvent(release) }
        }
    }

    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }

    fileprivate func enter(_ frame: CGRect, with animation: Animation) {
        isWanted = true
        ignoresMouseEvents = false
        if frame != self.frame { setFrame(frame, display: true) }
        contentView?.layoutSubtreeIfNeeded()
        orderFrontRegardless()
        // Start next turn, once the content has its final size. Otherwise the slide also animates the
        // layout, and text reflows on its way in.
        DispatchQueue.main.async { [self] in
            guard isWanted else { return }
            withAnimation(animation) { stage.isShown = true }
        }
    }

    fileprivate func leave(with animation: Animation) {
        guard isWanted else { return }
        isWanted = false
        // Clicks go to whatever is underneath as soon as it starts to leave.
        ignoresMouseEvents = true
        withAnimation(animation, completionCriteria: .logicallyComplete) {
            stage.isShown = false
        } completion: { [weak self] in
            guard let self, !isWanted else { return }
            orderOut(nil)
        }
    }
}

/// The ring that appears beside the edge.
final class RingWindow: EdgeWindow {
    static let padding: CGFloat = 16
    var onClick: () -> Void = {}

    init(model: AppModel) {
        let click = ClickRelay()
        super.init(content: EdgeRing(model: model, click: click))
        click.action = { [weak self] in self?.onClick() }
    }

    func show(_ ring: CGRect, on display: Display) {
        let frame = CGRect(x: ring.minX - Self.padding, y: ring.minY - Self.padding, width: display.visible.maxX - ring.minX + Self.padding, height: ring.height + 2 * Self.padding)
        enter(frame, with: Motion.ring)
    }

    func hide() { leave(with: Motion.close) }

    /// The ring is a button, and here SwiftUI's button swallows the right click meant for its menu.
    override func sendEvent(_ event: NSEvent) {
        let wantsMenu = event.type == .rightMouseDown || (event.type == .leftMouseDown && event.modifierFlags.contains(.control))
        if wantsMenu, let view = contentView, let menu = view.menu(for: event) {
            NSMenu.popUpContextMenu(menu, with: event, for: view)
        } else {
            super.sendEvent(event)
        }
    }
}

@MainActor final class ClickRelay {
    var action: () -> Void = {}
}

/// The task column.
final class PanelWindow: EdgeWindow {
    /// Room for the shadow around the panel.
    static let bleed: CGFloat = 40
    var onDismiss: () -> Void = {}
    private let model: AppModel

    init(model: AppModel) {
        self.model = model
        super.init(content: PanelView(model: model))
    }

    #if DEBUG
    /// A driven window behaves as if it had the keyboard, but never takes it from the person at the Mac.
    /// A click would give it the keyboard too, so it must also refuse to become key.
    override var canBecomeKey: Bool { !DebugDriver.isOn || DebugDriver.isOnScreen }
    override var isKeyWindow: Bool { DebugDriver.isOn && !DebugDriver.isOnScreen ? isVisible : super.isKeyWindow }
    override func makeKey() { if !DebugDriver.isOn || DebugDriver.isOnScreen { super.makeKey() } }
    #else
    override var canBecomeKey: Bool { true }
    #endif

    func show(_ panel: CGRect, on display: Display, from origin: CGFloat) {
        model.panelWillOpen()
        stage.origin = min(max((panel.maxY - origin) / panel.height, 0), 1)
        alphaValue = 1
        enter(frame(for: panel, on: display), with: Motion.open)
        // Takes the keyboard without activating doto, so the user's app stays the active one.
        makeKey()
        stage.openings += 1
    }

    /// Draws the panel once, invisibly, so the first real opening is as quick as the rest.
    func warmUp(_ panel: CGRect, on display: Display) {
        setFrame(frame(for: panel, on: display), display: true)
        alphaValue = 0
        ignoresMouseEvents = true
        orderFrontRegardless()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [self] in
            if !isWanted { orderOut(nil) }
            alphaValue = 1
        }
    }

    private func frame(for panel: CGRect, on display: Display) -> CGRect {
        CGRect(x: panel.minX - Self.bleed, y: panel.minY - Self.bleed, width: display.visible.maxX - panel.minX + Self.bleed, height: panel.height + 2 * Self.bleed)
    }

    func hide(speed: CGFloat = 0) {
        guard isWanted else { return }
        makeFirstResponder(nil)
        // Hand the keyboard back now, not when the slide ends: the next key belongs to the user's app.
        // A window gives it up only by leaving the screen, so leave and return without it.
        orderOut(nil)
        orderFrontRegardless()
        leave(with: Motion.leaving(at: speed))
        model.panelDidClose()
    }

    /// A field that gains focus selects all its text, so the next key would wipe a title or an unsent
    /// draft. Put the caret at the end instead. The selection happens just after this call, hence the wait.
    override func makeFirstResponder(_ responder: NSResponder?) -> Bool {
        defer {
            DispatchQueue.main.async { [weak self] in
                guard let editor = self?.firstResponder as? NSTextView else { return }
                let end = editor.string.utf16.count
                if end > 0, editor.selectedRange() == NSRange(location: 0, length: end) {
                    editor.setSelectedRange(NSRange(location: end, length: 0))
                }
            }
        }
        return super.makeFirstResponder(responder)
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let command = event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command
        switch event.charactersIgnoringModifiers {
        case "w" where command:
            onDismiss()
            return true
        case "z" where command && !isEditingText:
            model.undo()
            return true
        default:
            return super.performKeyEquivalent(with: event)
        }
    }

    /// ⌘Z belongs to the text field only while there is text in it.
    private var isEditingText: Bool {
        guard let editor = firstResponder as? NSTextView else { return false }
        return !editor.string.isEmpty
    }

    /// Esc steps out one level at a time: the edit, the open row, then the panel.
    override func sendEvent(_ event: NSEvent) {
        let isComposing = (firstResponder as? NSTextView)?.hasMarkedText() ?? false
        guard event.type == .keyDown, event.keyCode == 53, !isComposing else { return super.sendEvent(event) }
        if model.editing != nil || model.expandedTask != nil {
            model.cancelEditing()
            withAnimation(Motion.layout) { model.expand(nil) }
            stage.openings += 1
        } else {
            onDismiss()
        }
    }
}
