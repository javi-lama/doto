import AppKit
import DotoCore
import SwiftUI

enum Theme {
    static let surface = colour(\.surface)
    static let ink = colour(\.ink)
    static let quiet = colour(\.quiet)
    static let accent = colour(\.accent)
    static let onAccent = colour(\.onAccent)
    static let danger = colour(\.danger)
    static let sky = colour(\.sky)
    static let pink = colour(\.pink)
    static let wash = accent.opacity(Palette.washOpacity)
    /// Progress, and the edge of what is active.
    static let spectrum = LinearGradient(colors: [sky, accent, pink], startPoint: .leading, endPoint: .trailing)
    /// Done, and the main button. No light blue here: a white tick would be lost on it.
    static let done = LinearGradient(colors: [accent, pink], startPoint: .topLeading, endPoint: .bottomTrailing)
    /// Lighter than the panel in light mode, so the pink behind it stays clean.
    static let field = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? NSColor(white: 1, alpha: 0.06) : NSColor(white: 1, alpha: 0.7)
    })

    static let title = Font.system(size: 15, weight: .semibold)
    static let body = Font.system(size: 13.5)
    static let small = Font.system(size: 12)
    static let figure = Font.system(size: 12, weight: .medium).monospacedDigit()

    private static func colour(_ part: KeyPath<Palette, RGB> & Sendable) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            let rgb = (isDark ? Palette.dark : Palette.light)[keyPath: part]
            return NSColor(srgbRed: rgb.red, green: rgb.green, blue: rgb.blue, alpha: 1)
        })
    }
}

/// Springs, so anything can be interrupted midway. Critically damped, except the ring: the pointer
/// arrives at the edge with speed, and the ring answers with a little of its own.
enum Motion {
    static let open = Animation.spring(response: 0.34, dampingFraction: 1)
    static let close = Animation.spring(response: 0.3, dampingFraction: 1)
    /// A pointer that left fast takes the panel with it: the slide starts at speed instead of from rest,
    /// and spends its time settling. The speed is capped, or the panel would simply vanish.
    static func leaving(at speed: CGFloat) -> Animation {
        speed < 600 ? close : .interpolatingSpring(duration: 0.5, bounce: 0, initialVelocity: min(speed / 900, 4))
    }
    /// For small marks that answer a click.
    static let pop = Animation.spring(response: 0.3, dampingFraction: 0.6)
    static let ring = Animation.spring(response: 0.32, dampingFraction: 0.74)
    static let layout = Animation.spring(response: 0.34, dampingFraction: 1)
    static let press = Animation.spring(response: 0.18, dampingFraction: 1)
    static let hover = Animation.easeOut(duration: 0.12)
}

struct PressStyle: ButtonStyle {
    var scale = 0.92
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? scale : 1)
            .animation(Motion.press, value: configuration.isPressed)
    }
}

/// What an icon does when the pointer arrives: a hint of what the button does.
enum IconMotion {
    case still, back, rewind, shake, hop
}

/// A round icon button that shows its target on hover.
struct IconButton: View {
    let symbol: String
    let label: String
    var size: CGFloat = 28
    var hoverColour = Theme.accent
    var motion = IconMotion.still
    let action: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: size * 0.46, weight: .medium))
                .foregroundStyle(isHovered ? hoverColour : Theme.quiet)
                .modifier(IconMove(motion: reduceMotion ? .still : motion, isHovered: isHovered))
                .frame(width: size, height: size)
                .background(Circle().fill(hoverColour.opacity(isHovered ? 0.1 : 0)).scaleEffect(isHovered || reduceMotion ? 1 : 0.6))
                .contentShape(Circle())
        }
        .buttonStyle(PressStyle(scale: 0.86))
        .onHover { isHovered = $0 }
        .animation(Motion.hover, value: isHovered)
        .help(label)
        .accessibilityLabel(label)
    }
}

private struct IconMove: ViewModifier {
    let motion: IconMotion
    let isHovered: Bool
    @State private var arrivals = 0

