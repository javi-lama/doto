import Foundation

/// Claude's way into doto, over the Model Context Protocol: one JSON-RPC message per line, one reply per request.
public final class Connector {
    private let folder: URL

    public init(folder: URL) {
        self.folder = folder
    }

    // MARK: Protocol

    /// The version without a handshake, where each request names it.
    private static let statelessVersion = "2026-07-28"
    private static let handshakeVersions = ["2024-11-05", "2025-03-26", "2025-06-18", "2025-11-25"]
    private static let instructions = "doto is the user's to-do app. When they ask to send tasks to doto, or to plan a doto session, call start_export first and follow its rules."
    private static var capabilities: [String: Any] { ["tools": [String: Any]()] }
    private static var serverInfo: [String: Any] { ["name": "doto", "version": "1.0"] }
    private static var caching: [String: Any] { ["ttlMs": 300_000, "cacheScope": "public"] }

    /// Unchecked: `data` is JSON that never leaves the call that parsed it.
    private struct ProtocolError: Error, @unchecked Sendable {
        var code: Int
        var message: String
        var data: [String: Any]?
    }

    /// Nil for a blank line and for a notification, which get no answer.
    public func reply(to line: String) -> String? {
        guard !line.allSatisfy(\.isWhitespace) else { return nil }
        guard let message = try? JSONSerialization.jsonObject(with: Data(line.utf8), options: .fragmentsAllowed) else {
            return envelope(NSNull(), error: ProtocolError(code: -32700, message: "Parse error"))
        }
        let request = message as? [String: Any]
        // A number too large, such as -1e400, is read as infinity, which cannot be written back in a reply.
        if let request, !JSONSerialization.isValidJSONObject(request) {
            return envelope(NSNull(), error: ProtocolError(code: -32600, message: "Invalid request"))
        }
        guard let request, let method = request["method"] as? String else {
            return envelope(request?["id"] ?? NSNull(), error: ProtocolError(code: -32600, message: "Invalid request"))
        }
        guard let id = request["id"] else { return nil }
        do {
            return envelope(id, result: try result(of: method, request["params"]))
        } catch {
            return envelope(id, error: error)
        }
    }

    private func result(of method: String, _ params: Any?) throws(ProtocolError) -> [String: Any] {
        guard params == nil || params is [String: Any] else { throw ProtocolError(code: -32602, message: "params must be an object") }
        let params = params as? [String: Any] ?? [:]
        let requested = (params["_meta"] as? [String: Any])?["io.modelcontextprotocol/protocolVersion"]
        if let requested, requested as? String != Self.statelessVersion {
            throw ProtocolError(code: -32022, message: "Unsupported protocol version", data: ["supported": [Self.statelessVersion], "requested": requested])
        }
        var result: [String: Any]
        switch method {
        case "initialize":
            let asked = params["protocolVersion"] as? String
            result = [
                "protocolVersion": asked.flatMap { Self.handshakeVersions.contains($0) ? $0 : nil } ?? "2025-11-25",
                "capabilities": Self.capabilities, "serverInfo": Self.serverInfo, "instructions": Self.instructions,
            ]
        case "server/discover":
            result = Self.caching.merging([
                "supportedVersions": [Self.statelessVersion], "capabilities": Self.capabilities,
                "_meta": ["io.modelcontextprotocol/serverInfo": Self.serverInfo], "instructions": Self.instructions,
            ]) { $1 }
        case "ping":
            result = [:]
        case "tools/list":
            result = ["tools": Tool.allCases.map(\.definition)]
            if requested != nil { result.merge(Self.caching) { $1 } }
        case "tools/call":
            guard let tool = (params["name"] as? String).flatMap(Tool.init) else { throw ProtocolError(code: -32602, message: "Unknown tool") }
            result = call(tool, with: params["arguments"] ?? [String: Any]())
        default:
            throw ProtocolError(code: -32601, message: "Method not found")
        }
        if requested != nil { result["resultType"] = "complete" }
        return result
    }

    private func envelope(_ id: Any, result: [String: Any]) -> String {
        Self.json(["jsonrpc": "2.0", "id": id, "result": result])
    }

    private func envelope(_ id: Any, error: ProtocolError) -> String {
        var body: [String: Any] = ["code": error.code, "message": error.message]
        body["data"] = error.data
        return Self.json(["jsonrpc": "2.0", "id": id, "error": body])
    }

