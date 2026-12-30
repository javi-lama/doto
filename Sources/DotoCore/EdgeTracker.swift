import CoreGraphics
import Foundation

/// Decides when the ring shows, and when the panel opens and closes.
///
/// The ring lives on the right edge of the main display, called home here. Where another display continues
/// past that edge nothing stops the pointer, so one that comes from home and halts just beyond counts too.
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

        /// Where the pointer counts as inside: the panel, plus any space it gave up under the pointer by shrinking.
        var reach: CGRect

        init(display: Display, panel: CGRect, origin: CGFloat, hasEntered: Bool = false) {
            (self.display, self.panel, self.origin, self.hasEntered) = (display, panel, origin, hasEntered)
            reach = panel
        }

        /// The reach plus the gap between it and the screen edge.
        var hotArea: CGRect { Self.toEdge(reach, of: display) }
        var panelArea: CGRect { Self.toEdge(panel, of: display) }

        private static func toEdge(_ rect: CGRect, of display: Display) -> CGRect {
            CGRect(x: rect.minX, y: rect.minY, width: display.frame.maxX - rect.minX, height: rect.height)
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
        /// How far past a shared edge a push may end. A pointer on its way elsewhere is through this in less than the dwell.
        static let landing: CGFloat = 150
        static let landingDwell = 0.1
        static let cornerGuard: CGFloat = 40
        static let ringLinger = 0.35
        /// Long enough to see the ring from the next display and come back.
        static let ringLingerAway = 0.8
        static let ringReach: CGFloat = 20
        static let nearMargin: CGFloat = 20
        static let nearLinger = 0.4
        static let farLinger = 0.08
        /// About as long as the panel stays in sight while it leaves.
        static let reopenWindow = 0.5
        /// Timers may fire a hair early.
        static let slack = 0.001
    }

    /// Where the pointer is at the edge: against a wall, just before the next display, or just past it.
    private enum Edge {
        case wall, shared, beyond

        var dwell: TimeInterval {
            switch self {
            case .wall: Tuning.wallDwell
            case .shared: Tuning.sharedDwell
            case .beyond: Tuning.landingDwell
            }
        }
    }

    public private(set) var phase: Phase = .hidden
    /// When to call `tick` next, if the pointer stays still.
    public private(set) var deadline: TimeInterval?

    /// The strip along home's right edge, a little wider than where the ring is revealed, and the landings past it.
    /// While `needsEveryMove` is false, the owner may report only when the pointer enters or leaves one of these.
    public var tripwires: [CGRect] { strip.map { [$0] + landings } ?? [] }

    /// Whether the next pointer move could change anything.
    public var needsEveryMove: Bool {
        // Looser than the strip: a pointer at the very border must not count as gone once it has crossed.
        phase != .hidden || justClosed != nil || isPastEdge || strip?.insetBy(dx: -2, dy: -2).contains(point) == true
    }

    /// The main display first, as macOS lists them.
    public var displays: [Display] {
        didSet {
            measure()
            let current: Display? = switch phase {
            case .hidden: nil
            case .peeking(let peek): peek.display
            case .open(let open): open.display
            }
            if displays != oldValue, let current, !displays.contains(current) { hide() }
        }
    }

    public var home: Display? { displays.first }
    private var strip: CGRect?
    /// Where a pointer lands when it overshoots home's right edge. One for each display there, since a window
    /// may not show on two.
    private var landings: [CGRect] = []

    /// The height the panel's content needs.
    private var panelHeight = PanelGeometry.panelMinHeight

    private var point = CGPoint(x: -1, y: -1)
    /// Tells a push past the edge from work on the display beyond it.
    private var cameFromHome = false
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
        measure()
    }

    // MARK: Input

    public mutating func pointer(_ position: CGPoint, buttonDown: Bool = false, at now: TimeInterval) {
        point = position
        if !buttonDown {
            pressOrigin = nil
        } else if pressOrigin == nil {
            pressOrigin = position
        }
        if isHome {
            cameFromHome = true
        } else if buttonDown || !isOnLanding {
            cameFromHome = false
        }
        update(at: now)
    }

    public mutating func tick(at now: TimeInterval) {
        update(at: now)
    }

    public mutating func clickRing(at now: TimeInterval) {
        guard case .peeking(let peek) = phase else { return }
        show(.open(Open(display: peek.display, panel: PanelGeometry.panelRect(on: peek.display, y: peek.y, height: panelHeight), origin: peek.y)))
        update(at: now)
    }

    /// Opens the panel without the pointer, e.g. when doto is launched again from Spotlight.
    public mutating func summon(on display: Display, at now: TimeInterval) {
        show(.open(Open(display: display, panel: PanelGeometry.panelRect(on: display, y: display.visible.midY, height: panelHeight), origin: display.visible.midY)))
        update(at: now)
    }

    /// Shows the ring for a moment at launch, so it is clear that doto is running and where it lives.
    public mutating func greet(on display: Display, for seconds: TimeInterval, at now: TimeInterval) {
        show(.peeking(Peek(display: display, y: display.visible.midY)))
        greetsUntil = now + seconds
        update(at: now)
    }

    public mutating func dismiss() {
        hide()
        // Elsewhere there is nothing to leave, and leaving might never be reported.
        mustLeaveStrip = edge != nil
    }

    /// Call when the content's height changes, open or not.
    public mutating func setPanelHeight(_ height: CGFloat, at now: TimeInterval) {
        panelHeight = height
        guard case .open(let open) = phase else { return }
        phase = .open(fitted(open))
        update(at: now)
    }

    private func fitted(_ open: Open) -> Open {
        var next = open
        next.panel = PanelGeometry.resized(open.panel, to: panelHeight, on: open.display)
        next.reach = open.reach.union(next.panel)
        return next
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

    private mutating func hide() {
        show(.hidden)
        // Past the edge the same push may not bring the ring back.
        if !isHome { cameFromHome = false }
    }

    private mutating func update(at now: TimeInterval) {
        deadline = nil
        switch phase {
        case .hidden: updateHidden(at: now)
        case .peeking(let peek): updatePeek(peek, at: now)
        case .open(let open): updateOpen(open, at: now)
        }
    }

    private mutating func updateHidden(at now: TimeInterval) {
        defer {
            // Stop waiting for a return even if the pointer never moves again.
            if let closed = justClosed { deadline = min(deadline ?? .infinity, closed.at + Tuning.reopenWindow) }
        }
        if let closed = justClosed {
            if now - closed.at >= Tuning.reopenWindow - Tuning.slack {
                justClosed = nil
            } else if pressOrigin == nil, closed.open.hotArea.contains(point) {
                show(.open(fitted(closed.open)))
                return
            }
        }
        guard let home, let edge else {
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
            show(.peeking(Peek(display: home, y: point.y)))
            // Past the edge the ring starts its wait at once, even if the pointer never moves again.
            update(at: now)
        } else {
            deadline = armed.since + edge.dwell
        }
    }

    private mutating func updatePeek(_ peek: Peek, at now: TimeInterval) {
        if let greetsUntil, now < greetsUntil - Tuning.slack, !isMenuOpen {
            if edge == nil {
                deadline = greetsUntil
                return
            }
        }
        greetsUntil = nil
        if let edge {
            if pressOrigin == nil { phase = .peeking(Peek(display: peek.display, y: point.y)) }
            // Past the edge the ring follows the pointer, but does not wait for ever.
            if edge != .beyond {
                leftAt = nil
                return
            }
        }
        let ring = PanelGeometry.ringRect(on: peek.display, y: peek.y).insetBy(dx: -Tuning.ringReach, dy: -Tuning.ringReach)
        let reach = CGRect(x: ring.minX, y: ring.minY, width: peek.display.frame.maxX - ring.minX, height: ring.height)
        if isMenuOpen || reach.contains(point) {
            leftAt = nil
            return
        }
        close(after: isHome ? Tuning.ringLinger : Tuning.ringLingerAway, at: now)
    }

    private mutating func updateOpen(_ open: Open, at now: TimeInterval) {
        if open.hotArea.contains(point) {
            leftAt = nil
            var inside = open
            inside.hasEntered = true
            if open.panelArea.contains(point) { inside.reach = open.panel }
            if inside != open { phase = .open(inside) }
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
        let isNear = open.hotArea.insetBy(dx: -Tuning.nearMargin, dy: -Tuning.nearMargin).contains(point) || edge == .beyond
        if close(after: isNear ? Tuning.nearLinger : Tuning.farLinger, at: now) {
            justClosed = (open, now)
            deadline = now + Tuning.reopenWindow
        }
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

    private var isHome: Bool { home?.frame.contains(point) == true }
    private var isPastEdge: Bool { cameFromHome && isOnLanding }
    private var isOnLanding: Bool { landings.contains { $0.contains(point) } }

    private mutating func measure() {
        guard let frame = home?.frame else { return (strip, landings) = (nil, []) }
        let beyond = CGRect(x: frame.maxX, y: frame.minY, width: Tuning.landing, height: frame.height)
        landings = displays.dropFirst().map { $0.frame.intersection(beyond) }.filter { !$0.isEmpty }
        let width = (landings.isEmpty ? Tuning.wallStrip : Tuning.sharedStrip) + 2
        strip = CGRect(x: frame.maxX - width, y: frame.minY, width: width, height: frame.height)
    }

    private var edge: Edge? {
        guard let frame = home?.frame, point.y > frame.minY + Tuning.cornerGuard, point.y < frame.maxY - Tuning.cornerGuard else { return nil }
        // A point exactly on a shared border belongs to the display on the right.
        if isOnLanding { return isPastEdge ? .beyond : nil }
        guard frame.minX <= point.x, point.x <= frame.maxX else { return nil }
        let isShared = landings.contains { $0.minY <= point.y && point.y < $0.maxY }
        guard point.x >= frame.maxX - (isShared ? Tuning.sharedStrip : Tuning.wallStrip) else { return nil }
        return isShared ? .shared : .wall
    }
}
