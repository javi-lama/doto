import DotoCore
import SwiftUI

enum Field: Hashable {
    case composer, editor, comment(UUID)
}

/// The column: three screens side by side in depth, Sessions, then tasks, then History.
struct PanelView: View {
    @Bindable var model: AppModel
    @Environment(Stage.self) private var stage
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast
    @FocusState private var focus: Field?

    private let shape = RoundedRectangle(cornerRadius: 22, style: .continuous)

    var body: some View {
        ZStack {
            screen(.sessions) { SessionsScreen(model: model, focus: $focus) }
            screen(.tasks) { TasksScreen(model: model, focus: $focus) }
            screen(.history) { HistoryScreen(model: model) }
        }
        .overlay(alignment: .bottom) { ToastView(model: model) }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .clipShape(shape)
        .background(shape.fill(Theme.surface.opacity(isOpaque ? 1 : Palette.surfaceOpacity)))
        .glassEffect(.regular, in: shape)
        .overlay(shape.strokeBorder(Theme.ink.opacity(contrast == .increased ? 0.6 : 0.12), lineWidth: contrast == .increased ? 1 : 0.5))
        .shadow(color: .black.opacity(0.16), radius: 18, y: 8)
        .tint(Theme.accent)
        .padding(.vertical, PanelWindow.bleed)
        .padding(.leading, PanelWindow.bleed)
        .padding(.trailing, PanelGeometry.panelMargin)
        .offset(x: stage.isShown || reduceMotion ? 0 : PanelGeometry.panelWidth + PanelGeometry.panelMargin + PanelWindow.bleed)
        .opacity(stage.isShown || !reduceMotion ? 1 : 0)
        .onChange(of: stage.openings) { placeCursor() }
        .onChange(of: model.screen) { placeCursor() }
        .onChange(of: focus) { old, new in
            if old == .editor, new != .editor { withAnimation(Motion.layout) { model.commitEditing() } }
        }
    }

    private var isOpaque: Bool { reduceTransparency || contrast == .increased }

    /// The next thing to do is nearly always to type a task, unless a comment was left half written.
    private func placeCursor() {
        // The field becomes focusable only after this update.
        Task { @MainActor in
            if model.screen == .history {
                focus = nil
            } else if model.screen == .tasks, let open = model.expandedTask, model.commentDrafts[open] != nil {
                focus = .comment(open)
            } else {
                focus = .composer
            }
        }
    }

    private func screen(_ screen: AppModel.Screen, @ViewBuilder content: () -> some View) -> some View {
        let distance = screen.depth - model.screen.depth
        return content()
            .offset(x: reduceMotion ? 0 : CGFloat(distance.signum()) * 56)
            .opacity(distance == 0 ? 1 : 0)
            .disabled(distance != 0)
            .allowsHitTesting(distance == 0)
            .accessibilityHidden(distance != 0)
            .animation(Motion.layout, value: model.screen)
    }
}

private extension AppModel.Screen {
    var depth: Int {
        switch self {
        case .sessions: 0
        case .tasks: 1
        case .history: 2
        }
    }
}

struct Header<Trailing: View>: View {
    let title: String
    var back: (label: String, action: () -> Void)?
    @ViewBuilder let trailing: Trailing

    var body: some View {
        HStack(spacing: 4) {
            if let back {
                IconButton(symbol: "chevron.left", label: back.label, action: back.action)
            }
            Text(title)
                .font(Theme.title)
                .foregroundStyle(Theme.ink)
                .lineLimit(1)
                .padding(.leading, back == nil ? 8 : 0)
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 8)
            trailing
        }
        .padding(.horizontal, 10)
        .frame(height: 52)
    }
}

/// Content fades out under the header and composer instead of meeting a line.
struct FadingScroll<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        ScrollView {
            content
                .padding(.horizontal, 8)
                .padding(.vertical, 10)
        }
        .scrollIndicators(.never)
        .mask {
            VStack(spacing: 0) {
                LinearGradient(colors: [.clear, .black], startPoint: .top, endPoint: .bottom).frame(height: 12)
                Color.black
                LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom).frame(height: 16)
            }
        }
    }
}

