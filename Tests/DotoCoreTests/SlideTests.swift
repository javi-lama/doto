import Foundation
import Testing
@testable import DotoCore

@Suite struct SlideTests {
    /// Steps the spring's equation of motion in tiny increments, to check the formula against physics.
    private func simulated(from: Double, velocity: Double, to target: Double, spring: Slide.Spring, for time: Double) -> Double {
        let w = 2 * Double.pi / spring.response
        var (x, v) = (from, velocity)
        let dt = 1e-5
        for _ in 0..<Int((time / dt).rounded()) {
            v += (w * w * (target - x) - 2 * spring.damping * w * v) * dt
            x += v * dt
        }
        return x
    }

    @Test(arguments: [Slide.Spring(response: 0.34), Slide.Spring(response: 0.75), Slide.Spring(response: 0.32, damping: 0.74)])
    func itMovesLikeASpring(spring: Slide.Spring) {
        var slide = Slide()
        slide.go(to: 1, spring, at: 10)
        for time in [0.0, 0.03, 0.1, 0.2, 0.4] {
            #expect(abs(slide.value(at: 10 + time) - simulated(from: 0, velocity: 0, to: 1, spring: spring, for: time)) < 0.001)
        }
    }

    @Test func turningBackHalfwayKeepsPlaceAndSpeed() {
        var slide = Slide()
        slide.go(to: 1, .init(response: 0.34), at: 0)
        let before = slide
        slide.go(to: 0, .init(response: 0.75), at: 0.08)
        #expect(abs(slide.value(at: 0.08) - before.value(at: 0.08)) < 1e-9)
        let step = 1e-5
        let speedBefore = (before.value(at: 0.08) - before.value(at: 0.08 - step)) / step
        let speedAfter = (slide.value(at: 0.08 + step) - slide.value(at: 0.08)) / step
        #expect(speedBefore > 3)
        #expect(abs(speedAfter - speedBefore) < 0.05)
        let expected = simulated(from: before.value(at: 0.08), velocity: speedBefore, to: 0, spring: .init(response: 0.75), for: 0.2)
        #expect(abs(slide.value(at: 0.28) - expected) < 0.002)
    }

    @Test func itIsOverOnlyWhenNothingVisibleIsLeft() {
        for spring in [Slide.Spring(response: 0.34), .init(response: 0.75), .init(response: 0.32, damping: 0.74)] {
            var slide = Slide()
            slide.go(to: 1, spring, at: 0)
            for extra in stride(from: 0.0, to: 1, by: 0.01) { #expect(abs(slide.value(at: slide.end + extra) - 1) <= 0.0051) }
            #expect(slide.end < 1.2)
        }
        #expect(Slide().end == 0)
    }

    @Test func framesStartWhereItIsAndEndExactlyAtRest() {
        var slide = Slide()
        slide.go(to: 1, .init(response: 0.34), at: 5)
        let frames = slide.frames(perSecond: 120)
        #expect(frames.first == 0)
        #expect(frames.last == 1)
        #expect(zip(frames, frames.dropFirst()).allSatisfy { abs($1 - $0) < 0.08 })
        #expect(frames.count > 30 && frames.count < 150)
    }
}
