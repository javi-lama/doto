import DotoCore
import SwiftUI

struct HistoryScreen: View {
    let model: AppModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(spacing: 0) {
            Header(title: "History", back: ("Back", { model.back() })) {
                if !model.history.isEmpty {
                    Button("Clear") { withAnimation(Motion.layout) { model.clearHistory() } }
                        .buttonStyle(PressStyle())
                        .font(Theme.small)
                        .foregroundStyle(Theme.quiet)
                        .padding(.trailing, 8)
                }
            }
            if model.history.isEmpty {
                EmptyNote(title: "Nothing here yet", detail: "Tasks you check appear here, and can be recovered.")
            } else {
                FadingScroll {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        ForEach(model.history) { day in
                            Text(Self.name(of: day.day))
                                .font(Theme.small.weight(.semibold))
                                .foregroundStyle(Theme.quiet)
                                .padding(.horizontal, 10)
                                .padding(.top, day.id == model.history.first?.id ? 0 : 14)
                                .padding(.bottom, 4)
                                .accessibilityAddTraits(.isHeader)
                            ForEach(day.entries) { HistoryRow(model: model, entry: $0).transition(reduceMotion ? .opacity : .vanish) }
                        }
                    }
                }
            }
        }
    }

    private static func name(of day: Date) -> String {
        if Calendar.current.isDateInToday(day) { return "Today" }
        if Calendar.current.isDateInYesterday(day) { return "Yesterday" }
        let isThisYear = Calendar.current.isDate(day, equalTo: .now, toGranularity: .year)
        let format = Date.FormatStyle.dateTime.weekday(.wide).day().month(.wide)
        return day.formatted(isThisYear ? format : format.year())
    }
}

private struct HistoryRow: View {
    let model: AppModel
    let entry: HistoryEntry
    @State private var isHovered = false

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Ring(content: .number(0), isDone: true)
            VStack(alignment: .leading, spacing: 3) {
                Text(entry.task.title)
                    .font(Theme.body)
                    .foregroundStyle(Theme.ink)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityActions { menu }
                ForEach(entry.task.comments) { comment in
                    Text(comment.body).font(Theme.small).foregroundStyle(Theme.quiet).lineLimit(2)
                }
                Text("\(entry.sessionTitle), \(entry.completedAt.formatted(date: .omitted, time: .shortened))")
                    .font(Theme.small)
                    .foregroundStyle(Theme.quiet)
            }
            .padding(.vertical, 3)
            .frame(maxWidth: .infinity, alignment: .leading)
            HStack(spacing: 0) {
                IconButton(symbol: "trash", label: "Delete", size: 24, hoverColour: Theme.danger, motion: .shake) {
                    withAnimation(Motion.layout) { model.deleteFromHistory(entry.id) }
                }
                .opacity(isHovered ? 1 : 0)
                // Always visible: recovering is what this screen is for.
                IconButton(symbol: "arrow.uturn.backward", label: "Recover", size: 24, motion: .rewind) { recover() }
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Theme.ink.opacity(isHovered ? 0.04 : 0)))
        .contentShape(Rectangle())
        .onHover { isHovered = $0 }
        .contextMenu { menu }
        .animation(Motion.hover, value: isHovered)
    }

    @ViewBuilder private var menu: some View {
        Button("Recover") { recover() }
        Divider()
        Button("Delete", role: .destructive) { withAnimation(Motion.layout) { model.deleteFromHistory(entry.id) } }
    }

    private func recover() { withAnimation(Motion.layout) { model.recover(entry.id) } }
}
