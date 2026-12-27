import CoreGraphics
import Foundation
import Testing
@testable import DotoCore

/// The real desk: a 1440p display on the left whose right edge partly touches a laptop display.
let external = Display(id: 1, frame: CGRect(x: 0, y: 0, width: 2560, height: 1440),
                       visible: CGRect(x: 0, y: 60, width: 2560, height: 1349))
let laptop = Display(id: 2, frame: CGRect(x: 2560, y: 0, width: 1512, height: 982),
                     visible: CGRect(x: 2560, y: 0, width: 1512, height: 950))

private let wall = CGPoint(x: 4071.5, y: 500)        // right edge of the laptop, nothing beyond
private let shared = CGPoint(x: 2555, y: 500)        // right edge of the external, laptop beyond
private let middle = CGPoint(x: 3000, y: 500)

private func tracker() -> EdgeTracker { EdgeTracker(displays: [external, laptop]) }

private func openTracker() -> EdgeTracker {
    var t = tracker()
    t.pointer(wall, at: 0)
    t.tick(at: 0.06)
    t.clickRing(at: 0.1)
    return t
}

private func isPeeking(_ t: EdgeTracker) -> Bool { if case .peeking = t.phase { true } else { false } }
private func isOpen(_ t: EdgeTracker) -> Bool { if case .open = t.phase { true } else { false } }

@Suite struct PanelGeometryTests {
    /// If the panel ever opened without the pointer inside it, it would close at once.
    @Test func panelAlwaysCoversTheRingThatOpenedIt() {
        for display in [external, laptop] {
            for y in stride(from: display.frame.minY - 50, through: display.frame.maxY + 50, by: 7) {
                let ring = PanelGeometry.ringRect(on: display, y: y)
                let panel = PanelGeometry.panelRect(on: display, y: ring.midY)
                #expect(ring.width == 44 && panel.contains(ring), "y=\(y) on display \(display.id)")
                #expect(display.visible.contains(panel), "y=\(y) on display \(display.id)")
            }
        }
    }

    @Test func panelIsCentredUnlessTheRingPullsIt() {
        let centred = PanelGeometry.panelRect(on: external, y: external.visible.midY)
        #expect(centred.midY == external.visible.midY)
        #expect(centred.height == 860)
        #expect(PanelGeometry.panelRect(on: external, y: external.visible.midY + 200) == centred)
        #expect(PanelGeometry.panelRect(on: external, y: 1300).midY > centred.midY)
    }

    @Test func panelShrinksToFitAShortDisplay() {
        let small = Display(id: 9, frame: CGRect(x: 0, y: 0, width: 1280, height: 720), visible: CGRect(x: 0, y: 0, width: 1280, height: 690))
        #expect(PanelGeometry.panelRect(on: small, y: 300).height == CGFloat(666))
    }

    @Test func aDockOnTheRightIsNotCovered() {
        let docked = Display(id: 9, frame: CGRect(x: 0, y: 0, width: 1512, height: 982), visible: CGRect(x: 0, y: 0, width: 1432, height: 950))
        #expect(PanelGeometry.panelRect(on: docked, y: 400).maxX == CGFloat(1420))
    }

    @Test func theLastPointsBesideTheEdgeStayFreeForScrollBars() {
        #expect(laptop.frame.maxX - PanelGeometry.ringRect(on: laptop, y: 500).maxX == 14)
    }
}

@Suite struct EdgeRevealTests {
    @Test func restingOnAWallRevealsTheRingAtThePointer() {
        var t = tracker()
        t.pointer(wall, at: 0)
        #expect(t.phase == .hidden)
        #expect(t.deadline == 0.06)
        t.tick(at: 0.06)
        #expect(t.phase == .peeking(.init(display: laptop, y: 500)))
    }

    @Test func crossingToTheNextDisplayRevealsNothing() {
        var t = tracker()
        t.pointer(CGPoint(x: 2540, y: 500), at: 0)
        t.pointer(shared, at: 0.01)
        t.tick(at: 0.15)
        #expect(t.phase == .hidden, "the ring flashed on the way across")
        t.pointer(CGPoint(x: 2570, y: 500), at: 0.16)
        t.tick(at: 5)
        #expect(t.phase == .hidden)
        #expect(t.deadline == nil)
    }

    @Test func restingOnASharedEdgeStillWorks() {
        var t = tracker()
        t.pointer(shared, at: 0)
        t.tick(at: 0.22)
        #expect(t.phase == .peeking(.init(display: external, y: 500)))
    }