    func body(content: Content) -> some View {
        Group {
            switch motion {
            case .still: content
            case .back: content.offset(x: isHovered ? -2 : 0)
            // One full turn back in time; returning is invisible, since a full turn looks like none.
            case .rewind: content.rotationEffect(.degrees(Double(arrivals) * -360))
            case .shake: content.keyframeAnimator(initialValue: 0.0, trigger: arrivals) { $0.rotationEffect(.degrees($1), anchor: .top) } keyframes: { _ in
                CubicKeyframe(-11, duration: 0.08)
                CubicKeyframe(9, duration: 0.09)
                CubicKeyframe(-4, duration: 0.09)
                CubicKeyframe(0, duration: 0.1)
            }
            case .hop: content.keyframeAnimator(initialValue: 0.0, trigger: arrivals) { $0.offset(y: $1) } keyframes: { _ in
                CubicKeyframe(-3, duration: 0.1)
                SpringKeyframe(0, duration: 0.25, spring: .bouncy)
            }
            }
        }
        .animation(motion == .rewind ? .spring(response: 0.5, dampingFraction: 0.9) : Motion.pop, value: motion == .rewind ? arrivals : isHovered ? 1 : 0)
        .onChange(of: isHovered) { if isHovered { arrivals += 1 } }
    }
}

/// Dots in the three colours, thrown outward once each time `trigger` changes.
struct Burst: View {
    let trigger: Int
    var count = 6
    var reach: CGFloat = 20
    var dot: CGFloat = 3.5
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private struct Flight { var distance = 0.0, fade = 0.0 }

    var body: some View {
        ForEach(0..<count, id: \.self) { index in
            Circle()
                .fill([Theme.sky, Theme.accent, Theme.pink][index % 3])
                .frame(width: dot, height: dot)
                .keyframeAnimator(initialValue: Flight(), trigger: reduceMotion ? 0 : trigger) { dot, flight in
                    // Every other dot flies a little less far, so it does not look like a clock face.
                    dot.scaleEffect(0.4 + 0.6 * flight.fade)
                        .opacity(flight.fade)
                        .offset(x: reach * flight.distance * (index.isMultiple(of: 2) ? 1 : 0.76))
                } keyframes: { _ in
                    KeyframeTrack(\.distance) {
                        LinearKeyframe(0.4, duration: 0.01)
                        LinearKeyframe(1, duration: 0.42, timingCurve: .easeOut)
                    }
                    KeyframeTrack(\.fade) {
                        LinearKeyframe(1, duration: 0.01)
                        LinearKeyframe(1, duration: 0.18)
                        LinearKeyframe(0, duration: 0.24)
                    }
                }
                .rotationEffect(.degrees(Double(index) / Double(count) * 360 - 75))
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// Draws a strikethrough from the first letter to the last, across as many lines as there are.
struct Strike: TextRenderer, Animatable {
    var progress: Double
    var colour: Color
    var animatableData: Double {
        get { progress }
        set { progress = newValue }
    }

    func draw(layout: Text.Layout, in context: inout GraphicsContext) {
        for line in layout { context.draw(line) }
        var left = layout.reduce(0) { $0 + $1.typographicBounds.width } * progress
        for line in layout where left > 0 {
            let bounds = line.typographicBounds
            let y = bounds.origin.y - (bounds.ascent - bounds.descent) * 0.36
            var stroke = Path()
            stroke.move(to: CGPoint(x: bounds.origin.x, y: y))
            stroke.addLine(to: CGPoint(x: bounds.origin.x + min(left, bounds.width), y: y))
            context.stroke(stroke, with: .color(colour), lineWidth: 1)
            left -= bounds.width
        }
    }
}

/// How a row leaves: it shrinks and blurs away toward the edge of the screen.
struct Vanish: ViewModifier {
    let isGone: Bool

    func body(content: Content) -> some View {
        content
            .scaleEffect(isGone ? 0.92 : 1, anchor: .trailing)
            .blur(radius: isGone ? 5 : 0)
            .offset(x: isGone ? 28 : 0)
            .opacity(isGone ? 0 : 1)
    }
}

extension AnyTransition {
    @MainActor static let vanish = AnyTransition.modifier(active: Vanish(isGone: true), identity: Vanish(isGone: false))
    /// How a new row arrives: up from the field it was typed in.
    @MainActor static let rise = AnyTransition.opacity.combined(with: .offset(y: 22)).combined(with: .scale(scale: 0.96, anchor: .bottom))
}
