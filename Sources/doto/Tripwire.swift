import AppKit

/// An invisible strip along a screen edge. macOS watches the pointer for it, so doto sleeps until it is touched.
/// It ignores the mouse, so clicks and scroll bars underneath work as if it were not there.
final class Tripwire: NSPanel {
    init(_ strip: CGRect, onTouch: @escaping () -> Void) {
        super.init(contentRect: strip, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        level = .statusBar
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        ignoresMouseEvents = true
        let sensor = Sensor(frame: CGRect(origin: .zero, size: strip.size))
        sensor.onTouch = onTouch
        sensor.addTrackingArea(NSTrackingArea(rect: sensor.bounds, options: [.mouseEnteredAndExited, .activeAlways, .enabledDuringMouseDrag], owner: sensor))
        contentView = sensor
        setFrame(strip, display: false)
        orderFrontRegardless()
    }

    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }

    private final class Sensor: NSView {
        var onTouch: () -> Void = {}
        override func mouseEntered(with event: NSEvent) { onTouch() }
    }
}
