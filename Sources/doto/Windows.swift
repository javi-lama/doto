import AppKit
import DotoCore
import SwiftUI

/// What a window tells its content.
@MainActor @Observable final class Stage {
    /// The panel's place in its window, which is as tall as the screen allows so that it never has to resize.
    var top: CGFloat = 0
    var height = PanelGeometry.panelMinHeight
    /// Counts openings, so views can react to each one.
    var openings = 0
}

/// A window whose content slides in from the screen edge. The window itself never moves sideways: it ends at
/// the edge and clips its content, so nothing spills onto a display to the right.
class EdgeWindow: NSPanel {
    let stage = Stage()
    /// The latest decision. The slide follows a moment later.
    fileprivate var isWanted = false
    fileprivate var slide = Slide()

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
        host.wantsLayer = true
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

    fileprivate func enter(_ frame: CGRect, with spring: Slide.Spring) {
        ignoresMouseEvents = false
        if frame != self.frame { setFrame(frame, display: true) }
        // Already in, or on its way: only the place changed.
        guard !isWanted else { return }
        isWanted = true
        contentView?.layoutSubtreeIfNeeded()
        if !isVisible { slide = Slide() }
        play()
        orderFrontRegardless()
        // Start next turn, once the content has settled.
        DispatchQueue.main.async { [self] in
            guard isWanted else { return }
            slide.go(to: 1, spring, at: CACurrentMediaTime())
            play()
        }
    }

    fileprivate func leave(with spring: Slide.Spring) {
        guard isWanted else { return }
        isWanted = false
        // Clicks go to whatever is underneath as soon as it starts to leave.
        ignoresMouseEvents = true
        // Next turn: a window that has just been taken off a real screen and put back does not animate yet.
        // The change would count as finished at once, and the panel would vanish instead of sliding out.
        DispatchQueue.main.async { [self] in
            guard !isWanted else { return }
            slide.go(to: 0, spring, at: CACurrentMediaTime())
            play()
            let leaving = slide
            DispatchQueue.main.asyncAfter(deadline: .now() + slide.end - slide.start) { [weak self] in
                guard let self, !isWanted, slide == leaving else { return }
                orderOut(nil)
            }
        }
    }

    /// How the content looks at a point of the slide, from 0, out of sight, to 1, in place.
    fileprivate func pose(at value: Double) -> CATransform3D { CATransform3DIdentity }

    /// Hands the whole slide to macOS at once. Moving the content with SwiftUI instead lays out every row
    /// again on every frame, which cost most of the CPU doto used.
    private func play() {
        guard let layer = contentView?.layer else { return }
        let values = slide.frames(perSecond: 120)
        let animation = CAKeyframeAnimation(keyPath: Self.fades ? "opacity" : "transform")
        animation.values = values.map { Self.fades ? min(max($0, 0), 1) as Any : NSValue(caTransform3D: pose(at: $0)) }
        animation.duration = max(slide.end - slide.start, 0.001)
        animation.beginTime = layer.convertTime(slide.start, from: nil)
        // The last frame stays, so nothing flashes into place before a slide or after one.
        animation.fillMode = .both
        animation.isRemovedOnCompletion = false
        layer.removeAnimation(forKey: "slide")
        layer.add(animation, forKey: "slide")
    }

    /// With Reduce Motion, slides become fades.
    private static var fades: Bool {
        #if DEBUG
        if DebugDriver.access.reduceMotion { return true }
        #endif
        return NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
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

    override fileprivate func pose(at value: Double) -> CATransform3D {
        CATransform3DMakeTranslation((1 - value) * (PanelGeometry.ringSize + Self.padding + PanelGeometry.ringInset), 0, 0)
    }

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

@MainActor final class HeightRelay {
    var action: (CGFloat) -> Void = { _ in }
}

/// The task column.
final class PanelWindow: EdgeWindow {
    /// Room for the shadow around the panel.
    static let bleed: CGFloat = 40
    var onDismiss: () -> Void = {}
    /// Called with the height the content would like.
    var onContentHeight: (CGFloat) -> Void = { _ in }
    private let model: AppModel
    private var panel = CGRect.zero
    /// The height of the ring that opened the panel. The panel grows from there and returns there.
    private var origin: CGFloat = 0

    init(model: AppModel) {
        self.model = model
        let height = HeightRelay()
        super.init(content: PanelView(model: model, onContentHeight: { height.action($0) }))
        height.action = { [weak self] in self?.onContentHeight($0) }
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
        self.origin = min(max(origin, panel.minY), panel.maxY)
        alphaValue = 1
        place(panel, on: display)
        enter(frame(on: display), with: Motion.open)
        // Takes the keyboard without activating doto, so the user's app stays the active one.
        makeKey()
        stage.openings += 1
    }

    /// Follows a panel whose content changed. Before the slide in there is nothing to see, so nothing to animate.
    func resize(to panel: CGRect, on display: Display) {
        guard isWanted, slide.target == 1 else { return place(panel, on: display) }
        withAnimation(Motion.layout) { place(panel, on: display) }
    }

    override fileprivate func pose(at value: Double) -> CATransform3D {
        let scale = 0.9 + 0.1 * value
        let pivot = CGPoint(x: panel.maxX - frame.minX, y: origin - frame.minY)
        let distance = (1 - value) * (PanelGeometry.panelWidth + PanelGeometry.panelMargin + Self.bleed)
        // In order: bring the pivot to zero, scale, then put it back and slide.
        return CATransform3DConcat(
            CATransform3DConcat(CATransform3DMakeTranslation(-pivot.x, -pivot.y, 0), CATransform3DMakeScale(scale, scale, 1)),
            CATransform3DMakeTranslation(pivot.x + distance, pivot.y, 0)
        )
    }

    private func place(_ panel: CGRect, on display: Display) {
        self.panel = panel
        let top = PanelGeometry.panelArea(on: display).maxY - panel.maxY
        if stage.top != top { stage.top = top }
        if stage.height != panel.height { stage.height = panel.height }
    }

    /// The window is taller than the panel. Clicks above, below and beside the panel belong to whatever is there.
    func pointerMoved(to point: CGPoint, isDown: Bool) {
        guard isWanted, !isDown else { return }
        let isOutside = !panel.contains(point)
        if ignoresMouseEvents != isOutside { ignoresMouseEvents = isOutside }
    }

    /// Draws the panel once, invisibly, so the first real opening is as quick as the rest.
    func warmUp(_ panel: CGRect, on display: Display) {
        place(panel, on: display)
        setFrame(frame(on: display), display: true)
        alphaValue = 0
        ignoresMouseEvents = true
        orderFrontRegardless()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [self] in
            if !isWanted { orderOut(nil) }
            alphaValue = 1
        }
    }

    private func frame(on display: Display) -> CGRect {
        let area = PanelGeometry.panelArea(on: display)
        return CGRect(x: area.minX - Self.bleed, y: area.minY - Self.bleed, width: display.visible.maxX - area.minX + Self.bleed, height: area.height + 2 * Self.bleed)
    }

    func hide() {
        guard isWanted else { return }
        makeFirstResponder(nil)
        // Hand the keyboard back now, not when the slide ends: the next key belongs to the user's app.
        // A window gives it up only by leaving the screen, so leave and return without it.
        orderOut(nil)
        orderFrontRegardless()
        leave(with: Motion.leave)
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
        // Caps Lock must not matter.
        let command = event.modifierFlags.intersection([.command, .shift, .option, .control]) == .command
        switch event.charactersIgnoringModifiers?.lowercased() {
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
