import DotoCore
import SwiftUI

struct TaskRow: View {
    @Bindable var model: AppModel
    let task: TaskItem
    let number: Int
    let isDragged: Bool
    /// For a task just added, its place among those added with it.
    var freshness: Int?
    var focus: FocusState<Field?>.Binding
    @State private var isHovered = false
    @State private var ringIsHovered = false

    private var isExpanded: Bool { model.expandedTask == task.id }
    private var isEditingTitle: Bool { model.editing == .task(task.id) }

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Button {
                withAnimation(Motion.layout) { model.toggle(task) }
                focus.leaveClosedField(in: model)
            } label: {
                Ring(content: .number(number), isDone: task.isDone, invitesCheck: ringIsHovered && !task.isDone)
                    .animation(Motion.press, value: ringIsHovered)
            }
            .buttonStyle(PressStyle(scale: 0.86))
            .onHover { ringIsHovered = $0 }
            .accessibilityLabel(task.isDone ? "Uncheck \(task.title)" : "Check \(task.title)")

            VStack(alignment: .leading, spacing: 6) {
                title
                    .accessibilityActions { menu }
                if isExpanded { comments } else if let last = task.comments.last { preview(last) }
            }
            .padding(.vertical, 3)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(background)
        .overlay(alignment: .topTrailing) { actions }
        .contentShape(Rectangle())
        .onTapGesture { edit() }
        .onHover { isHovered = $0 }
        .contextMenu { menu }
        .animation(Motion.hover, value: isHovered)
    }

    // MARK: Parts

    @ViewBuilder private var title: some View {
        if isEditingTitle {
            InlineEditor(model: model, focus: focus, target: .task(task.id), font: Theme.body) { model.expand(nil) }
        } else {
            Text(task.title)
                .font(Theme.body)
                .textRenderer(Strike(progress: task.isDone ? 1 : 0, colour: Theme.quiet))
                .foregroundStyle(task.isDone ? Theme.quiet : Theme.ink)
                .fixedSize(horizontal: false, vertical: true)
                .transition(.identity)
        }
    }

    private func preview(_ comment: Comment) -> some View {
        HStack(spacing: 6) {
            Text(comment.body.replacing("\n", with: " ")).lineLimit(1)
            if task.comments.count > 1 {
                Text("+\(task.comments.count - 1)").monospacedDigit().fixedSize()
            }
        }
        .font(Theme.small)
        .foregroundStyle(Theme.quiet)
    }

    private var comments: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(task.comments) { CommentRow(model: model, comment: $0, focus: focus).transition(.opacity.combined(with: .offset(y: 8))) }
            TextField("Add a comment", text: commentDraft, prompt: Text(""), axis: .vertical)
                .prompt("Add a comment", isShown: commentDraft.wrappedValue.isEmpty)
                .textFieldStyle(.plain)
                .font(Theme.small)
                .foregroundStyle(Theme.ink)
                .fixedSize(horizontal: false, vertical: true)
                .focused(focus, equals: .comment(task.id))
                .accessibilityLabel("Add a comment")
                .onSubmit {
                    withAnimation(Motion.layout) { model.submitComment(to: task.id) }
                    focus.wrappedValue = .comment(task.id)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Theme.surface.opacity(0.75)))
        }
        .padding(.top, 2)
        .transition(.opacity)
    }

    private var actions: some View {
        HStack(spacing: 0) {
            if !isExpanded {
                IconButton(symbol: "text.bubble", label: "Comment", size: 24, motion: .hop) { comment() }
            }
            IconButton(symbol: "trash", label: "Delete", size: 24, hoverColour: Theme.danger, motion: .shake) { remove() }
        }
        .padding(2)
        .background(Capsule().fill(Theme.surface))
        .padding(4)
        .opacity(isHovered && !isDragged && !task.isDone && !isExpanded ? 1 : 0)
        .allowsHitTesting(isHovered && !isDragged && !task.isDone && !isExpanded)
    }

    private var background: some View {
        let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
        return ZStack {
            if isDragged { shape.fill(Theme.surface).shadow(color: .black.opacity(0.16), radius: 10, y: 4) }
            if let freshness { Flash(shape: shape, delay: Double(min(freshness, 8)) * 0.045) }
            shape.fill(isExpanded || isDragged ? Theme.wash : Theme.ink.opacity(isHovered && !task.isDone ? 0.04 : 0))
        }
    }

    @ViewBuilder private var menu: some View {
        // A checked row is on its way out.
        if !task.isDone {
            Button("Edit") { edit() }
            Button("Comment") { comment() }
            if number > 1 { Button("Move to Top") { withAnimation(Motion.layout) { model.endReordering(task.id, at: 0) } } }
            Divider()
        }
        Button("Delete", role: .destructive) { remove() }
    }

    // MARK: Actions

    private var commentDraft: Binding<String> {
        Binding { model.commentDrafts[task.id] ?? "" } set: { model.commentDrafts[task.id] = $0.isEmpty ? nil : $0 }
    }

    private func edit() {
        guard !task.isDone else { return }
        withAnimation(Motion.layout) { model.editTask(task.id) }
    }

    private func comment() {
        withAnimation(Motion.layout) { model.expand(task.id) }
        Task { @MainActor in focus.wrappedValue = .comment(task.id) }
    }

    private func remove() {
        withAnimation(Motion.layout) { model.deleteTask(task.id) }
        focus.leaveClosedField(in: model)
    }
}

/// Lights a new row once in the three colours. Pasted lists light up row by row.
private struct Flash<S: Shape>: View {
    let shape: S
    let delay: Double
    @State private var isOver = false

    var body: some View {
        shape.fill(Theme.spectrum)
            .opacity(isOver ? 0 : 0.2)
            .onAppear { withAnimation(.easeOut(duration: 0.7).delay(delay)) { isOver = true } }
    }
}

private struct CommentRow: View {
    let model: AppModel
    let comment: Comment
    var focus: FocusState<Field?>.Binding
    @State private var isHovered = false

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Capsule().fill(Theme.accent.opacity(0.45)).frame(width: 2)
            if model.editing == .comment(comment.id) {
                InlineEditor(model: model, focus: focus, target: .comment(comment.id), font: Theme.small)
            } else {
                Text(comment.body)
                    .font(Theme.small)
                    .foregroundStyle(Theme.quiet)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .transition(.identity)
                    .contentShape(Rectangle())
                    .onTapGesture { model.beginEditing(.comment(comment.id), text: comment.body) }
                    .accessibilityAction(named: "Edit") { model.beginEditing(.comment(comment.id), text: comment.body) }
                    .accessibilityAction(named: "Delete") { withAnimation(Motion.layout) { model.deleteComment(comment.id) } }
                IconButton(symbol: "xmark", label: "Delete comment", size: 18, hoverColour: Theme.danger) {
                    withAnimation(Motion.layout) { model.deleteComment(comment.id) }
                }
                .opacity(isHovered ? 1 : 0)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .onHover { isHovered = $0 }
        .animation(Motion.hover, value: isHovered)
    }
}
