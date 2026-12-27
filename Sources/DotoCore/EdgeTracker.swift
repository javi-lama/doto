import CoreGraphics
import Foundation

/// Decides when the ring shows, and when the panel opens and closes.
///
/// Pure: pointer positions and times go in, a `phase` comes out. When `deadline` is set, the owner
/// calls `tick` at that time, because a resting pointer sends no events.
public struct EdgeTracker: Sendable {
    public struct Peek: Equatable, Sendable {
        public var display: Display
        public var y: CGFloat
    }

    public struct Open: Equatable, Sendable {
        public var display: Display
        public var panel: CGRect
        /// The height the ring was at, which is where the panel grows from.
        public var origin: CGFloat
        /// False for a panel opened from Spotlight, until the pointer visits it.
        public var hasEntered: Bool

        /// The panel plus the gap between it and the screen edge.
        var hotArea: CGRect {
            CGRect(x: panel.minX, y: panel.minY, width: display.frame.maxX - panel.minX, height: panel.height)
        }
    }

    public enum Phase: Equatable, Sendable {
        case hidden
        case peeking(Peek)
        case open(Open)
    }

    enum Tuning {
        static let wallStrip: CGFloat = 3
        static let wallDwell = 0.06
        /// Wider and slower where another display continues past the edge, so crossing over does nothing.
        static let sharedStrip: CGFloat = 12
        static let sharedDwell = 0.22
        static let cornerGuard: CGFloat = 40
        static let ringLinger = 0.35
        static let ringReach: CGFloat = 20
        static let nearMargin: CGFloat = 20
        static let nearLinger = 0.4
        static let farLinger = 0.12
        /// Nobody flings the pointer out by accident, so waiting would only read as lag.
        static let flingLinger = 0.02
        static let flingSpeed: CGFloat = 2200
        /// How far back to look when measuring speed.
        static let speedWindow = 0.03
        static let reopenWindow = 0.3
        /// Timers may fire a hair early.
        static let slack = 0.001
    }

    private struct Edge: Equatable {
        var display: Display
        var isShared: Bool
        var dwell: TimeInterval { isShared ? Tuning.sharedDwell : Tuning.wallDwell }
    }

    public private(set) var phase: Phase = .hidden
    /// When to call `tick` next, if the pointer stays still.
    public private(set) var deadline: TimeInterval?

    public var displays: [Display] {
        didSet {
            let current: Display? = switch phase {
            case .hidden: nil
            case .peeking(let peek): peek.display
            case .open(let open): open.display
            }
            if displays != oldValue, let current, !displays.contains(current) { hide() }
        }
    }

    /// How fast the pointer left the panel that is closing, in points per second. Zero when it was not the pointer.
    public private(set) var exitSpeed: CGFloat = 0

    private var point = CGPoint(x: -1, y: -1)
    /// Recent positions, oldest first.
    private var trail: [(point: CGPoint, at: TimeInterval)] = []
    private var pressOrigin: CGPoint?
    private var isMenuOpen = false
    private var armed: (edge: Edge, since: TimeInterval)?
    /// After Esc, the pointer must leave the strip before it can reveal the ring again.
    private var mustLeaveStrip = false
    private var leftAt: TimeInterval?
    private var greetsUntil: TimeInterval?
    private var justClosed: (open: Open, at: TimeInterval)?

    public init(displays: [Display]) {
        self.displays = displays
    }

    // MARK: Input

    public mutating func pointer(_ position: CGPoint, buttonDown: Bool = false, at now: TimeInterval) {
        point = position
        // A resting pointer sends nothing, so the last position before a rest still held until just now.
        if let last = trail.last, now - last.at > Tuning.speedWindow { trail = [(last.point, now - 0.016)] }
        trail.removeAll { now - $0.at > Tuning.speedWindow }
        trail.append((position, now))
        if !buttonDown {
            pressOrigin = nil
        } else if pressOrigin == nil {
            pressOrigin = position
        }
        update(at: now)
    }

    public mutating func tick(at now: TimeInterval) {
        update(at: now)
    }

    public mutating func clickRing(at now: TimeInterval) {
        guard case .peeking(let peek) = phase else { return }
        show(.open(Open(display: peek.display, panel: PanelGeometry.panelRect(on: peek.display, y: peek.y), origin: peek.y, hasEntered: false)))
        update(at: now)
    }

    /// Opens the panel without the pointer, e.g. when doto is launched again from Spotlight.
    public mutating func summon(on display: Display, at now: TimeInterval) {
        show(.open(Open(display: display, panel: PanelGeometry.panelRect(on: display, y: display.visible.midY), origin: display.visible.midY, hasEntered: false)))
        update(at: now)
    }

    /// Shows the ring for a moment at launch, so it is clear that doto is running and where it lives.
    public mutating func greet(on display: Display, for seconds: TimeInterval, at now: TimeInterval) {
        show(.peeking(Peek(display: display, y: display.visible.midY)))
        greetsUntil = now + seconds
        update(at: now)
    }

    public mutating func dismiss() {
        exitSpeed = 0
        hide()
        mustLeaveStrip = true
    }

