import Foundation

/// One value moving on a spring: 0 is off stage, 1 is on stage.
///
/// The whole movement is known when it starts, so macOS can play it without doto drawing any frames.
/// A new target starts from the current place and speed, so turning back halfway stays smooth.
public struct Slide: Equatable, Sendable {
    public struct Spring: Equatable, Sendable {
        public var response: Double
        /// 1 never overshoots; less does.
        public var damping: Double

        public init(response: Double, damping: Double = 1) {
            (self.response, self.damping) = (response, damping)
        }
    }

    public private(set) var target = 0.0
    /// When it started, and when what is left to move can no longer be seen.
    public private(set) var start: TimeInterval = 0
    public private(set) var end: TimeInterval = 0
    /// Distance from the target and speed at the start.
    private var offset = 0.0
    private var speed = 0.0
    private var spring = Spring(response: 1)

    /// Half a percent is about two points of the panel's way, all of it beyond the screen edge or at rest.
    private static let rest = 0.005

    public init() {}

    public mutating func go(to next: Double, _ spring: Spring, at now: TimeInterval) {
        let (value, speed) = state(at: now)
        (offset, self.speed, target, self.spring, start) = (value - next, speed, next, spring, now)
        end = now + duration
    }

    public func value(at time: TimeInterval) -> Double { state(at: time).value }

    /// Evenly spaced values from start to end. The last one is the target itself.
    public func frames(perSecond rate: Double) -> [Double] {
        let count = max(1, Int(((end - start) * rate).rounded(.up)))
        return (0..<count).map { value(at: start + (end - start) * Double($0) / Double(count)) } + [target]
    }

    private var frequency: Double { 2 * .pi / spring.response }

    private func state(at time: TimeInterval) -> (value: Double, speed: Double) {
        let t = max(0, time - start), w = frequency, z = spring.damping
        guard z < 1 else {
            let b = speed + w * offset
            let fade = exp(-w * t)
            return (target + (offset + b * t) * fade, (b - w * (offset + b * t)) * fade)
        }
        let swing = w * (1 - z * z).squareRoot()
        let b = (speed + z * w * offset) / swing
        let (c, s, fade) = (cos(swing * t), sin(swing * t), exp(-z * w * t))
        let x = offset * c + b * s
        return (target + x * fade, ((b * swing * c - offset * swing * s) - z * w * x) * fade)
    }

    /// The last moment it is further than `rest` from its target.
    private var duration: TimeInterval {
        let limit = spring.response * 4, step = 1.0 / 240
        var last = 0.0
        for t in stride(from: 0, through: limit, by: step) where abs(state(at: start + t).value - target) > Self.rest { last = t + step }
        return last
    }
}