    /// One line: JSON escapes the newlines inside text. Everything passed here is built from JSON values, or parsed from a request that was checked to be writable, so it cannot fail.
    private static func json(_ object: [String: Any]) -> String {
        let data = try! JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes])
        return String(decoding: data, as: UTF8.self)
    }

    // MARK: Tools

    private enum Tool: String, CaseIterable {
        case startExport = "start_export"
        case readSession = "read_session"
        case createSession = "create_session"
        case updateSession = "update_session"

        private var description: String {
            switch self {
            case .startExport: "Call this first whenever the user wants tasks sent to doto, their to-do app, or a doto session planned. Returns the user's rules, which you must follow, and their sessions."
            case .readSession: "Returns a session's open tasks in order, its recently checked tasks, and the revision that update_session needs. Call it before planning around existing tasks."
            case .createSession: "Creates a new session with 1 to 20 tasks. Only after the user has seen the list and said yes."
            case .updateSession: "Saves the full new order of a session. List every open task by id, adding a title only to reword it, and put new tasks where they belong. Only after the user has seen the list and said yes."
            }
        }

        private var hints: [String: Any] {
            switch self {
            case .startExport, .readSession: ["readOnlyHint": true]
            case .createSession: ["destructiveHint": false]
            case .updateSession: ["destructiveHint": true]
            }
        }

        private var input: [String: Any] {
            let text: [String: Any] = ["type": "string"]
            let newTask = Self.object(["title": text, "comment": text], required: ["title"])
            let oldTask = Self.object(["id": text, "title": text], required: ["id"])
            return switch self {
            case .startExport: Self.object([:], required: [])
            case .readSession: Self.object(["session_id": text], required: ["session_id"])
            case .createSession: Self.object(["name": text, "tasks": ["type": "array", "items": newTask]], required: ["name", "tasks"])
            case .updateSession: Self.object(["session_id": text, "revision": text, "tasks": ["type": "array", "items": ["anyOf": [oldTask, newTask]]]], required: ["session_id", "revision", "tasks"])
            }
        }

        private static func object(_ properties: [String: Any], required: [String]) -> [String: Any] {
            ["type": "object", "properties": properties, "required": required, "additionalProperties": false]
        }

        var definition: [String: Any] {
            ["name": rawValue, "description": description, "inputSchema": input, "annotations": hints.merging(["openWorldHint": false]) { $1 }]
        }
    }

    /// A refusal is a result, not a protocol error, so that Claude reads why and can correct itself.
    private func call(_ tool: Tool, with arguments: Any) -> [String: Any] {
        do {
            return ["content": [["type": "text", "text": Self.json(try run(tool, arguments))]]]
        } catch {
            return ["content": [["type": "text", "text": error.localizedDescription]], "isError": true]
        }
    }

    private func run(_ tool: Tool, _ arguments: Any) throws -> [String: Any] {
        switch tool {
        case .startExport:
            _ = try Fields(arguments, allowing: [])
            // The store first: a doto that was never opened must be left without a rules file.
            let sessions = try openStore().sessions()
            return ["rules": try Rules.load(from: folder), "sessions": sessions.map { ["id": $0.id.uuidString, "name": $0.title] }]
        case .readSession:
            let fields = try Fields(arguments, allowing: ["session_id"])
            let session = try Self.sessionID(fields)
            return Self.describe(try openStore().snapshot(of: session))
        case .createSession:
            let fields = try Fields(arguments, allowing: ["name", "tasks"])
            let name = try fields.string("name")
            let tasks = try fields.list("tasks").enumerated().map { index, value in
                try Self.newTask(Fields(value, at: "tasks[\(index)]", allowing: ["title", "comment"]))
            }
            return Self.describe(try openStore().createSession(name, with: tasks))
        case .updateSession:
            let fields = try Fields(arguments, allowing: ["session_id", "revision", "tasks"])
            let session = try Self.sessionID(fields)
            let revision = try fields.string("revision")
            let plan = try fields.list("tasks").enumerated().map { try Self.plannedTask($1, at: "tasks[\($0)]") }
            return Self.describe(try openStore().update(session, from: revision, to: plan))
        }
    }

    /// Opened for one call and let go, so that a doto updated in the meantime is noticed.
    private func openStore() throws -> Store {
        try Store(path: folder.appending(path: "doto.sqlite").path, existing: true)
    }

    private static func describe(_ s: SessionSnapshot) -> [String: Any] {
        [
            "session": ["id": s.id.uuidString, "name": s.title],
            "revision": s.revision,
            "open": s.open.map { ["id": $0.id.uuidString, "title": $0.title, "comments": $0.comments.map(\.body)] },
            "checked": s.checked,
        ]
    }

    // MARK: Arguments

    private struct BadArgument: LocalizedError {
        let errorDescription: String?
        init(_ message: String) { errorDescription = message }
    }

    /// One object of the arguments. Unknown fields are refused: Claude must not believe it did what was ignored.
    private struct Fields {
        private let values: [String: Any]
        private let prefix: String

        init(_ value: Any, at path: String? = nil, allowing allowed: Set<String>) throws {
            guard let values = value as? [String: Any] else { throw BadArgument("\(path ?? "arguments") must be an object.") }
            self.values = values
            prefix = path.map { "\($0)." } ?? ""
            if let unknown = values.keys.filter({ !allowed.contains($0) }).min() { throw BadArgument("Unknown field: \(prefix)\(unknown).") }
        }

        func optionalString(_ name: String) throws -> String? {
            guard let value = values[name] else { return nil }
            guard let text = value as? String else { throw BadArgument("\(prefix)\(name) must be a string.") }
            return text
        }

        func string(_ name: String) throws -> String {
            guard let text = try optionalString(name) else { throw BadArgument("\(prefix)\(name) is required.") }
            return text
        }

        func list(_ name: String) throws -> [Any] {
            guard let value = values[name] else { throw BadArgument("\(prefix)\(name) is required.") }
            guard let list = value as? [Any] else { throw BadArgument("\(prefix)\(name) must be a list.") }
            return list
        }
    }

    private static func sessionID(_ fields: Fields) throws -> UUID {
        guard let id = UUID(uuidString: try fields.string("session_id")) else { throw PlanError.noSuchSession }
        return id
    }

    private static func newTask(_ fields: Fields) throws -> NewTask {
        NewTask(title: try fields.string("title"), comment: try fields.optionalString("comment"))
    }

    /// A task with an id is one the session has; without, a new one.
    private static func plannedTask(_ value: Any, at path: String) throws -> PlannedTask {
        guard (value as? [String: Any])?["id"] != nil else {
            return .new(try newTask(Fields(value, at: path, allowing: ["title", "comment"])))
        }
        let fields = try Fields(value, at: path, allowing: ["id", "title", "comment"])
        guard try fields.optionalString("comment") == nil else { throw BadArgument("Comments can only be added to new tasks.") }
        let text = try fields.string("id")
        guard let id = UUID(uuidString: text) else { throw PlanError.unknownTask(text) }
        return .existing(id, rewording: try fields.optionalString("title"))
    }
}
