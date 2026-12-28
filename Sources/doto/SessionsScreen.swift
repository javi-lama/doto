import DotoCore
import SwiftUI

struct SessionsScreen: View {
    @Bindable var model: AppModel
    var focus: FocusState<Field?>.Binding
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(spacing: 0) {
            Header(title: "Sessions") {
                Menu { AppMenuItems() } label: {
                    Image(systemName: "ellipsis")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(Theme.quiet)
                        .frame(width: 28, height: 28)
                        .contentShape(Circle())
                }
                .menuStyle(.button)
                .buttonStyle(PressStyle())
                .menuIndicator(.hidden)
                .fixedSize()
                .accessibilityLabel("doto options")
                IconButton(symbol: "clock.arrow.circlepath", label: "History", motion: .rewind) { model.showHistory() }
            }
            if model.sessions.isEmpty {
                EmptyNote(title: "No sessions", detail: "A session is one to-do list, for one block of work.")
            } else {
                FadingScroll {
                    VStack(spacing: 2) {
                        ForEach(model.sessions) { SessionRow(model: model, session: $0, focus: focus).transition(reduceMotion ? .opacity : .asymmetric(insertion: .rise, removal: .vanish)) }
                    }
                    .animation(Motion.layout, value: model.sessions.map(\.id))
                }
            }
            Composer(ring: .symbol("plus"), prompt: "New session", text: $model.sessionDraft, focus: focus, screen: .sessions) {
                model.submitSession()
            }
        }
    }
}

private struct SessionRow: View {
    let model: AppModel
    let session: Session
    var focus: FocusState<Field?>.Binding
    @State private var isHovered = false

    private var isEditing: Bool { model.editing == .session(session.id) }
    private var isCurrent: Bool { model.current?.id == session.id }
    private var isClear: Bool { session.openCount == 0 && session.doneToday > 0 }

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Ring(content: .number(session.openCount), size: 26, isDone: isClear, progress: session.progress)
            VStack(alignment: .leading, spacing: 2) {
                if isEditing {
                    InlineEditor(model: model, focus: focus, target: .session(session.id), font: Theme.body.weight(.medium))
                } else {
                    Text(session.title)
                        .font(Theme.body.weight(.medium))
                        .foregroundStyle(Theme.ink)
                        .lineLimit(2)
                        .transition(.identity)
                        .accessibilityActions {
                            Button("Open") { model.open(session) }
                            menu
                        }
                }
                Text(status).font(Theme.small).foregroundStyle(Theme.quiet)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            HStack(spacing: 0) {
                IconButton(symbol: "pencil", label: "Rename", size: 24, motion: .hop) { rename() }
                IconButton(symbol: "trash", label: "Delete", size: 24, hoverColour: Theme.danger, motion: .shake) { remove() }
            }
            .opacity(isHovered && !isEditing ? 1 : 0)
        }
        .padding(10)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(isCurrent ? Theme.wash : Theme.ink.opacity(isHovered ? 0.04 : 0))
        )
        .contentShape(Rectangle())
        .onTapGesture { if !isEditing { model.open(session) } }
        .onHover { isHovered = $0 }
        .contextMenu { menu }
        .animation(Motion.hover, value: isHovered)
        .accessibilityElement(children: .contain)
    }

    @ViewBuilder private var menu: some View {
        Button("Rename") { rename() }
        Divider()
        Button("Delete", role: .destructive) { remove() }
    }

    private var status: String {
        switch (session.openCount, session.doneToday) {
        case (0, 0): "No tasks"
        case (0, _): "All clear"
        case (let open, 0): "\(open) left"
        case (let open, let done): "\(open) left, \(done) done today"
        }
    }

    private func rename() { model.beginEditing(.session(session.id), text: session.title) }
    private func remove() {
        withAnimation(Motion.layout) { model.deleteSession(session.id) }
        focus.leaveClosedField(in: model)
    }
}
