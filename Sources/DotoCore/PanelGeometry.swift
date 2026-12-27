import CoreGraphics

/// One physical display, in AppKit's global coordinates (origin bottom-left).
public struct Display: Equatable, Sendable, Identifiable {
    public let id: UInt32
    public let frame: CGRect
    /// The part not covered by the menu bar or Dock.
    public let visible: CGRect

    public init(id: UInt32, frame: CGRect, visible: CGRect) {
        self.id = id
        self.frame = frame
        self.visible = visible
    }
}

/// Where the ring and the panel go on a display.
public enum PanelGeometry {
    public static let ringSize: CGFloat = 44
    public static let ringInset: CGFloat = 14
    public static let panelWidth: CGFloat = 372
    public static let panelMargin: CGFloat = 12
    /// A little taller than wide. Below this the panel stops shrinking; above it, it follows its content.
    public static let panelMinHeight: CGFloat = 420
    static let ringClearance: CGFloat = 40

    /// The ring, centred on `y` but kept clear of the menu bar and Dock.
    public static func ringRect(on display: Display, y: CGFloat) -> CGRect {
        let area = display.visible
        let centre = min(max(y, area.minY + ringClearance), area.maxY - ringClearance)
        return CGRect(x: area.maxX - ringInset - ringSize, y: centre - ringSize / 2, width: ringSize, height: ringSize)
    }

    /// Where a panel may be: the display's free area, less a margin above and below.
    public static func panelArea(on display: Display) -> CGRect {
        let area = display.visible.insetBy(dx: 0, dy: panelMargin)
        return CGRect(x: area.maxX - panelMargin - panelWidth, y: area.minY, width: panelWidth, height: area.height)
    }

    /// A panel for content of `height`, centred on the ring at `y` as far as the display allows.
    public static func panelRect(on display: Display, y: CGFloat, height: CGFloat) -> CGRect {
        let area = panelArea(on: display)
        let height = fitted(height, in: area)
        let bottom = ringRect(on: display, y: y).midY - height / 2
        return CGRect(x: area.minX, y: min(max(bottom, area.minY), area.maxY - height), width: area.width, height: height)
    }

    /// The same panel at another height. Its top stays put, unless the bottom would leave the display.
    public static func resized(_ panel: CGRect, to height: CGFloat, on display: Display) -> CGRect {
        let area = panelArea(on: display)
        let height = fitted(height, in: area)
        return CGRect(x: area.minX, y: max(panel.maxY - height, area.minY), width: area.width, height: height)
    }

    private static func fitted(_ height: CGFloat, in area: CGRect) -> CGFloat {
        min(max(height, panelMinHeight), area.height)
    }
}
