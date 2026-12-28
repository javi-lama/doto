import Foundation

/// How Claude plans tasks for this user, in a file they can edit.
public enum Rules {
    /// Written to the file the first time, and used while it is blank.
    public static let defaults = """
    # How to plan tasks for doto

    Edit this file freely. Claude reads it each time you send tasks to doto.

    ## Before saving
    - Export only when the user asks.
    - Read the session first. Never add a task that an open or checked one already covers, even in other words.
    - Show the whole session as it would become, and wait for a yes. Mark each task yours, new or reworded, and say when it moved:

        1. Open the abstract template          yours
        2. Paste the primary outcome result    new
        3. Write the one-sentence objective    reworded, was "objective"
        4. Send to co-authors                  yours, was 2nd

    - After saving, say which session the tasks went to.

    ## The user's own tasks
    - Keep them all. Move one only when the order of work needs it.
    - Reword one only when it is vague or too big, and keep its meaning. To split one, reword it as the first step and add the rest.

    ## Writing a task
    - One physical action, starting with a verb.
    - About 5 to 15 minutes, with a clear end. Split anything larger.
    - In the order they will be done. At most about 12; if there are more, export the first stage and say what is left.
    - Details, links and reasons go in the comment, not the title.
    - One bigger task is one session. Reuse a session when the work belongs to it.
    - No patient-identifiable information.

    ## Without the doto tools, as in Claude Duet
    - Ask what is already in the session.
    - Reply with only the new tasks, one per line in a code block, with no numbers and no comments.

    """

    /// Read on every export, so an edit counts at once. A file that is there is never written over.
    public static func load(from folder: URL) throws -> String {
        guard FileManager.default.fileExists(atPath: folder.path) else { throw PlanError.notSetUp }
        let file = folder.appending(path: "instructions.md")
        if !FileManager.default.fileExists(atPath: file.path) {
            try Data(defaults.utf8).write(to: file, options: .withoutOverwriting)
        }
        guard let text = String(data: try Data(contentsOf: file), encoding: .utf8) else { throw UnreadableRules() }
        return text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? defaults : text
    }
}

private struct UnreadableRules: LocalizedError {
    var errorDescription: String? { "instructions.md could not be read. Save it as plain UTF-8 text." }
}