/// Where new things are typed. It looks like the row it is about to become.
struct Composer: View {
    let ring: Ring.Content
    let prompt: String
    @Binding var text: String
    var focus: FocusState<Field?>.Binding
    let isActive: Bool
    let submit: () -> Void

    private var isEmpty: Bool { text.allSatisfy(\.isWhitespace) }

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Ring(content: ring, isDashed: true)
            field
                .textFieldStyle(.plain)
                .font(Theme.body)
                .lineLimit(1...6)
                .foregroundStyle(Theme.ink)
                .onSubmit {
                    submit()
                    focus.wrappedValue = .composer
                }
                .padding(.vertical, 3)
            Button {
                submit()
                focus.wrappedValue = .composer
            } label: {
                Image(systemName: "arrow.up")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(Theme.onAccent)
                    .frame(width: 22, height: 22)
                    .background(Circle().fill(Theme.accent))
            }
            .buttonStyle(PressStyle())
            .scaleEffect(isEmpty ? 0.5 : 1)
            .opacity(isEmpty ? 0 : 1)
            .allowsHitTesting(!isEmpty)
            .accessibilityHidden(isEmpty)
            .accessibilityLabel("Add")
            .animation(Motion.press, value: isEmpty)
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Theme.field))
        .contentShape(Rectangle())
        .onTapGesture { focus.wrappedValue = .composer }
        .padding(8)
    }

    /// Screens that are off stage must not claim the shared focus value.
    @ViewBuilder private var field: some View {
        let field = TextField(prompt, text: $text, prompt: Text(""), axis: .vertical).prompt(prompt, isShown: text.isEmpty).accessibilityLabel(prompt)
        if isActive { field.focused(focus, equals: .composer) } else { field }
    }
}

extension View {
    /// The system draws placeholders too faint to read comfortably, so doto draws its own.
    func prompt(_ text: String, isShown: Bool) -> some View {
        overlay(alignment: .topLeading) {
            if isShown { Text(text).foregroundStyle(Theme.quiet).allowsHitTesting(false).accessibilityHidden(true) }
        }
    }
}

/// A title or comment being edited where it stands.
struct InlineEditor: View {
    @Bindable var model: AppModel
    var focus: FocusState<Field?>.Binding
    let font: Font
    var onSubmit: () -> Void = {}

    var body: some View {
        TextField("", text: $model.editingText, axis: .vertical)
            .textFieldStyle(.plain)
            .font(font)
            .foregroundStyle(Theme.ink)
            .fixedSize(horizontal: false, vertical: true)
            .focused(focus, equals: .editor)
            .accessibilityLabel("Edit")
            .onAppear { Task { @MainActor in focus.wrappedValue = .editor } }
            .onSubmit {
                withAnimation(Motion.layout) {
                    model.commitEditing()
                    onSubmit()
                }
                focus.wrappedValue = .composer
            }
    }
}

struct ToastView: View {
    let model: AppModel

    var body: some View {
        ZStack {
            if let toast = model.toast {
                HStack(spacing: 12) {
                    Text(toast.message)
                        .font(Theme.small)
                        .foregroundStyle(toast.isError ? Theme.danger : Theme.ink)
                        .lineLimit(toast.isError ? 4 : 1)
                    if toast.canUndo {
                        Button("Undo") { withAnimation(Motion.layout) { model.undo() } }
                            .buttonStyle(PressStyle())
                            .font(Theme.small.weight(.semibold))
                            .foregroundStyle(Theme.accent)
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .background(Capsule().fill(Theme.surface))
                .overlay(Capsule().strokeBorder(Theme.ink.opacity(0.1), lineWidth: 0.5))
                .shadow(color: .black.opacity(0.12), radius: 8, y: 3)
                .padding(.horizontal, 16)
                .transition(.move(edge: .bottom).combined(with: .opacity))
                .id(toast.id)
            }
        }
        .padding(.bottom, model.screen == .history ? 14 : 66)
        .animation(Motion.layout, value: model.toast)
    }
}

struct EmptyNote: View {
    let title: String
    let detail: String

    var body: some View {
        VStack(spacing: 4) {
            Text(title).font(Theme.body.weight(.medium)).foregroundStyle(Theme.ink)
            Text(detail).font(Theme.small).foregroundStyle(Theme.quiet)
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(32)
        .transition(.opacity)
    }
}
