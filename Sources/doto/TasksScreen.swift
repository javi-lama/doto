import DotoCore
import SwiftUI

struct TasksScreen: View {
    @Bindable var model: AppModel
    var focus: FocusState<Field?>.Binding

    var body: some View {
        VStack(spacing: 0) {
            Header(title: model.current?.title ?? "", back: ("Sessions", { model.showSessions() })) {
                if let session = model.current, session.openCount + session.doneToday > 0 {
                    Text("\(session.doneToday)/\(session.openCount + session.doneToday)")
                        .font(Theme.figure)
                        .foregroundStyle(Theme.quiet)
                        .contentTransition(.numericText())
                        .help("Done today")
                        .accessibilityLabel("\(session.doneToday) of \(session.openCount + session.doneToday) done today")
                }
                IconButton(symbol: "clock.arrow.circlepath", label: "History", motion: .rewind) { model.showHistory() }
            }
            ProgressLine(value: model.current?.progress ?? 0)
            // The list stays in place while empty, so the first task also arrives with its animation.
            // A list per session keeps switching sessions from looking like adding tasks.
            // A new one after Claude added tasks starts at its top, wherever the old one had scrolled.
            TaskList(model: model, focus: focus)
                .id(ListID(session: model.current?.id, arrivals: model.arrivals))
                .overlay { if model.tasks.isEmpty { empty } }
            Composer(ring: .number(model.tasks.count + 1), prompt: "New task", text: $model.taskDraft, focus: focus, screen: .tasks) {
                withAnimation(Motion.layout) { model.submitTask() }
            }
        }
        .animation(Motion.layout, value: model.current)
    }

    @ViewBuilder private var empty: some View {
        let done = model.current?.doneToday ?? 0
        if done > 0 {
            EmptyNote(title: "All clear", detail: done == 1 ? "1 task done today" : "\(done) tasks done today", celebrates: true)
        } else {
            EmptyNote(title: "No tasks yet", detail: "Type one below. Paste a list to add them all.")
        }
    }
}

private struct ListID: Hashable {
    let session: UUID?
    let arrivals: Set<UUID>
}

/// The only line in the panel, and it carries the day's progress.
private struct ProgressLine: View {
    let value: Double

    var body: some View {
        GeometryReader { area in
            Capsule().fill(Theme.ink.opacity(0.07))
            Capsule().fill(Theme.spectrum).frame(width: area.size.width * value)
        }
        .frame(height: 3)
        .addsToHeight()
        .padding(.horizontal, 18)
        .animation(Motion.layout, value: value)
        .accessibilityHidden(true)
    }
}

private struct TaskList: View {
    let model: AppModel
    var focus: FocusState<Field?>.Binding

    private struct Drag {
        let id: UUID
        let start: Int
        /// Where the rows were when the drag began.
        let frames: [CGRect]
        var distance: CGFloat
        var target: Int
    }

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private static let spacing: CGFloat = 2
    /// After adding, the list keeps to its end while the panel grows and the composer shrinks back.
    @State private var followsEndUntil = Date.distantPast
    @State private var drag: Drag?
    @State private var frames: [UUID: CGRect] = [:]
    /// Tasks added a moment ago, each lit up briefly.
    @State private var fresh: [UUID: Int] = [:]

    var body: some View {
        ScrollViewReader { scroller in
            FadingScroll {
                VStack(spacing: Self.spacing) {
                    ForEach(Array(model.tasks.enumerated()), id: \.element.id) { index, task in
                        TaskRow(model: model, task: task, number: index + 1, isDragged: drag?.id == task.id, freshness: fresh[task.id], focus: focus)
                            // Moves as one piece, highlight included.
                            .geometryGroup()
                            .offset(y: offset(of: index))
                            .onGeometryChange(for: CGRect.self) { $0.frame(in: .named("list")) } action: { frames[task.id] = $0 }
                            .zIndex(drag?.id == task.id ? 1 : 0)
                            .gesture(reorder(task, at: index), isEnabled: model.expandedTask != task.id && !task.isDone)
                            .transition(reduceMotion ? .opacity : .asymmetric(insertion: .rise, removal: .vanish))
                    }
                }
                // Without it an empty list has no width, and the first row would grow sideways.
                .frame(maxWidth: .infinity)
                .coordinateSpace(.named("list"))
                .animation(Motion.layout, value: model.tasks.map(\.id))
            }
            .onScrollGeometryChange(for: CGFloat.self) { $0.contentSize.height - $0.containerSize.height } action: { _, hidden in
                guard followsEndUntil > .now else { return }
                if hidden >= 1 {
                    withAnimation(Motion.layout) { scroller.scrollTo(ScrollContent.id, anchor: .bottom) }
                } else {
                    // The panel has grown to fit every row. SwiftUI would still repeat the scroll to the end the
                    // next time the panel changes size, so give it another place to remember.
                    scroller.scrollTo(ScrollContent.id, anchor: .top)
                }
            }
            // The panel can be closed from the keyboard in the middle of a drag.
            .onChange(of: model.isReordering) { if !model.isReordering { drag = nil } }
            .onChange(of: model.tasks.map(\.id)) { old, new in
                let added = new.filter { !old.contains($0) }
                // Everything is new when the session changes, and then nothing is.
                if added.count < new.count || old.isEmpty { lightUp(added) } else { fresh = [:] }
            }
            // Claude's new tasks may be why this list has just replaced another.
            .onAppear { lightUp(model.tasks.map(\.id).filter(model.arrivals.contains)) }
            .onChange(of: model.appendedByUser) {
                followsEndUntil = .now + 0.8
                // A full panel does not grow, and its list may have changed size before this ran.
                withAnimation(Motion.layout) { scroller.scrollTo(ScrollContent.id, anchor: .bottom) }
            }
        }
    }

    private func lightUp(_ added: [UUID]) {
        fresh = Dictionary(uniqueKeysWithValues: added.enumerated().map { ($1, $0) })
    }

    /// Reordering only pictures the new order until the drop, so the drag can change its mind freely.
    private func reorder(_ task: TaskItem, at index: Int) -> some Gesture {
        DragGesture(minimumDistance: 6, coordinateSpace: .named("list"))
            .onChanged { value in
                if drag == nil {
                    let current = model.tasks.compactMap { frames[$0.id] }
                    guard current.count == model.tasks.count else { return }
                    model.beginReordering()
                    withAnimation(Motion.press) { drag = Drag(id: task.id, start: index, frames: current, distance: 0, target: index) }
                }
                guard var next = drag, next.id == task.id else { return }
                next.distance = value.translation.height
                let middle = next.frames[next.start].midY + next.distance
                next.target = next.frames.indices.filter { $0 != next.start && next.frames[$0].midY < middle }.count
                if next.target != drag?.target {
                    withAnimation(Motion.layout) { drag?.target = next.target }
                }
                drag?.distance = next.distance
            }
            .onEnded { _ in
                guard let drop = drag else { return }
                withAnimation(Motion.layout) {
                    drag = nil
                    model.endReordering(drop.id, at: drop.target)
                }
            }
    }

    private func offset(of index: Int) -> CGFloat {
        guard let drag, index < drag.frames.count else { return 0 }
        if index == drag.start { return drag.distance }
        let step = drag.frames[drag.start].height + Self.spacing
        if index > drag.start, index <= drag.target { return -step }
        if index < drag.start, index >= drag.target { return step }
        return 0
    }
}
