import Foundation
import Testing
@testable import DotoCore

@Suite struct ConnectorTests {
    let f: Fixture
    let connector: Connector
    init() throws {
        f = try Fixture()
        connector = Connector(folder: f.folder)
    }
    private var store: Store { f.store }
    private var rulesFile: URL { f.folder.appending(path: "instructions.md") }
    private let modern = "io.modelcontextprotocol/protocolVersion"
    private let instructions = "doto is the user's to-do app. When they ask to send tasks to doto, or to plan a doto session, call start_export first and follow its rules."
    private let toolNames = ["start_export", "read_session", "create_session", "update_session"]

    // MARK: Helpers

    private func json(_ object: Any) throws -> String {
        String(decoding: try JSONSerialization.data(withJSONObject: object), as: UTF8.self)
    }

    private func decode(_ text: String) throws -> [String: Any] {
        try #require(try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
    }

    /// Every reply must be one line of JSON-RPC.
    private func send(line: String, to other: Connector? = nil) throws -> [String: Any] {
        let reply = try #require((other ?? connector).reply(to: line))
        #expect(!reply.contains("\n"))
        let message = try decode(reply)
        #expect(message["jsonrpc"] as? String == "2.0")
        return message
    }

    private func send(_ method: String, _ params: Any? = nil, id: Any = 1) throws -> [String: Any] {
        var request: [String: Any] = ["jsonrpc": "2.0", "id": id, "method": method]
        request["params"] = params
        return try send(line: json(request))
    }

    private func result(_ method: String, _ params: Any? = nil) throws -> [String: Any] {
        try #require(try send(method, params)["result"] as? [String: Any])
    }

    private func code(_ message: [String: Any]) -> Int? { (message["error"] as? [String: Any])?["code"] as? Int }

    private struct Answer {
        var text: String
        var isError: Bool
        var body: [String: Any] = [:]
    }

    private func call(_ tool: String, _ arguments: Any = [String: Any](), on other: Connector? = nil) throws -> Answer {
        let line = try json(["jsonrpc": "2.0", "id": 1, "method": "tools/call", "params": ["name": tool, "arguments": arguments]])
        let result = try #require(try send(line: line, to: other)["result"] as? [String: Any])
        let content = try #require(result["content"] as? [[String: Any]])
        #expect(content.count == 1 && content[0]["type"] as? String == "text")
        let text = try #require(content[0]["text"] as? String)
        let isError = result["isError"] as? Bool ?? false
        return Answer(text: text, isError: isError, body: isError ? [:] : try decode(text))
    }

    /// A session written the way the app writes it.
    private func make(_ titles: String..., named name: String = "s") throws -> SessionSnapshot {
        let session = try store.createSession(name)
        try store.addTasks(titles, to: session.id)
        return try store.snapshot(of: session.id)
    }

    private func keep(_ s: SessionSnapshot) -> [[String: Any]] { s.open.map { ["id": $0.id.uuidString] } }

    private func update(_ s: SessionSnapshot, _ tasks: [Any], revision: String? = nil) throws -> Answer {
        try call("update_session", ["session_id": s.id.uuidString, "revision": revision ?? s.revision, "tasks": tasks])
    }

    private func refused(_ answer: Answer, _ message: String, unchanged s: SessionSnapshot, at location: SourceLocation = #_sourceLocation) throws {
        #expect(answer.isError, sourceLocation: location)
        #expect(answer.text == message, sourceLocation: location)
        #expect(try store.sessions().map(\.id) == [s.id], sourceLocation: location)
        #expect(try store.snapshot(of: s.id) == s, sourceLocation: location)
    }

    private func files(in folder: URL) throws -> [String] { try FileManager.default.contentsOfDirectory(atPath: folder.path) }

    // MARK: Protocol

