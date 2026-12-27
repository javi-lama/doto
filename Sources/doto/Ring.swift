import DotoCore
import SwiftUI

/// doto's one mark: a number in a circle that fills when done. It is the checkbox in a row, the
/// count of a session, and the icon at the screen edge.
struct Ring: View {
    enum Content: Equatable { case number(Int), symbol(String), blank }

    var content: Content
    var size: CGFloat = 22
    var isDone = false
    /// Arc drawn over the outline, from 0 to 1.
    var progress = 0.0
    var isDashed = false
    var hasOutline = true
    /// Shows a faint tick in place of the number, to say "click to check".
    var invitesCheck = false

    @State private var bursts = 0

    private var line: CGFloat { max(1.25, size * 0.06) }

    var body: some View {
        ZStack {
            Circle()
                .strokeBorder(Theme.quiet.opacity(invitesCheck || !hasOutline ? 0 : 0.45), style: StrokeStyle(lineWidth: line, dash: isDashed ? [2.5, 2.5] : []))
            Circle()
                .strokeBorder(Theme.accent, lineWidth: line)
                .opacity(invitesCheck ? 1 : 0)
            Circle()
                .inset(by: line / 2)
                .trim(from: 0, to: progress)
                .stroke(Theme.spectrum, style: StrokeStyle(lineWidth: line * 1.6, lineCap: .round))
                .rotationEffect(.degrees(-90))
            label
                .foregroundStyle(Theme.quiet)
                .opacity(isDone || invitesCheck ? 0 : 1)
            Circle()
                .fill(Theme.done)
                .scaleEffect(isDone ? 1 : 0.4)
                .animation(Motion.pop, value: isDone)
                .opacity(isDone ? 1 : 0)
            Tick()
                .trim(from: 0, to: isDone || invitesCheck ? 1 : 0)
                .stroke(isDone ? Theme.onAccent : Theme.accent, style: StrokeStyle(lineWidth: size * 0.085, lineCap: .round, lineJoin: .round))
                .frame(width: size * 0.42, height: size * 0.32)
        }
        .frame(width: size, height: size)
        .background { Burst(trigger: bursts, reach: size * 0.95, dot: size * 0.16) }
        .onChange(of: isDone) { if isDone { bursts += 1 } }
        .contentShape(Circle())
    }

    @ViewBuilder private var label: some View {
        switch content {
        case .number(let number):
            Text(number, format: .number.grouping(.never))
                .font(.system(size: size * (number > 99 ? 0.36 : 0.48), weight: .medium).monospacedDigit())
                .contentTransition(.numericText(value: Double(number)))
        case .blank:
            EmptyView()
        case .symbol(let name):
            Image(systemName: name).font(.system(size: size * 0.42, weight: .semibold))
        }
    }
}

private struct Tick: Shape {
    func path(in rect: CGRect) -> Path {
        Path { path in
            path.move(to: CGPoint(x: rect.minX, y: rect.midY + rect.height * 0.05))
            path.addLine(to: CGPoint(x: rect.minX + rect.width * 0.36, y: rect.maxY))
            path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
        }
    }
}

/// The ring beside the screen edge: tasks left, and today's progress around it.
struct EdgeRing: View {
    let model: AppModel
    let click: ClickRelay
    @Environment(Stage.self) private var stage
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isHovered = false

    var body: some View {
        let session = model.current
        let isClear = session.map { $0.openCount == 0 && $0.doneToday > 0 } ?? false
        Button { click.action() } label: {
            Ring(content: session.map { .number($0.openCount) } ?? .symbol("plus"), size: 26, isDone: isClear, progress: session?.progress ?? 0)
                .frame(width: PanelGeometry.ringSize, height: PanelGeometry.ringSize)
                .background(Circle().fill(Theme.surface.opacity(Palette.surfaceOpacity)))
                .glassEffect(.regular, in: .circle)
                .contentShape(Circle())
        }
        .buttonStyle(PressStyle())
        .scaleEffect(isHovered ? 1.06 : 1)
        .animation(Motion.ring, value: isHovered)
        .onHover { isHovered = $0 }
        .contextMenu { AppMenuItems() }
        .accessibilityLabel("Open doto, \(session?.openCount ?? 0) tasks left")
        .padding(RingWindow.padding)
        .offset(x: stage.isShown || reduceMotion ? 0 : PanelGeometry.ringSize + RingWindow.padding + PanelGeometry.ringInset)
        .opacity(stage.isShown || !reduceMotion ? 1 : 0)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    }
}
