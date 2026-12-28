import Foundation

public enum TaskInput {
    /// What does not count as text. The database drops NULs, so a title of only those would be saved empty.
    static let blank = CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "\0"))

    /// One title per non-empty line. Bullets, numbers and checkboxes are stripped only when several
    /// lines were pasted; in a single line, a leading "3." may be part of the task.
    public static func titles(from text: String) -> [String] {
        let lines = text.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: blank) }
            .filter { !$0.isEmpty }
        guard lines.count > 1 else { return lines }
        return lines.map(strippingMarker)
    }

    private static func strippingMarker(_ line: String) -> String {
        let marker = /^(?:[-*•–]\s+)?(?:\[[ xX]?\]\s+)?(?:\d{1,3}[.)]\s+)?/
        let rest = line.replacing(marker, with: "", maxReplacements: 1)
        return rest.isEmpty ? line : rest
    }
}