    public mutating func setMenuOpen(_ open: Bool, at now: TimeInterval) {
        isMenuOpen = open
        update(at: now)
    }

    // MARK: Transitions

    private mutating func show(_ next: Phase) {
        phase = next
        deadline = nil
        armed = nil
        leftAt = nil
        greetsUntil = nil
        justClosed = nil
    }

    private mutating func hide() { show(.hidden) }

    private mutating func update(at now: TimeInterval) {
        deadline = nil
        switch phase {
        case .hidden: updateHidden(at: now)
        case .peeking(let peek): updatePeek(peek, at: now)
        case .open(let open): updateOpen(open, at: now)
        }
    }

    private mutating func updateHidden(at now: TimeInterval) {
        if let closed = justClosed {
            if now - closed.at >= Tuning.reopenWindow {
                justClosed = nil
            } else if pressOrigin == nil, closed.open.hotArea.contains(point) {
                show(.open(closed.open))
                return
            }
        }
        guard let edge = edge(at: point) else {
            armed = nil
            mustLeaveStrip = false
            return
        }
        guard pressOrigin == nil, !mustLeaveStrip else {
            armed = nil
            return
        }
        if armed?.edge != edge { armed = (edge, now) }
        guard let armed else { return }
        if now - armed.since >= edge.dwell - Tuning.slack {
            show(.peeking(Peek(display: edge.display, y: point.y)))
        } else {
            deadline = armed.since + edge.dwell
        }
    }

    private mutating func updatePeek(_ peek: Peek, at now: TimeInterval) {
        if let greetsUntil, now < greetsUntil - Tuning.slack, !isMenuOpen {
            if edge(at: point)?.display != peek.display {
                deadline = greetsUntil
                return
            }
        }
        greetsUntil = nil
        if let edge = edge(at: point), edge.display == peek.display {
            leftAt = nil
            if pressOrigin == nil { phase = .peeking(Peek(display: peek.display, y: point.y)) }
            return
        }
        let ring = PanelGeometry.ringRect(on: peek.display, y: peek.y).insetBy(dx: -Tuning.ringReach, dy: -Tuning.ringReach)
        let reach = CGRect(x: ring.minX, y: ring.minY, width: peek.display.frame.maxX - ring.minX, height: ring.height)
        if isMenuOpen || reach.contains(point) {
            leftAt = nil
            return
        }
        close(after: Tuning.ringLinger, at: now)
    }

    private mutating func updateOpen(_ open: Open, at now: TimeInterval) {
        if open.hotArea.contains(point) {
            leftAt = nil
            exitSpeed = 0
            if !open.hasEntered {
                var entered = open
                entered.hasEntered = true
                phase = .open(entered)
            }
            return
        }
        if isMenuOpen {
            leftAt = nil
            return
        }
        if let pressOrigin {
            // A drag from inside (selecting text, reordering) keeps the panel; a press elsewhere means the user moved on.
            if open.hotArea.contains(pressOrigin) { leftAt = nil } else { hide() }
            return
        }
        guard open.hasEntered else { return }
        exitSpeed = max(exitSpeed, speed)
        let isNear = open.hotArea.insetBy(dx: -Tuning.nearMargin, dy: -Tuning.nearMargin).contains(point)
        if close(after: isNear ? Tuning.nearLinger : exitSpeed >= Tuning.flingSpeed ? Tuning.flingLinger : Tuning.farLinger, at: now) {
            justClosed = (open, now)
        }
    }

    private var speed: CGFloat {
        guard let first = trail.first, let last = trail.last, last.at - first.at >= 0.004 else { return 0 }
        return hypot(last.point.x - first.point.x, last.point.y - first.point.y) / (last.at - first.at)
    }

    /// Hides once the pointer has been away for `linger`; until then, asks for a tick.
    @discardableResult
    private mutating func close(after linger: TimeInterval, at now: TimeInterval) -> Bool {
        let since = leftAt ?? now
        if now - since >= linger - Tuning.slack {
            hide()
            return true
        }
        leftAt = since
        deadline = since + linger
        return false
    }

    // MARK: Edges

    private func edge(at p: CGPoint) -> Edge? {
        guard let display = displays.first(where: { $0.frame.minX <= p.x && p.x <= $0.frame.maxX && $0.frame.minY <= p.y && p.y <= $0.frame.maxY && !startsNextDisplay(p, after: $0) }) else { return nil }
        let frame = display.frame
        guard p.y > frame.minY + Tuning.cornerGuard, p.y < frame.maxY - Tuning.cornerGuard else { return nil }
        let beyond = CGPoint(x: frame.maxX + 1, y: p.y)
        let isShared = displays.contains { $0.id != display.id && $0.frame.contains(beyond) }
        let strip = isShared ? Tuning.sharedStrip : Tuning.wallStrip
        return p.x >= frame.maxX - strip ? Edge(display: display, isShared: isShared) : nil
    }

    /// A point exactly on a shared border belongs to the display on the right.
    private func startsNextDisplay(_ p: CGPoint, after display: Display) -> Bool {
        p.x == display.frame.maxX && displays.contains { $0.id != display.id && $0.frame.contains(p) }
    }
}
