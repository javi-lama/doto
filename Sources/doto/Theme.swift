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
    static let wash = accent.opacity(Palette.washOpacity)
    static let field = ink.opacity(0.05)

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

/// A round icon button that shows its target on hover.
struct IconButton: View {
    let symbol: String
    let label: String
    var size: CGFloat = 28
    var hoverColour = Theme.ink
    let action: () -> Void
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: size * 0.46, weight: .medium))
                .foregroundStyle(isHovered ? hoverColour : Theme.quiet)
                .frame(width: size, height: size)
                .background(Circle().fill(Theme.ink.opacity(isHovered ? 0.07 : 0)))
                .contentShape(Circle())
        }
        .buttonStyle(PressStyle())
        .onHover { isHovered = $0 }
        .animation(Motion.hover, value: isHovered)
        .help(label)
        .accessibilityLabel(label)
    }
}
