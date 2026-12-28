import DotoCore
import SwiftUI

enum Field: Hashable {
    case composer(AppModel.Screen), editor(AppModel.Editing), comment(UUID)
}

extension FocusState<Field?>.Binding {
    /// Call after ticking or deleting. If that closed the field with the cursor, typing goes on in the composer.
    @MainActor func leaveClosedField(in model: AppModel) {
        let isClosed = switch wrappedValue {
        case .editor: model.editing == nil
        case .comment(let id): model.expandedTask != id || model.tasks.first { $0.id == id }?.isDone != false
        case .composer, nil: false
        }
        // Next turn, as in `placeCursor`: the closed field leaves first.
        if isClosed { Task { @MainActor in wrappedValue = .composer(model.screen) } }
    }
}

/// The column: three screens side by side in depth, Sessions, then tasks, then History.
struct PanelView: View {
    @Bindable var model: AppModel
    let onContentHeight: (CGFloat) -> Void
    @State private var heights: [AppModel.Screen: CGFloat] = [:]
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
        .frame(maxWidth: .infinity)
        .frame(height: stage.height)
        .clipShape(shape)
        .background { if !isOpaque { Glow().clipShape(shape) } }
        .background(shape.fill(Theme.surface.opacity(isOpaque ? 1 : Palette.surfaceOpacity)))
        .glassEffect(.regular, in: shape)
        .overlay(shape.strokeBorder(Theme.ink.opacity(contrast == .increased ? 0.6 : 0.12), lineWidth: contrast == .increased ? 1 : 0.5))
        .shadow(color: .black.opacity(0.16), radius: 18, y: 8)
        .tint(Theme.accent)
        .padding(.top, PanelWindow.bleed + stage.top)
        .frame(maxHeight: .infinity, alignment: .top)
        .padding(.leading, PanelWindow.bleed)
        .padding(.trailing, PanelGeometry.panelMargin)
        .onChange(of: heights[model.screen], initial: true) { _, height in if let height { onContentHeight(height) } }
        .onChange(of: stage.openings) { placeCursor() }
        .onChange(of: model.screen) { placeCursor() }
        .onChange(of: focus) { old, new in
            // Only the edit that lost the cursor: going straight to another row has already started a new one.
            if case .editor(let target) = old, new != old, model.editing == target {
                withAnimation(Motion.layout) { model.commitEditing() }
            }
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
                focus = .composer(model.screen)
            }
        }
    }

    private func screen(_ screen: AppModel.Screen, @ViewBuilder content: () -> some View) -> some View {
        let distance = screen.depth - model.screen.depth
        return content()
            .onPreferenceChange(ContentHeight.self) { height in MainActor.assumeIsolated { heights[screen] = height } }
            .offset(x: reduceMotion ? 0 : CGFloat(distance.signum()) * 56)
            .opacity(distance == 0 ? 1 : 0)
            .disabled(distance != 0)
            .allowsHitTesting(distance == 0)
            .accessibilityHidden(distance != 0)
            .animation(Motion.layout, value: model.screen)
    }
}

/// Light blue and pink light in opposite corners. Still, and faint enough that text keeps its contrast.
private struct Glow: View {
    var body: some View {
        ZStack {
            RadialGradient(colors: [Theme.sky.opacity(Palette.glowOpacity), .clear], center: .topLeading, startRadius: 0, endRadius: 340)
            RadialGradient(colors: [Theme.pink.opacity(Palette.glowOpacity), .clear], center: .bottomTrailing, startRadius: 0, endRadius: 380)
        }
        .accessibilityHidden(true)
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

/// The height a screen needs to show everything: its header, all its rows and its composer, added up.
private struct ContentHeight: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value += nextValue() }
}

extension View {
    func addsToHeight() -> some View {
        background { GeometryReader { Color.clear.preference(key: ContentHeight.self, value: $0.size.height) } }
    }
}

struct Header<Trailing: View>: View {
    let title: String
    var back: (label: String, action: () -> Void)?
    @ViewBuilder let trailing: Trailing

