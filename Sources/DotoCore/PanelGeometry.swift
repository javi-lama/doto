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
    public static let panelMaxHeight: CGFloat = 860
    static let ringClearance: CGFloat = 40

    /// The ring, centred on `y` but kept clear of the menu bar and Dock.
    public static func ringRect(on display: Display, y: CGFloat) -> CGRect {
        let area = display.visible
        let centre = min(max(y, area.minY + ringClearance), area.maxY - ringClearance)
        return CGRect(x: area.maxX - ringInset - ringSize, y: centre - ringSize / 2, width: ringSize, height: ringSize)
    }

    /// The panel, centred on the display and moved only as far as needed to cover the ring at `y`.
    public static func panelRect(on display: Display, y: CGFloat) -> CGRect {
        let area = display.visible.insetBy(dx: 0, dy: panelMargin)
        let height = min(area.height, panelMaxHeight)
        let ring = ringRect(on: display, y: y)
        let cover = (ring.maxY - height)...ring.minY
        let centred = area.midY - height / 2
        let bottom = min(max(centred, cover.lowerBound), cover.upperBound)
        return CGRect(
            x: area.maxX - panelMargin - panelWidth,
            y: min(max(bottom, area.minY), area.maxY - height),
            width: panelWidth,
            height: height
        )
    }
}
