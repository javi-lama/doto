#if DEBUG
import AppKit
import DotoCore
import SwiftUI

/// Lets a script drive a debug build: a fake pointer for the edge, real events for doto's own windows,
/// and captures of those windows only. Compiled out of release builds.
///
/// Positions in windows are points from the top left. In the panel's window they count from 40 points
/// above and left of the panel, wherever on the display it is.
@MainActor enum DebugDriver {
    private static let mode = ProcessInfo.processInfo.environment["DOTO_DRIVE"]
    static let isOn = mode != nil
    /// DOTO_DRIVE=onscreen shows the windows for real, the only way to see the glass over a backdrop.
    static let isOnScreen = mode == "onscreen"
    /// DOTO_TRACE=1 reports what the real pointer causes.
    static let isTracing = ProcessInfo.processInfo.environment["DOTO_TRACE"] != nil

    /// Two displays side by side, far below the real ones, so nothing appears on screen.
    static let displays = isOnScreen ? EdgeController.realDisplays() : [
        Display(id: 1, frame: CGRect(x: 0, y: -9000, width: 2560, height: 1440), visible: CGRect(x: 0, y: -8940, width: 2560, height: 1349)),
        Display(id: 2, frame: CGRect(x: 2560, y: -9000, width: 1512, height: 982), visible: CGRect(x: 2560, y: -9000, width: 1512, height: 950)),
    ]

    static func attach(to edge: EdgeController) {
        guard isOn else { return }
        edge.fakePointer = (CGPoint(x: 600, y: -8400), false)
        NotificationCenter.default.addObserver(forName: NSMenu.didBeginTrackingNotification, object: nil, queue: nil) { note in
            nonisolated(unsafe) let opened = note.object as? NSMenu
            MainActor.assumeIsolated { menu = opened }
        }
        NotificationCenter.default.addObserver(forName: NSMenu.didEndTrackingNotification, object: nil, queue: nil) { _ in
            MainActor.assumeIsolated { menu = nil }
        }
        DistributedNotificationCenter.default().addObserver(forName: .init("doto.drive"), object: nil, queue: .main) { [weak edge] note in
            let command = note.object as? String ?? ""
            MainActor.assumeIsolated { if let edge { run(command, on: edge) } }
        }
    }

    private static var window: EdgeWindow? {
        let shown = NSApp.windows.compactMap { $0 as? EdgeWindow }.filter(\.isVisible)
        return shown.first { $0 is PanelWindow } ?? shown.first
    }