    /// Above the laptop the external display's edge is a real wall, so it uses the 3 pt strip.
    @Test func theSameEdgeIsAWallWhereNothingIsBeyondIt() {
        var t = tracker()
        t.pointer(CGPoint(x: 2555, y: 1200), at: 0)
        t.tick(at: 1)
        #expect(t.phase == .hidden)
        t.pointer(CGPoint(x: 2559.5, y: 1200), at: 2)
        t.tick(at: 2.06)
        #expect(isPeeking(t))
    }

    @Test(arguments: [CGFloat(5), 39, 943, 981.5, 982]) func cornersAreIgnored(y: CGFloat) {
        var t = tracker()
        t.pointer(CGPoint(x: 4071.5, y: y), at: 0)
        t.tick(at: 1)
        #expect(t.phase == .hidden)
    }

    @Test func draggingAScrollBarAtTheEdgeRevealsNothing() {
        var t = tracker()
        t.pointer(wall, buttonDown: true, at: 0)
        t.tick(at: 1)
        #expect(t.phase == .hidden)
    }

    @Test func dwellRestartsAfterLeavingTheStrip() {
        var t = tracker()
        t.pointer(wall, at: 0)
        t.pointer(middle, at: 0.04)
        t.pointer(wall, at: 0.05)
        t.tick(at: 0.08)
        #expect(t.phase == .hidden)
    }

    @Test func ringFollowsAlongTheEdgeAndFreezesOnApproach() {
        var t = tracker()
        t.pointer(wall, at: 0)
        t.tick(at: 0.06)
        t.pointer(CGPoint(x: 4071.5, y: 620), at: 0.2)
        #expect(t.phase == .peeking(.init(display: laptop, y: 620)))
        t.pointer(CGPoint(x: 4040, y: 610), at: 0.3)
        #expect(t.phase == .peeking(.init(display: laptop, y: 620)))
    }

    @Test func ringHidesOnceThePointerHasGone() {
        var t = tracker()
        t.pointer(wall, at: 0)
        t.tick(at: 0.06)
        t.pointer(middle, at: 1)
        #expect(isPeeking(t))
        t.tick(at: 1.35)
        #expect(t.phase == .hidden)
    }

    @Test func greetingShowsTheRingThenLeaves() {
        var t = tracker()
        t.pointer(middle, at: 0)
        t.greet(on: laptop, for: 2.5, at: 0)
        t.pointer(CGPoint(x: 3001, y: 500), at: 1)
        #expect(isPeeking(t))
        t.tick(at: 2.5)
        t.tick(at: 2.9)
        #expect(t.phase == .hidden)
    }
}

@Suite struct PanelClosingTests {
    @Test func clickingTheRingOpensThePanelUnderThePointer() {
        let t = openTracker()
        guard case .open(let open) = t.phase else { Issue.record("not open"); return }
        #expect(open.panel == PanelGeometry.panelRect(on: laptop, y: 500))
    }

    @Test func clickingWithoutARingDoesNothing() {
        var t = tracker()
        t.clickRing(at: 0)
        #expect(t.phase == .hidden)
    }

    @Test func movingClearlyAwayClosesAlmostAtOnce() {
        var t = openTracker()
        let left = PanelGeometry.panelRect(on: laptop, y: 500).minX
        t.pointer(CGPoint(x: left + 5, y: 500), at: 1)
        t.pointer(CGPoint(x: left - 25, y: 500), at: 1.04)
        #expect(isOpen(t))
        #expect(abs((t.deadline ?? 0) - 1.16) < 0.001)
        t.tick(at: 1.16)
        #expect(t.phase == .hidden)
    }

    @Test func slippingJustOutsideIsForgiven() {
        var t = openTracker()
        let left = PanelGeometry.panelRect(on: laptop, y: 500).minX
        t.pointer(CGPoint(x: left - 10, y: 500), at: 1)
        t.tick(at: 1.3)
        #expect(isOpen(t))
        t.pointer(CGPoint(x: left + 10, y: 500), at: 1.35)
        t.tick(at: 9)
        #expect(isOpen(t))
        t.pointer(CGPoint(x: left - 10, y: 500), at: 10)
        t.tick(at: 10.4)
        #expect(t.phase == .hidden)
    }

    @Test func theGapBetweenPanelAndEdgeCountsAsInside() {
        var t = openTracker()
        t.pointer(wall, at: 1)
        t.tick(at: 9)
        #expect(isOpen(t))
    }

    @Test func aDragThatStartedInsideNeverCloses() {
        var t = openTracker()
        t.pointer(CGPoint(x: 4000, y: 500), buttonDown: true, at: 1)
        t.pointer(middle, buttonDown: true, at: 1.1)
        t.tick(at: 8)
        #expect(isOpen(t))
        t.pointer(middle, at: 8.1)
        t.tick(at: 8.22)
        #expect(t.phase == .hidden)
    }

