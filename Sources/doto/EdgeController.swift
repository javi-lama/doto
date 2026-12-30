import AppKit
import DotoCore

/// Feeds the pointer to the `EdgeTracker` and shows whatever it decides.
@MainActor final class EdgeController {
    private let model: AppModel
    private var tracker = EdgeTracker(displays: EdgeController.displays())
    private let ring: RingWindow
    private let panel: PanelWindow
    private var clickMonitors: [Any] = []
    /// Hears every pointer move, so it exists only while the tracker needs that. Each move would wake doto.
    private var moveMonitors: [Any] = []
    private var tripwires: [Tripwire] = []
    private var deadlineTimer: Timer?
    private var pollTimer: Timer?
    private var lastPoll = CGPoint.zero

    #if DEBUG
    /// Lets the test script drive the app without moving the real pointer.
    var fakePointer: (position: CGPoint, isDown: Bool)?
    #endif

    init(model: AppModel) {
        self.model = model
        ring = RingWindow(model: model)
        panel = PanelWindow(model: model)
    }

    func start() {
        ring.onClick = { [weak self] in self?.update { $0.clickRing(at: $1) } }
        panel.onContentHeight = { [weak self] height in self?.update { $0.setPanelHeight(height, at: $1) } }
        panel.onDismiss = { [weak self] in self?.update { tracker, _ in tracker.dismiss() } }

        // Clicks are rare enough to always hear.
        clickMonitors = monitor([.leftMouseDown, .leftMouseUp, .rightMouseDown, .rightMouseUp])
        setTripwires()

        let centre = NotificationCenter.default
        centre.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { 
                self?.update { tracker, _ in tracker.displays = Self.displays() }
                self?.setTripwires()
                self?.readPointer()
            }
        }
        centre.addObserver(forName: NSMenu.didBeginTrackingNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.update { $0.setMenuOpen(true, at: $1) } }
        }
        centre.addObserver(forName: NSMenu.didEndTrackingNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.update { $0.setMenuOpen(false, at: $1) }
                self?.panel.menuDidClose()
            }
        }

        #if DEBUG
        DebugDriver.attach(to: self)
        #endif
        readPointer()
        guard let display = tracker.home else { return }
        panel.warmUp(PanelGeometry.panelRect(on: display, y: display.visible.midY, height: PanelGeometry.panelMinHeight), on: display)
        update { $0.greet(on: display, for: 2.5, at: $1) }
    }

    func summon() {
        // The last known position may be old.
        readPointer()
        update { $0.summon(on: self.displayWithPointer(), at: $1) }
    }

    func saveBeforeQuitting() {
        model.panelDidClose()
    }

    // MARK: Pointer

    /// Mouse events need no permission. Global covers other apps' windows, local covers ours.
    private func monitor(_ events: NSEvent.EventTypeMask) -> [Any] {
        let global = NSEvent.addGlobalMonitorForEvents(matching: events) { [weak self] _ in
            MainActor.assumeIsolated {
                #if DEBUG
                self?.trace("event")
                #endif
                self?.readPointer()
            }
        }
        let local = NSEvent.addLocalMonitorForEvents(matching: events) { [weak self] event in
            MainActor.assumeIsolated { self?.readPointer() }
            return event
        }
        return [global, local].compactMap { $0 }
    }

    private func setTripwires() {
        tripwires.forEach { $0.close() }
        tripwires = tracker.tripwires.map { strip in Tripwire(strip) { [weak self] in self?.readPointer() } }
    }

    var isListening: Bool { !moveMonitors.isEmpty }

    private func listenIfNeeded() {
        guard tracker.needsEveryMove != isListening else { return }
        if isListening {
            moveMonitors.forEach(NSEvent.removeMonitor)
            moveMonitors = []
        } else {
            moveMonitors = monitor([.mouseMoved, .leftMouseDragged, .rightMouseDragged])
        }
    }

    func readPointer() {
        var position = NSEvent.mouseLocation
        var isDown = NSEvent.pressedMouseButtons != 0
        #if DEBUG
        if let fakePointer { (position, isDown) = fakePointer }
        #endif
        update { $0.pointer(position, buttonDown: isDown, at: $1) }
        panel.pointerMoved(to: position, isDown: isDown)
    }

    #if DEBUG
    private var samples = 0
    private func trace(_ note: String) {
        guard DebugDriver.isTracing else { return }
        samples += 1
        if note != "event" || samples % 100 == 1 { print("TRACE \(note) samples=\(samples)"); fflush(stdout) }
    }
    #endif

    private func update(_ change: (inout EdgeTracker, TimeInterval) -> Void) {
        let before = tracker.phase
        // Work on a copy, so a closure that also reads `tracker` is not a memory access conflict.
        var next = tracker
        change(&next, ProcessInfo.processInfo.systemUptime)
        tracker = next
        if tracker.phase != before {
            show(tracker.phase, after: before)
            #if DEBUG
            trace("\(tracker.phase)".prefix(90).description)
            #endif
        }
        scheduleTick()
        listenIfNeeded()
    }

    private func show(_ phase: EdgeTracker.Phase, after before: EdgeTracker.Phase) {
        switch phase {
        case .hidden:
            ring.hide()
            panel.hide()
        case .peeking(let peek):
            panel.hide()
            if case .hidden = before { model.ringWillShow() }
            ring.show(PanelGeometry.ringRect(on: peek.display, y: peek.y), on: peek.display)
        case .open(let open):
            ring.hide()
            if case .open(let previous) = before, previous.display == open.display {
                if previous.panel != open.panel { panel.resize(to: open.panel, on: open.display) }
                break
            }
            panel.show(open.panel, on: open.display, from: open.origin)
        }
        if phase == .hidden {
            pollTimer?.invalidate()
            pollTimer = nil
        } else if pollTimer == nil {
            poll(after: 0.1)
        }
    }

    /// While something is on screen, also checks the pointer on a timer, in case an event never reaches us.
    /// Less often while the pointer rests, which is most of the time a panel is open.
    private func poll(after seconds: TimeInterval) {
        pollTimer = Self.timer(after: seconds) { [weak self] in
            guard let self else { return }
            let position = NSEvent.mouseLocation
            let isResting = position == lastPoll
            lastPoll = position
            readPointer()
            if tracker.phase != .hidden { poll(after: isResting ? 0.5 : 0.1) }
        }
        pollTimer?.tolerance = seconds / 5
    }

    private func scheduleTick() {
        deadlineTimer?.invalidate()
        deadlineTimer = tracker.deadline.map { deadline in
            Self.timer(after: max(0, deadline - ProcessInfo.processInfo.systemUptime)) { [weak self] in
                self?.update { $0.tick(at: $1) }
            }
        }
    }

    /// Runs in every run loop mode, so it also fires while a menu is open.
    private static func timer(after seconds: TimeInterval, _ work: @escaping @MainActor () -> Void) -> Timer {
        let timer = Timer(timeInterval: seconds, repeats: false) { _ in MainActor.assumeIsolated { work() } }
        RunLoop.main.add(timer, forMode: .common)
        return timer
    }

    // MARK: Displays

    private static func displays() -> [Display] {
        #if DEBUG
        if DebugDriver.isOn { return DebugDriver.displays }
        #endif
        return realDisplays()
    }

    /// The main display comes first. `NSScreen.main` is another thing: the screen with the keyboard.
    static func realDisplays() -> [Display] {
        NSScreen.screens.map { screen in
            let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber
            return Display(id: number?.uint32Value ?? 0, frame: screen.frame, visible: screen.visibleFrame)
        }
    }

    private func displayWithPointer() -> Display {
        var position = NSEvent.mouseLocation
        #if DEBUG
        if let fakePointer { position = fakePointer.position }
        #endif
        return tracker.displays.first { $0.frame.insetBy(dx: -1, dy: -1).contains(position) }
            ?? tracker.home
            ?? Display(id: 0, frame: .zero, visible: .zero)
    }
}