    private static func run(_ command: String, on edge: EdgeController) {
        let words = command.split(separator: " ", maxSplits: 1).map(String.init)
        guard let verb = words.first else { return }
        let rest = words.count > 1 ? words[1] : ""
        let numbers = rest.split(separator: " ").compactMap { Double($0) }
        switch verb {
        case "pointer" where numbers.count >= 2:
            print("POINTER", rest, ProcessInfo.processInfo.systemUptime); fflush(stdout)
            edge.fakePointer = (CGPoint(x: numbers[0], y: numbers[1]), rest.hasSuffix("down"))
            edge.readPointer()
        case "click" where numbers.count == 2:
            mouse(.leftMouseDown, numbers)
            mouse(.leftMouseUp, numbers)
        case "hover" where numbers.count == 2: hover(numbers)
        case "down" where numbers.count == 2: mouse(.leftMouseDown, numbers)
        case "drag" where numbers.count == 2: mouse(.leftMouseDragged, numbers)
        case "up" where numbers.count == 2: mouse(.leftMouseUp, numbers)
        case "press" where numbers.count == 2: openMenu(.leftMouseDown, numbers)
        case "rpress" where numbers.count == 2: openMenu(.rightMouseDown, numbers)
        case "menu":
            print("MENU", menu.map { $0.items.map { $0.isSeparatorItem ? "-" : $0.title + ($0.state == .on ? " (on)" : "") }.joined(separator: "|") } ?? "none")
            if menu != nil {
                let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
                for w in windows where w["kCGWindowOwnerPID"] as? Int32 == getpid() { print("WINDOW", w["kCGWindowLayer"] ?? "", w["kCGWindowBounds"] ?? "") }
            }
            fflush(stdout)
        case "pick":
            guard let menu, let index = menu.items.firstIndex(where: { $0.title == rest }) else { return print("NO ITEM \(rest)") }
            menu.cancelTrackingWithoutAnimation()
            menu.performActionForItem(at: index)
        case "boxes":
            // How many text fields could hold the cursor now.
            func count(_ view: NSView) -> Int { ((view as? NSTextField)?.isEnabled == true ? 1 : 0) + view.subviews.map(count).reduce(0, +) }
            print("BOXES", window?.contentView.map(count) ?? 0)
            fflush(stdout)
        case "closemenu": menu?.cancelTrackingWithoutAnimation()
        case "access":
            access.reduceMotion = rest.contains("motion")
            access.reduceTransparency = rest.contains("transparency")
            access.moreContrast = rest.contains("contrast")
        case "speech":
            // Builds the elements, as a screen reader's first question would.
            NSApp.accessibilitySetValue(true, forAttribute: .init(rawValue: "AXEnhancedUserInterface"))
            if let view = window?.contentView { describe(view, depth: 0) }
            fflush(stdout)
        case "scroll" where numbers.count == 1:
            // Turns the wheel over the longest list. Reports how far down it is and how far it can go.
            func lists(in view: NSView) -> [NSScrollView] { (view as? NSScrollView).map { [$0] } ?? view.subviews.flatMap(lists) }
            guard let window, let content = window.contentView else { return }
            let list = lists(in: content).max { ($0.documentView?.frame.height ?? 0) < ($1.documentView?.frame.height ?? 0) }
            guard let list else { return }
            let wheel = Wheel()
            (wheel.target, wheel.place, wheel.lines) = (window, list.convert(CGPoint(x: list.bounds.midX, y: list.bounds.midY), to: nil), numbers[0])
            window.sendEvent(wheel)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                print("SCROLL", Int(list.contentView.bounds.minY.rounded()), "of", Int(((list.documentView?.frame.height ?? 0) - list.contentView.bounds.height).rounded())); fflush(stdout)
            }
        case "type": rest.forEach { key(String($0), code: 0) }
        case "return": key("\r", code: 36)
        case "esc": key("\u{1B}", code: 53)
        case "cmd": key(rest, code: 0, flags: .command)
        case "capscmd": key(rest, code: 0, flags: [.command, .capsLock])
        case "paste":
            // Same path as ⌘V, without touching the user's clipboard.
            (window?.firstResponder as? NSTextView)?.insertText(rest.replacing("\\n", with: "\n"), replacementRange: NSRange(location: NSNotFound, length: 0))
        case "look": NSApp.appearance = NSAppearance(named: rest == "dark" ? .darkAqua : .aqua)
        case "shot": capture(to: rest)
        case "film": film(into: rest)
        case "backdrop": showBackdrop(rest)
        case "keys":
            // Stands in for the next key press: which window would get it?
            print("KEYS", NSApp.keyWindow.map { String(describing: type(of: $0)) } ?? "other app", "visible=\(window != nil)")
            fflush(stdout)
        case "status":
            let shown = NSApp.windows.filter { $0 is EdgeWindow && $0.isVisible }.map { "\(type(of: $0)) \(NSStringFromRect($0.frame)) key=\($0.isKeyWindow)" }
            let editor = window?.firstResponder as? NSTextView
            print("TEXT", editor?.string ?? "-", editor.map { NSStringFromRange($0.selectedRange()) } ?? "")
            if let panel = window as? PanelWindow { print("PANEL", Int(panel.stage.top), Int(panel.stage.height), "of", Int(panel.frame.height - 80), "clicks=\(!panel.ignoresMouseEvents)") }
            print("LISTENING", edge.isListening)
            print("STATUS \(rest) active=\(NSApp.isActive)", shown, "focus=\(window?.firstResponder.map { String(describing: type(of: $0)) } ?? "none")")
            fflush(stdout)
        default: print("UNKNOWN \(command)")
        }
    }

    private static func mouse(_ type: NSEvent.EventType, _ point: [Double]) {
        guard let window else { return }
        let location = CGPoint(x: point[0], y: window.frame.height - point[1] - (window is PanelWindow ? window.stage.top : 0))
        let event = NSEvent.mouseEvent(with: type, location: location, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: type == .leftMouseUp ? 0 : 1)
        if let event { NSApp.sendEvent(event) }
    }

    /// A made-up scroll event has no window, and SwiftUI ignores those.
    private final class Wheel: NSEvent {
        var (target, place, lines) = (NSWindow?.none, CGPoint.zero, 0.0)
        override var type: NSEvent.EventType { .scrollWheel }
        override var window: NSWindow? { target }
        override var windowNumber: Int { target?.windowNumber ?? 0 }
        override var locationInWindow: NSPoint { place }
        override var timestamp: TimeInterval { ProcessInfo.processInfo.systemUptime }
        override var modifierFlags: NSEvent.ModifierFlags { [] }
        override var scrollingDeltaX: CGFloat { 0 }
        override var scrollingDeltaY: CGFloat { lines * 10 }
        override var deltaX: CGFloat { 0 }
        override var deltaY: CGFloat { lines }
        override var deltaZ: CGFloat { 0 }
        override var hasPreciseScrollingDeltas: Bool { true }
        override var phase: NSEvent.Phase { [] }
        override var momentumPhase: NSEvent.Phase { [] }
        override var isDirectionInvertedFromDevice: Bool { false }
        override var cgEvent: CGEvent? { nil }
    }

    private static weak var menu: NSMenu?

    /// A menu runs its own event loop until it closes. Starting it from a timer keeps the main queue,
    /// and with it the next command, running meanwhile. The menu takes the button's release, so none is sent.
    private static func openMenu(_ down: NSEvent.EventType, _ point: [Double]) {
        RunLoop.main.add(Timer(timeInterval: 0, repeats: false) { _ in
            MainActor.assumeIsolated { mouse(down, point) }
        }, forMode: .common)
    }

    /// Accessibility settings for doto alone, leaving the Mac's as they are.
    @Observable final class Access {
        var reduceMotion = false
        var reduceTransparency = false
        var moreContrast = false
    }
    static let access = Access()

    /// What VoiceOver would find, one element per line.
    private static func describe(_ element: Any, depth: Int) {
        // SwiftUI's elements answer the accessibility calls without declaring the protocol.
        guard let element = element as? NSObject, depth < 30 else { return }
        func ask(_ name: String) -> Any? {
            element.responds(to: Selector((name))) ? element.perform(Selector((name)))?.takeUnretainedValue() : nil
        }
        let role = ask("accessibilityRole") as? String ?? "-"
        let words = ["accessibilityLabel", "accessibilityTitle", "accessibilityValue", "accessibilityPlaceholderValue"].compactMap(ask).map { "\($0)" }.filter { !$0.isEmpty }
        let actions = (ask("accessibilityCustomActions") as? [NSAccessibilityCustomAction] ?? []).map(\.name)
        if !["-", "AXGroup", "AXUnknown"].contains(role) || !words.isEmpty { print("SPEECH", role, words, actions) }
        for child in ask("accessibilityChildren") as? [Any] ?? [] { describe(child, depth: depth + 1) }
    }

    private static func hover(_ point: [Double]) {
        guard let window, let view = window.contentView else { return }
        let location = CGPoint(x: point[0], y: window.frame.height - point[1] - (window is PanelWindow ? window.stage.top : 0))
        let time = ProcessInfo.processInfo.systemUptime
        for area in view.trackingAreas {
            // A real pointer also leaves. Without that, SwiftUI thinks it never moved and ignores the next hover.
            for type in [NSEvent.EventType.mouseExited, .mouseEntered] {
                let event = NSEvent.enterExitEvent(with: type, location: type == .mouseExited ? CGPoint(x: -1, y: -1) : location, modifierFlags: [], timestamp: time, windowNumber: window.windowNumber, context: nil, eventNumber: 0, trackingNumber: Int(bitPattern: Unmanaged.passUnretained(area).toOpaque()), userData: nil)
                guard let event, let owner = area.owner as? NSResponder else { continue }
                if type == .mouseExited { owner.mouseExited(with: event) } else { owner.mouseEntered(with: event) }
            }
        }
        let moved = NSEvent.mouseEvent(with: .mouseMoved, location: location, modifierFlags: [], timestamp: time, windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 0, pressure: 0)
        if let moved {
            for area in view.trackingAreas { (area.owner as? NSResponder)?.mouseMoved(with: moved) }
            NSApp.sendEvent(moved)
        }
        print("HOVER areas", view.trackingAreas.count)
        fflush(stdout)
    }

    private static func key(_ characters: String, code: UInt16, flags: NSEvent.ModifierFlags = []) {
        guard let window else { return }
        for type in [NSEvent.EventType.keyDown, .keyUp] {
            let event = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil, characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code)
            guard let event else { continue }
            if type == .keyDown, flags.contains(.command) {
                if !window.performKeyEquivalent(with: event) { _ = NSApp.mainMenu?.performKeyEquivalent(with: event) }
            } else {
                window.sendEvent(event)
            }
        }
    }

    private static var backdrop: NSWindow?

    /// Something busy behind the panel, to judge the glass and the text on it.
    private static func showBackdrop(_ kind: String) {
        guard let area = (window ?? NSApp.windows.first { $0 is PanelWindow })?.frame else { return }
        let window = backdrop ?? NSWindow(contentRect: area, styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: Backdrop(kind: kind))
        window.setFrame(area, display: true)
        window.level = .floating
        window.orderFrontRegardless()
        backdrop = window
    }

    /// Captures the panel about every 20 ms for 0.7 s, named by the time passed, to judge motion frame by frame.
    private static func film(into folder: String) {
        let start = ProcessInfo.processInfo.systemUptime
        print("FILM", folder, start)
        let timer = Timer(timeInterval: 0.02, repeats: true) { timer in
            let time = ProcessInfo.processInfo.systemUptime - start
            if time > 0.7 { return timer.invalidate() }
            MainActor.assumeIsolated { capture(to: folder + String(format: "/%04.0f.png", time * 1000), isSmall: true) }
        }
        RunLoop.main.add(timer, forMode: .common)
    }

    /// The Swift overlay no longer exposes this call, but capturing one's own windows still needs no permission.
    private static func capture(to path: String, isSmall: Bool = false) {
        typealias Capture = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?
        guard let window, let symbol = dlsym(dlopen(nil, RTLD_NOW), "CGWindowListCreateImage") else { return }
        var (area, options, id) = (CGRect.null, CGWindowListOption.optionIncludingWindow, UInt32(window.windowNumber))
        if isOnScreen, let backdrop, let primary = NSScreen.screens.first {
            // Measured from the top of the primary display.
            area = CGRect(x: window.frame.minX, y: primary.frame.maxY - window.frame.maxY, width: window.frame.width, height: window.frame.height)
            options = [.optionIncludingWindow, .optionOnScreenAboveWindow]
            id = UInt32(backdrop.windowNumber)
        }
        let image = unsafeBitCast(symbol, to: Capture.self)(area, options.rawValue, id, (isSmall ? CGWindowImageOption.nominalResolution : .bestResolution).rawValue)
        guard let image = image?.takeRetainedValue() else { return print("NO IMAGE") }
        try? NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])?.write(to: URL(filePath: path))
    }
}

/// Applies the driver's accessibility settings to a window's content.
struct DrivenAccess: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var motion
    @Environment(\.accessibilityReduceTransparency) private var transparency
    @Environment(\.colorSchemeContrast) private var contrast

    func body(content: Content) -> some View {
        content
            .environment(\._accessibilityReduceMotion, motion || DebugDriver.access.reduceMotion)
            .environment(\._accessibilityReduceTransparency, transparency || DebugDriver.access.reduceTransparency)
            .environment(\._colorSchemeContrast, DebugDriver.access.moreContrast ? .increased : contrast)
    }
}

private struct Backdrop: View {
    let kind: String

    var body: some View {
        ZStack {
            if kind == "photo" {
                LinearGradient(colors: [.orange, .pink, .blue, .black], startPoint: .topLeading, endPoint: .bottomTrailing)
            } else {
                kind == "darkdoc" ? Color(white: 0.12) : Color.white
                Text(String(repeating: "The quick brown fox jumps over the lazy dog while the five boxing wizards jump quickly past the quiet harbour. ", count: 60))
                    .font(.system(size: 15))
                    .foregroundStyle(kind == "darkdoc" ? .white : .black)
                    .padding(20)
            }
        }
    }
}
#endif