    @Test func aPressInAnotherWindowClosesAtOnce() {
        var t = openTracker()
        t.pointer(CGPoint(x: 4000, y: 500), at: 1)
        t.pointer(middle, at: 1.05)
        t.pointer(middle, buttonDown: true, at: 1.06)
        #expect(t.phase == .hidden)
    }

    @Test func anOpenMenuKeepsThePanel() {
        var t = openTracker()
        t.setMenuOpen(true, at: 1)
        t.pointer(middle, at: 1.1)
        t.tick(at: 9)
        #expect(isOpen(t))
        t.setMenuOpen(false, at: 9)
        t.tick(at: 9.12)
        #expect(t.phase == .hidden)
    }

    @Test func comingBackWhileItSlidesAwayReopensIt() {
        var t = openTracker()
        t.pointer(CGPoint(x: 4000, y: 500), at: 1)
        t.pointer(middle, at: 2)
        t.tick(at: 2.12)
        t.pointer(CGPoint(x: 3900, y: 500), at: 2.3)
        #expect(isOpen(t))
    }

    @Test func comingBackLaterDoesNotReopenIt() {
        var t = openTracker()
        t.pointer(CGPoint(x: 4000, y: 500), at: 1)
        t.pointer(middle, at: 2)
        t.tick(at: 2.12)
        t.pointer(CGPoint(x: 3900, y: 500), at: 3)
        #expect(t.phase == .hidden)
    }

    @Test func escapeDoesNotBounceBackWhileThePointerRests() {
        var t = openTracker()
        t.pointer(wall, at: 1)
        t.dismiss()
        #expect(t.phase == .hidden)
        t.pointer(CGPoint(x: 4071.5, y: 505), at: 1.1)
        t.tick(at: 5)
        #expect(t.phase == .hidden)
        t.pointer(middle, at: 6)
        t.pointer(wall, at: 7)
        t.tick(at: 7.06)
        #expect(isPeeking(t))
    }

    @Test func summonedPanelWaitsForThePointerToVisit() {
        var t = tracker()
        t.pointer(middle, at: 0)
        t.summon(on: laptop, at: 1)
        t.pointer(CGPoint(x: 2900, y: 400), at: 5)
        t.tick(at: 20)
        #expect(isOpen(t))
        t.pointer(CGPoint(x: 3900, y: 500), at: 21)
        t.pointer(middle, at: 22)
        t.tick(at: 22.12)
        #expect(t.phase == .hidden)
    }

    @Test func unpluggingTheDisplayHidesEverything() {
        var t = openTracker()
        t.displays = [external]
        #expect(t.phase == .hidden)
        #expect(t.deadline == nil)
    }
}

/// Random pointer walks. Specific tests cover the cases I thought of; this looks for the ones I did not.
@Suite struct EdgeTrackerFuzzTests {
    @Test(arguments: 0..<40) func invariantsHoldOnRandomWalks(seed: UInt64) {
        var rng = SplitMix(state: seed)
        var t = tracker()
        var now = 0.0
        var outsideSince: Double?
        var down = false
        var (reveals, opens, closes) = (0, 0, 0)
        for step in 0..<3000 {
            let before = t.phase
            // Half the points land near the right edges, where all the behaviour is.
            let x: CGFloat = switch Int.random(in: 0..<4, using: &rng) {
            case 0: .random(in: 4060...4072, using: &rng)
            case 1: .random(in: 2545...2562, using: &rng)
            case 2: .random(in: 3650...4072, using: &rng)
            default: .random(in: 0...4072, using: &rng)
            }
            let p = CGPoint(x: x, y: .random(in: 0...1440, using: &rng))
            if Int.random(in: 0..<12, using: &rng) == 0 { down.toggle() }
            t.pointer(p, buttonDown: down, at: now)
            if case .hidden = before, isPeeking(t) { #expect(!down, "revealed during a drag, step \(step)") }
            if case .open(let open) = t.phase, !down {
                let hot = CGRect(x: open.panel.minX, y: open.panel.minY, width: open.display.frame.maxX - open.panel.minX, height: open.panel.height)
                outsideSince = hot.contains(p) ? nil : (outsideSince ?? now)
            } else { outsideSince = nil }
            // A click can only land on the ring, so go there first.
            if case .peeking(let peek) = t.phase, !down, Int.random(in: 0..<5, using: &rng) == 0 {
                let ring = PanelGeometry.ringRect(on: peek.display, y: peek.y)
                t.pointer(CGPoint(x: ring.midX, y: ring.midY), at: now)
                t.clickRing(at: now)
                #expect(isOpen(t))
                outsideSince = nil
            }
            // Let time pass, firing the deadline the way the app's timer does.
            let until = now + .random(in: 0.001...0.3, using: &rng)
            while let deadline = t.deadline, deadline <= until {
                #expect(deadline >= now - 0.002, "deadline in the past, step \(step)")
                now = max(now, deadline)
                t.tick(at: now)
                if t.deadline == deadline { Issue.record("deadline did not advance, step \(step)"); return }
            }
            now = until
            switch (before, t.phase) {
            case (.hidden, .peeking): reveals += 1
            case (.peeking, .open): opens += 1
            case (.open, .hidden): closes += 1
            default: break
            }
            if let since = outsideSince, isOpen(t) {
                #expect(now - since < 0.41, "still open \(now - since)s after leaving, step \(step)")
            }
        }
        // Without this the walk could pass by never doing anything.
        #expect(reveals > 20 && opens > 10 && closes > 10, "reveals \(reveals), opens \(opens), closes \(closes)")
    }
}

struct SplitMix: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

/// How the panel leaves depends on how the pointer left.
@Suite struct ExitSpeedTests {
    private let edge = PanelGeometry.panelRect(on: laptop, y: 500).minX

