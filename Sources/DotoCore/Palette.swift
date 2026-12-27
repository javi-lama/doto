/// A colour in sRGB, each channel from 0 to 1.
public struct RGB: Equatable, Sendable {
    public let red, green, blue: Double

    public init(_ hex: UInt32) {
        self.init(red: Double(hex >> 16 & 0xFF) / 255, green: Double(hex >> 8 & 0xFF) / 255, blue: Double(hex & 0xFF) / 255)
    }

    init(red: Double, green: Double, blue: Double) {
        self.red = red
        self.green = green
        self.blue = blue
    }

    /// This colour laid over another.
    func over(_ base: RGB, opacity: Double) -> RGB {
        func mix(_ top: Double, _ bottom: Double) -> Double { top * opacity + bottom * (1 - opacity) }
        return RGB(red: mix(red, base.red), green: mix(green, base.green), blue: mix(blue, base.blue))
    }
}

/// Neutral surfaces and one violet. Violet always means "done" or "act here".
public struct Palette: Sendable {
    public let surface, ink, quiet, accent, onAccent, danger: RGB

    /// How much of the surface covers the glass behind it.
    public static let surfaceOpacity = 0.9
    /// Tint behind the focused row.
    public static let washOpacity = 0.07

    public static let light = Palette(
        surface: RGB(0xFFFFFF), ink: RGB(0x1B1822), quiet: RGB(0x57525F),
        accent: RGB(0x5B21D6), onAccent: RGB(0xFFFFFF), danger: RGB(0xA3171B)
    )
    public static let dark = Palette(
        surface: RGB(0x16131D), ink: RGB(0xF1EDF9), quiet: RGB(0xB3AEC0),
        accent: RGB(0xBFA8FF), onAccent: RGB(0x21104F), danger: RGB(0xFF9C94)
    )
}