    var body: some View {
        HStack(spacing: 4) {
            if let back {
                IconButton(symbol: "chevron.left", label: back.label, motion: .back, action: back.action)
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
        .addsToHeight()
    }
}

/// Names a list's whole content, margins included, for scrolling to its end.
enum ScrollContent { static let id = "content" }

/// Content fades out under the header and composer instead of meeting a line.
struct FadingScroll<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        ScrollView {
            content
                .padding(.horizontal, 8)
                .padding(.vertical, 10)
                .addsToHeight()
                .id(ScrollContent.id)
        }
        .scrollBounceBehavior(.basedOnSize)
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
    let screen: AppModel.Screen
    let submit: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// Turns the dashed ring a little further each time something is added.
    @State private var sent = 0

    private var isEmpty: Bool { text.allSatisfy(\.isWhitespace) }
    private var isFocused: Bool { focus.wrappedValue == .composer(screen) }

    private func send() {
        if !isEmpty { sent += 1 }
        submit()
        focus.wrappedValue = .composer(screen)
    }

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Ring(content: ring)
                .hidden()
                .overlay {
                    ComposerRing(content: ring, turn: reduceMotion ? 0 : Double(sent) * 90)
                }
            field
                .textFieldStyle(.plain)
                .font(Theme.body)
                .lineLimit(1...6)
                .foregroundStyle(Theme.ink)
                .onSubmit(send)
                .padding(.vertical, 3)
            ZStack {
                if !isEmpty {
                    Button(action: send) {
                        Image(systemName: "arrow.up")
                            .font(.system(size: 11, weight: .bold))
                            .foregroundStyle(Theme.onAccent)
                            .frame(width: 22, height: 22)
                            .background(Circle().fill(Theme.done))
                    }
                    .buttonStyle(PressStyle(scale: 0.86))
                    .accessibilityLabel("Add")
                    // Pops in when there is something to add, and leaves the way the task goes: up.
                    .transition(.asymmetric(
                        insertion: .scale(scale: 0.4).combined(with: .opacity),
                        removal: .opacity.combined(with: .offset(y: reduceMotion ? 0 : -20)).combined(with: .scale(scale: 0.7))
                    ))
                }
            }
            .frame(width: 22, height: 22)
            .animation(Motion.pop, value: isEmpty)
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Theme.field))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Theme.ink.opacity(isFocused ? 0 : 0.08), lineWidth: 1).allowsHitTesting(false))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Theme.spectrum, lineWidth: 1).opacity(isFocused ? 0.55 : 0).animation(Motion.hover, value: isFocused).allowsHitTesting(false))
        .contentShape(Rectangle())
        .onTapGesture { focus.wrappedValue = .composer(screen) }
        .padding(8)
        .addsToHeight()
    }

    /// One field for good, named after its screen. Swapping it for another on each switch left two for a
    /// moment, and the cursor could stay in the one on its way out: what you typed went nowhere.
    private var field: some View {
        TextField(prompt, text: $text, prompt: Text(""), axis: .vertical).prompt(prompt, isShown: text.isEmpty).accessibilityLabel(prompt)
            .focused(focus, equals: .composer(screen))
    }
}

/// The number the next task will get, in a dashed ring that turns when one is added.
private struct ComposerRing: View {
    let content: Ring.Content
    let turn: Double

    var body: some View {
        ZStack {
            Ring(content: .blank, isDashed: true).rotationEffect(.degrees(turn)).animation(Motion.pop, value: turn)
            Ring(content: content, hasOutline: false)
        }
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
    let target: AppModel.Editing
    let font: Font
    var onSubmit: () -> Void = {}

    var body: some View {
        TextField("", text: $model.editingText, axis: .vertical)
            .textFieldStyle(.plain)
            .font(font)
            .foregroundStyle(Theme.ink)
            .fixedSize(horizontal: false, vertical: true)
            .focused(focus, equals: .editor(target))
            .accessibilityLabel("Edit")
            // Gone at once. While it faded, it took the next click and then left with the cursor.
            .transition(.identity)
            .onAppear { Task { @MainActor in focus.wrappedValue = .editor(target) } }
            .onSubmit {
                withAnimation(Motion.layout) {
                    model.commitEditing()
                    if model.editing == nil { onSubmit() }
                }
                // Still being edited: saving failed, so the text and the cursor stay.
                guard model.editing == nil else { return }
                focus.wrappedValue = .composer(model.screen)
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
    /// Finishing the list is rare enough to deserve a moment.
    var celebrates = false
    @State private var isDone = false

    var body: some View {
        VStack(spacing: 4) {
            if celebrates {
                Ring(content: .blank, size: 48, isDone: isDone, hasOutline: false)
                    .padding(.bottom, 14)
                    .accessibilityHidden(true)
                    .task { withAnimation(Motion.layout) { isDone = true } }
            }
            Text(title).font(Theme.body.weight(.medium)).foregroundStyle(Theme.ink)
            Text(detail).font(Theme.small).foregroundStyle(Theme.quiet)
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(32)
        .transition(.opacity)
    }
}