    /// Moves left from inside the panel at `speed`, one sample every 16 ms, and reports when it closed.
    private func leave(at speed: CGFloat, from start: TimeInterval = 1) -> (tracker: EdgeTracker, delay: TimeInterval, closed: TimeInterval) {
        var t = openTracker()
        var (x, now, left) = (edge + 60, start, TimeInterval?.none)
        t.pointer(CGPoint(x: x, y: 500), at: now - 0.5)
        t.pointer(CGPoint(x: x, y: 500), at: now)
        while isOpen(t), now < start + 3 {
            now += 0.016
            x -= speed * 0.016
            if x < edge, left == nil { left = now }
            if let deadline = t.deadline, deadline < now {
                t.tick(at: deadline)
                if !isOpen(t) { return (t, deadline - (left ?? now), deadline) }
            }
            t.pointer(CGPoint(x: x, y: 500), at: now)
        }
        return (t, now - (left ?? now), now)
    }

    @Test func aFlingClosesAlmostAtOnce() {
        let fling = leave(at: 5000)
        #expect(!isOpen(fling.tracker))
        #expect(fling.delay <= 0.04)
        #expect(abs(fling.tracker.exitSpeed - 5000) < 500)
    }

    @Test func aCalmExitStillGetsTheLongerPause() {
        let calm = leave(at: 600)
        #expect(!isOpen(calm.tracker))
        #expect(calm.delay >= 0.12)
        #expect(calm.tracker.exitSpeed < 1000)
    }

    /// Overshooting the border by a few points is a slip, however fast it was.
    @Test func aFastSlipThatStopsBesideThePanelDoesNotClose() {
        var t = openTracker()
        t.pointer(CGPoint(x: edge + 80, y: 500), at: 1)
        t.pointer(CGPoint(x: edge - 10, y: 500), at: 1.016)
        t.pointer(CGPoint(x: edge - 10, y: 500), at: 1.2)
        #expect(isOpen(t))
        t.pointer(CGPoint(x: edge + 10, y: 500), at: 1.3)
        t.tick(at: 5)
        #expect(isOpen(t))
    }

    @Test func aFlingThatTurnsBackReopensThePanel() {
        let fling = leave(at: 5000)
        var t = fling.tracker
        t.pointer(CGPoint(x: edge + 50, y: 500), at: fling.closed + 0.15)
        #expect(isOpen(t))
    }

    /// A pointer that rested sends no events, so the first one after a rest must not look like a crawl or a leap.
    @Test func restingBeforeAFlingDoesNotSlowIt() {
        var t = openTracker()
        t.pointer(CGPoint(x: edge + 60, y: 500), at: 1)
        for (x, time) in [(edge + 20, 9.0), (edge - 60, 9.016), (edge - 140, 9.032)] { t.pointer(CGPoint(x: x, y: 500), at: time) }
        t.tick(at: 9.06)
        #expect(!isOpen(t))
        #expect(t.exitSpeed > 4000)
    }

    @Test func escLeavesWithoutSpeed() {
        let fling = leave(at: 5000)
        var t = fling.tracker
        t.pointer(CGPoint(x: edge + 50, y: 500), at: fling.closed + 0.1)
        t.dismiss()
        #expect(t.exitSpeed == 0)
    }

    @Test func thePanelRemembersTheHeightOfItsRing() {
        guard case .open(let open) = openTracker().phase else { return #expect(Bool(false)) }
        #expect(open.origin == 500)
    }
}