    @Test(arguments: [
        ("2024-11-05", "2024-11-05"), ("2025-03-26", "2025-03-26"), ("2025-06-18", "2025-06-18"), ("2025-11-25", "2025-11-25"),
        ("1999-01-01", "2025-11-25"), ("2026-07-28", "2025-11-25"),
    ]) func bothHandshakesWork(asked: String, answered: String) throws {
        let initialized = try result("initialize", ["protocolVersion": asked, "capabilities": [String: Any]()])
        #expect(initialized["protocolVersion"] as? String == answered)
        #expect((initialized["capabilities"] as? NSDictionary) == ["tools": [String: Any]()])
        #expect((initialized["serverInfo"] as? NSDictionary) == ["name": "doto", "version": "1.0"])
        #expect(initialized["instructions"] as? String == instructions)
        #expect(initialized["resultType"] == nil)

        let discovered = try result("server/discover", ["_meta": [modern: "2026-07-28"]])
        #expect((discovered as NSDictionary) == [
            "supportedVersions": ["2026-07-28"], "capabilities": ["tools": [String: Any]()],
            "_meta": ["io.modelcontextprotocol/serverInfo": ["name": "doto", "version": "1.0"]],
            "instructions": instructions, "ttlMs": 300000, "cacheScope": "public", "resultType": "complete",
        ])
    }

    @Test func theNewProtocolMarksItsResultsAndRefusesOtherVersions() throws {
        let meta: [String: Any] = ["_meta": [modern: "2026-07-28"]]
        #expect(try result("ping").isEmpty)
        #expect((try result("ping", meta) as NSDictionary) == ["resultType": "complete"])
        let listed = try result("tools/list", meta)
        #expect(listed["resultType"] as? String == "complete" && listed["ttlMs"] as? Int == 300000 && listed["cacheScope"] as? String == "public")
        #expect(try result("tools/list").keys.sorted() == ["tools"])
        _ = try make("a")
        let called = try result("tools/call", ["name": "start_export", "_meta": [modern: "2026-07-28"]])
        #expect(called["resultType"] as? String == "complete" && called["content"] != nil && called["ttlMs"] == nil)

        for method in ["ping", "tools/call", "nothing"] {
            let error = try #require(try send(method, ["name": "start_export", "_meta": [modern: "1900-01-01"]])["error"] as? [String: Any])
            #expect(error["code"] as? Int == -32022)
            #expect(error["message"] as? String == "Unsupported protocol version")
            #expect((error["data"] as? NSDictionary) == ["supported": ["2026-07-28"], "requested": "1900-01-01"])
        }
    }

    @Test func aRequestIdComesBackAsItWas() throws {
        #expect(try send("ping", id: 7)["id"] as? Int == 7)
        #expect(try send("ping", id: "abc")["id"] as? String == "abc")
        #expect(try send("nothing", id: "abc")["id"] as? String == "abc")
    }

    @Test(arguments: [
        ("{", -32700), ("not json", -32700),
        ("[]", -32600), ("null", -32600), ("7", -32600), ("{}", -32600), ("{\"id\":1}", -32600), ("{\"id\":1,\"method\":5}", -32600),
        ("{\"id\":1,\"method\":\"nothing\"}", -32601),
        ("{\"id\":1,\"method\":\"ping\",\"params\":5}", -32602),
        ("{\"id\":1,\"method\":\"tools/call\",\"params\":[]}", -32602),
        ("{\"id\":1,\"method\":\"tools/call\"}", -32602),
        ("{\"id\":1,\"method\":\"tools/call\",\"params\":{\"name\":5}}", -32602),
        ("{\"id\":1,\"method\":\"tools/call\",\"params\":{\"name\":\"delete_session\"}}", -32602),
    ]) func badInputGetsAnErrorNotACrash(line: String, expected: Int) throws {
        let message = try send(line: line)
        #expect(code(message) == expected)
        #expect(message["result"] == nil)
        if expected == -32700 { #expect(message["id"] is NSNull) }
    }

    /// -1e400 parses to minus infinity, which cannot be written back.
    @Test(arguments: [
        "{\"id\":-1e400,\"method\":\"ping\",\"jsonrpc\":\"2.0\"}",
        "{\"id\":-1e400}",
        "{\"id\":1,\"method\":\"ping\",\"params\":{\"_meta\":{\"io.modelcontextprotocol/protocolVersion\":-1e400}}}",
    ]) func aNumberThatCannotBeWrittenBackIsRefused(line: String) throws {
        let message = try send(line: line)
        #expect(code(message) == -32600)
        #expect(message["id"] is NSNull)
    }

    @Test func aBlankLineGetsNoReply() {
        for line in ["", "  ", "\r"] { #expect(connector.reply(to: line) == nil) }
    }

    @Test func badArgumentsAreRefusedByName() throws {
        let s = try make("a")
        let id = s.id.uuidString
        try refused(call("start_export", 5), "arguments must be an object.", unchanged: s)
        try refused(call("start_export", ["all": true]), "Unknown field: all.", unchanged: s)
        try refused(call("read_session"), "session_id is required.", unchanged: s)
        try refused(call("read_session", ["session_id": 5]), "session_id must be a string.", unchanged: s)
        try refused(call("create_session", ["tasks": [["title": "x"]]]), "name is required.", unchanged: s)
        try refused(call("create_session", ["name": "n"]), "tasks is required.", unchanged: s)
        try refused(call("create_session", ["name": "n", "tasks": "x"]), "tasks must be a list.", unchanged: s)
        try refused(call("create_session", ["name": "n", "tasks": ["x"]]), "tasks[0] must be an object.", unchanged: s)
        try refused(call("create_session", ["name": "n", "tasks": [["title": "x"], [String: Any]()]]), "tasks[1].title is required.", unchanged: s)
        try refused(call("create_session", ["name": "n", "tasks": [["title": 5]]]), "tasks[0].title must be a string.", unchanged: s)
        try refused(call("create_session", ["name": "n", "tasks": [["title": "x", "comment": 5]]]), "tasks[0].comment must be a string.", unchanged: s)
        try refused(call("update_session", ["session_id": id, "tasks": keep(s)]), "revision is required.", unchanged: s)
        try refused(update(s, [["id": 5]]), "tasks[0].id must be a string.", unchanged: s)
        try refused(update(s, [["id": s.open[0].id.uuidString, "title": NSNull()]]), "tasks[0].title must be a string.", unchanged: s)
    }

    @Test(arguments: ["notifications/initialized", "notifications/cancelled", "notifications/unknown", "tools/call"])
    func notificationsGetNoReply(method: String) throws {
        let line = try json(["jsonrpc": "2.0", "method": method, "params": ["name": "create_session", "arguments": ["name": "n", "tasks": [["title": "x"]]]]])
        #expect(connector.reply(to: line) == nil)
        #expect(try store.sessions().isEmpty)
    }

    @Test func thereAreExactlyFourTools() throws {
        let tools = try #require(try result("tools/list")["tools"] as? [[String: Any]])
        #expect(tools.compactMap { $0["name"] as? String } == toolNames)
        #expect(tools.compactMap { $0["description"] as? String } == [
            "Call this first whenever the user wants tasks sent to doto, their to-do app, or a doto session planned. Returns the user's rules, which you must follow, and their sessions.",
            "Returns a session's open tasks in order, its recently checked tasks, and the revision that update_session needs. Call it before planning around existing tasks.",
            "Creates a new session with 1 to 20 tasks. Only after the user has seen the list and said yes.",
            "Saves the full new order of a session. List every open task by id, adding a title only to reword it, and put new tasks where they belong. Only after the user has seen the list and said yes.",
        ])
        let text = ["type": "string"]
        let newTask: [String: Any] = ["type": "object", "properties": ["title": text, "comment": text], "required": ["title"], "additionalProperties": false]
        let oldTask: [String: Any] = ["type": "object", "properties": ["id": text, "title": text], "required": ["id"], "additionalProperties": false]
        #expect((tools[2]["inputSchema"] as? NSDictionary) == [
            "type": "object", "properties": ["name": text, "tasks": ["type": "array", "items": newTask]],
            "required": ["name", "tasks"], "additionalProperties": false,
        ])
        #expect((tools[3]["inputSchema"] as? NSDictionary) == [
            "type": "object", "properties": ["session_id": text, "revision": text, "tasks": ["type": "array", "items": ["anyOf": [oldTask, newTask]]]],
            "required": ["session_id", "revision", "tasks"], "additionalProperties": false,
        ])
        #expect(tools.map { $0["annotations"] as? NSDictionary } == [
            ["openWorldHint": false, "readOnlyHint": true], ["openWorldHint": false, "readOnlyHint": true],
            ["openWorldHint": false, "destructiveHint": false], ["openWorldHint": false, "destructiveHint": true],
        ])
        var objects = 0
        func check(_ schema: Any) {
            if let list = schema as? [Any] { list.forEach(check) }
            guard let schema = schema as? [String: Any] else { return }
            if schema["type"] as? String == "object" {
                objects += 1
                #expect(schema["additionalProperties"] as? Bool == false)
            }
            schema.values.forEach(check)
        }
        tools.forEach { check($0["inputSchema"] as Any) }
        #expect(objects == 7)
        let required = tools.map { (($0["inputSchema"] as? [String: Any])?["required"] as? [String] ?? []).sorted() }
        #expect(required == [[], ["session_id"], ["name", "tasks"], ["revision", "session_id", "tasks"]])
    }

    // MARK: Tools

    @Test func aWholeExport() throws {
        let s = try make("a", "b", named: "Block")
        try store.addTasks(["done"], to: s.id)
        try store.setTask(try #require(try store.openTasks(in: s.id).last).id, done: true)
        let before = try store.snapshot(of: s.id)

        let start = try call("start_export")
        #expect(!start.isError)
        #expect(start.body.keys.sorted() == ["rules", "sessions"])
        #expect(start.body["rules"] as? String == Rules.defaults)
        #expect((start.body["sessions"] as? NSArray) == [["id": s.id.uuidString, "name": "Block"]])

        let read = try call("read_session", ["session_id": s.id.uuidString])
        #expect((read.body["session"] as? NSDictionary) == ["id": s.id.uuidString, "name": "Block"])
        #expect(read.body["checked"] as? [String] == ["done"])
        let open = try #require(read.body["open"] as? [[String: Any]])
        #expect(open.map { $0 as NSDictionary } == before.open.map { ["id": $0.id.uuidString, "title": $0.title, "comments": [String]()] as NSDictionary })
        let revision = try #require(read.body["revision"] as? String)

        let saved = try update(s, [["id": s.open[1].id.uuidString], ["title": "new", "comment": "why"], ["id": s.open[0].id.uuidString, "title": "reworded"]], revision: revision)
        #expect(!saved.isError)
        #expect(saved.text == (try call("read_session", ["session_id": s.id.uuidString]).text))
        let after = try store.snapshot(of: s.id)
        #expect(after.open.map(\.title) == ["b", "new", "reworded"])
        #expect(after.open.map { $0.comments.map(\.body) } == [[], ["why"], ["Was: a"]])
        #expect(saved.body["revision"] as? String == after.revision)

        let created = try call("create_session", ["name": "Other", "tasks": [["title": "one"], ["title": "two", "comment": "c"]]])
        #expect((created.body["session"] as? [String: Any])?["name"] as? String == "Other")
        #expect((created.body["open"] as? [[String: Any]])?.map { $0["title"] as? String } == ["one", "two"])
        #expect((created.body["open"] as? [[String: Any]])?.map { $0["comments"] as? [String] } == [[], ["c"]])
        #expect(try store.sessions().map(\.title).sorted() == ["Block", "Other"])
    }

    @Test func aReplyIsAlwaysOneLine() throws {
        let comment = "line one\nline \"two\"\r\nté 👩🏽‍⚕️ a/b"
        let created = try call("create_session", ["name": "n", "tasks": [["title": "x", "comment": comment]]])
        #expect((created.body["open"] as? [[String: Any]])?.first?["comments"] as? [String] == [comment])
        #expect(created.text.contains("a/b"))
    }

    @Test func refusalsExplainThemselves() throws {
        let s = try make("a", "b")
        let (a, b) = (s.open[0].id.uuidString, s.open[1].id.uuidString)
        let noSession = "That session no longer exists. Call start_export again."
        try refused(call("read_session", ["session_id": "nope"]), noSession, unchanged: s)
        try refused(call("read_session", ["session_id": UUID().uuidString]), noSession, unchanged: s)
        try refused(call("update_session", ["session_id": "nope", "revision": s.revision, "tasks": keep(s)]), noSession, unchanged: s)
        try refused(call("create_session", ["name": " S ", "tasks": [["title": "x"]]]), "A session with that name exists, with id \(s.id.uuidString). Read it and use update_session.", unchanged: s)
        try refused(update(s, keep(s), revision: "old"), "The session changed since it was read. Nothing was saved. Read it again, plan again, and show the user the new list.", unchanged: s)
        try refused(update(s, []), "Every open task must be in the list. Missing: a, b.", unchanged: s)
        try refused(update(s, [["id": a], ["id": a], ["id": b]]), "“a” is in the list twice.", unchanged: s)
        try refused(update(s, [["id": "7"]]), "No open task in this session has the id 7.", unchanged: s)
        let unknown = UUID().uuidString
        try refused(update(s, keep(s) + [["id": unknown]]), "No open task in this session has the id \(unknown).", unchanged: s)
        try refused(update(s, keep(s) + [["title": "A"]]), "“A” is already in this session. Leave it out.", unchanged: s)
        try refused(update(s, keep(s) + [["title": "two\nlines"]]), "A title must be one line of 1 to 120 characters. This one is not: “two\nlines”.", unchanged: s)
        let many = (1...21).map { ["title": "\($0)"] }
        try refused(update(s, keep(s) + many), "At most 20 new tasks at a time, not 21.", unchanged: s)
        try refused(call("create_session", ["name": "n", "tasks": [Any]()]), "A new session needs at least one task.", unchanged: s)
    }

    @Test(arguments: ["done", "delete", "comments", "comment"])
    func fieldsThatWouldChangeMoreAreRefused(field: String) throws {
        let s = try make("a")
        let message = field == "comment" ? "Comments can only be added to new tasks." : "Unknown field: tasks[0].\(field)."
        try refused(update(s, [["id": s.open[0].id.uuidString, "title": "changed", field: "x"]]), message, unchanged: s)
        if field != "comment" {
            try refused(call("create_session", ["name": "n", "tasks": [["title": "x", field: true]]]), "Unknown field: tasks[0].\(field).", unchanged: s)
            try refused(call("update_session", ["session_id": s.id.uuidString, "revision": s.revision, "tasks": keep(s), field: true]), "Unknown field: \(field).", unchanged: s)
        }
    }

    // MARK: The data folder

    @Test func anUpdatedDatabaseStopsARunningConnector() throws {
        let s = try make("a")
        #expect(!(try call("start_export").isError))
        f.rawExecute("PRAGMA user_version = 99")
        let message = "doto and its connector are different versions. Run scripts/install.sh, then restart Claude."
        for answer in [
            try call("start_export"),
            try call("read_session", ["session_id": s.id.uuidString]),
            try call("create_session", ["name": "n", "tasks": [["title": "x"]]]),
            try update(s, keep(s) + [["title": "new"]]),
        ] {
            #expect(answer.isError && answer.text == message)
        }
        #expect(f.rawCount("SELECT count(*) FROM sessions") == 1)
        #expect(f.rawCount("SELECT count(*) FROM tasks") == 1)
        #expect(f.rawCount("PRAGMA user_version") == 99)
    }

    @Test func itNeverSetsUpDoto() throws {
        let empty = f.folder.appending(path: "empty", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: empty, withIntermediateDirectories: false)
        let absent = f.folder.appending(path: "absent", directoryHint: .isDirectory)
        let id = UUID().uuidString
        let arguments: [[String: Any]] = [
            [:], ["session_id": id], ["name": "n", "tasks": [["title": "x"]]],
            ["session_id": id, "revision": "r", "tasks": [["title": "x"]]],
        ]
        for folder in [empty, absent] {
            let other = Connector(folder: folder)
            for method in ["initialize", "server/discover", "ping", "tools/list"] {
                #expect(try send(line: json(["jsonrpc": "2.0", "id": 1, "method": method]), to: other)["result"] != nil)
            }
            for (tool, arguments) in zip(toolNames, arguments) {
                let answer = try call(tool, arguments, on: other)
                #expect(answer.isError && answer.text == "doto has no tasks on this Mac yet. Open doto once, then try again.")
            }
        }
        #expect(try files(in: empty).isEmpty)
        #expect(!FileManager.default.fileExists(atPath: absent.path))
    }

    @Test func aDamagedDatabaseIsReported() throws {
        let folder = f.folder.appending(path: "damaged", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        try Data(String(repeating: "not a database ", count: 100).utf8).write(to: folder.appending(path: "doto.sqlite"))
        let answer = try call("start_export", on: Connector(folder: folder))
        #expect(answer.isError && answer.text == "file is not a database")
        #expect(try files(in: folder) == ["doto.sqlite"])
    }

    // MARK: Rules

    @Test func rulesAreReadEachTime() throws {
        #expect(!FileManager.default.fileExists(atPath: rulesFile.path))
        #expect(try call("start_export").body["rules"] as? String == Rules.defaults)
        #expect(try Data(contentsOf: rulesFile) == Data(Rules.defaults.utf8))
        #expect(Rules.defaults.hasPrefix("# How to plan tasks for doto\n\nEdit this file freely."))
        #expect(Rules.defaults.contains("\n\n    1. Open the abstract template          yours\n"))
        #expect(Rules.defaults.contains("yours, was 2nd\n\n- After saving, say which session the tasks went to.\n\n## The user's own tasks"))
        #expect(Rules.defaults.hasSuffix("with no numbers and no comments.\n"))
        try Data("Mis reglas: máximo 3.\n".utf8).write(to: rulesFile)
        #expect(try call("start_export").body["rules"] as? String == "Mis reglas: máximo 3.\n")
    }

    @Test func aStrangeRulesFileIsLeftAlone() throws {
        for blank in [Data(), Data(" \n\t\n".utf8)] {
            try blank.write(to: rulesFile)
            #expect(try call("start_export").body["rules"] as? String == Rules.defaults)
            #expect(try Data(contentsOf: rulesFile) == blank)
        }
        let utf16 = try #require("my rules".data(using: .utf16))
        try utf16.write(to: rulesFile)
        let answer = try call("start_export")
        #expect(answer.isError && answer.text == "instructions.md could not be read. Save it as plain UTF-8 text.")
        #expect(try Data(contentsOf: rulesFile) == utf16)
    }
}
