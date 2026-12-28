"""Checks the real doto-mcp the way Claude runs it: one process, one JSON message per line.
Also checks the two set-up scripts, connect-claude.sh and duet-skill.sh.

Run by scripts/connector.sh with the path to doto-mcp. All data is in a temporary folder.
"""
import json, os, random, shutil, sqlite3, subprocess, sys, tempfile, threading, time, zipfile

mcp = os.path.abspath(sys.argv[1])
scripts = os.path.dirname(os.path.abspath(__file__))
installed = "/Applications/doto.app/Contents/MacOS/doto-mcp"
failures = 0
unclean = []  # What any process did wrong on stdout, stderr or exit, for the last check.
running = []  # Every process started here, so that none is left behind.


def check(name, passed, detail=""):
    global failures
    print("ok    " + name if passed else "FAIL  %s\n      %s" % (name, detail), flush=True)
    failures += not passed


def start(program, folder, **variables):
    process = subprocess.Popen(
        [program], env=dict(os.environ, DOTO_DATA_DIR=folder, **variables),
        stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
    running.append(process)
    return process


def parse(line):
    """A line of stdout as a JSON-RPC reply, or None, noted, if it is anything else."""
    try:
        message = json.loads(line)
        if line.endswith(b"\n") and message["jsonrpc"] == "2.0" and ("result" in message) != ("error" in message):
            return message
    except (ValueError, KeyError, TypeError):
        pass
    unclean.append("stdout: %r" % line[:200])
    return None


class Server:
    """One doto-mcp, initialised and waiting, as Claude keeps it."""

    def __init__(self, folder):
        self.process = start(mcp, folder)
        self.sent = 0
        self.send("initialize", {"protocolVersion": "2025-11-25"})
        self.receive()
        self.write({"jsonrpc": "2.0", "method": "notifications/initialized"})

    def write(self, message):
        self.process.stdin.write(json.dumps(message).encode() + b"\n")
        self.process.stdin.flush()

    def send(self, method, params):
        self.sent += 1
        self.write({"jsonrpc": "2.0", "id": self.sent, "method": method, "params": params})

    def call(self, tool, **arguments):
        self.send("tools/call", {"name": tool, "arguments": arguments})

    def receive(self):
        watchdog = threading.Timer(10, self.process.kill)
        watchdog.start()
        line = self.process.stdout.readline()
        watchdog.cancel()
        reply = parse(line)
        if reply is None or reply.get("id") != self.sent:
            raise RuntimeError("no reply to request %d, got %r" % (self.sent, line[:200]))
        return reply

    def answer(self):
        """The reply to a tool call: whether it was refused, and what it says."""
        result = self.receive()["result"]
        text = result["content"][0]["text"]
        return (True, text) if result.get("isError") else (False, json.loads(text))

    def ask(self, tool, **arguments):
        self.call(tool, **arguments)
        refused, value = self.answer()
        if refused:
            raise RuntimeError("%s refused: %s" % (tool, value))
        return value

    def close(self):
        """Closes stdin, as Claude does, and notes anything left over."""
        self.process.stdin.close()
        try:
            status = self.process.wait(timeout=1)
            if status:
                unclean.append("exit status %d after stdin closed" % status)
        except subprocess.TimeoutExpired:
            unclean.append("still running 1 second after stdin closed")
            self.process.kill()
            self.process.wait()
        unclean.extend("stdout: unasked %r" % line[:200] for line in self.drain())

    def drain(self):
        """What a stopped process left in its pipes: notes its stderr and returns the unread lines of stdout."""
        with self.process:  # Closes the pipes: hundreds of processes would otherwise run out of files.
            lines, errors = self.process.stdout.readlines(), self.process.stderr.read()
        if errors:
            unclean.append("stderr: %r" % errors[:500])
        return lines


def rows(folder, sql, *values):
    """Runs one statement straight on the database, as the app would, and saves it."""
    database = sqlite3.connect(os.path.join(folder, "doto.sqlite"), timeout=5)
    try:
        with database:
            return database.execute(sql, values).fetchall()
    finally:
        database.close()


def make_data(folder):
    """Lets the app itself create the database, then stops that one process."""
    app = start(os.path.join(os.path.dirname(mcp), "doto-dev"), folder, DOTO_DRIVE="1")
    try:
        deadline = time.time() + 15
        while time.time() < deadline and app.poll() is None:
            # Looks only once the file exists, so that the app is the one that creates it.
            if os.path.exists(os.path.join(folder, "doto.sqlite")):
                try:
                    if rows(folder, "SELECT 1 FROM sessions WHERE title = 'My tasks'"):
                        return
                except sqlite3.OperationalError:
                    pass
            time.sleep(0.05)
        raise RuntimeError("doto-dev did not create its database")
    finally:
        app.terminate()
        app.wait()


def only_session(server):
    return server.ask("start_export")["sessions"][0]["id"]


def check_restart(folder):
    first = Server(folder)
    session = only_session(first)
    revision = first.ask("read_session", session_id=session)["revision"]
    tasks = [{"title": "Abrir la plantilla"}, {"title": "Write the objective", "comment": "One sentence."}]
    first.ask("update_session", session_id=session, revision=revision, tasks=tasks)
    first.close()

    reader = Server(folder)
    seen = reader.ask("read_session", session_id=session)
    reader.close()

    writer = Server(folder)
    plan = [{"id": task["id"]} for task in seen["open"]] + [{"title": "Send to co-authors"}]
    writer.call("update_session", session_id=session, revision=seen["revision"], tasks=plan)
    refused, value = writer.answer()
    writer.close()
    check("a restart between reading and updating", not refused and len(value["open"]) == 3, value)


def check_race(folder, rounds=40):
    server = Server(folder)
    session = only_session(server)
    server.close()
    wrong = []
    for number in range(rounds):
        # Both are up and waiting before either update is sent, so that they really compete.
        pair = [Server(folder), Server(folder)]
        seen = pair[0].ask("read_session", session_id=session)
        kept = [{"id": task["id"]} for task in seen["open"]]
        added = ["Round %d from A" % number, "Round %d from B" % number]
        plans = [kept + [{"title": added[0]}], [{"title": added[1]}] + kept]
        for server, plan in zip(pair, plans):
            server.call("update_session", session_id=session, revision=seen["revision"], tasks=plan)
        answers = [server.answer() for server in pair]
        for server in pair:
            server.close()
        saved = [title for title, in rows(folder, "SELECT title FROM tasks WHERE session_id = ?", session)]
        winners = [i for i, (refused, _) in enumerate(answers) if not refused]
        losers = [value for refused, value in answers if refused]
        if not (len(winners) == 1 and losers[0].startswith("The session changed since it was read")
                and len(saved) == len(kept) + 1 and added[winners[0]] in saved):
            wrong.append("round %d: %d succeeded, %d tasks became %d, refusals %s"
                         % (number, len(winners), len(kept), len(saved), [text[:80] for text in losers]))
    check("two updates at once, %d rounds: one saves, one is told it is outdated" % rounds,
          not wrong, "%d rounds wrong. %s" % (len(wrong), "; ".join(wrong[:3])))


def kill_while_saving(what, rounds, longest, prepare):
    """Kills doto-mcp at a random moment after asking it to save, and looks at what is left.

    prepare(number) gives the folder, the tool, its arguments and a judge of that folder afterwards,
    which says True for all saved, False for nothing saved and a description of anything else.
    """
    wrong, count = "", {True: 0, False: 0}
    for number in range(rounds):
        folder, tool, arguments, judge = prepare(number)
        server = Server(folder)
        server.call(tool, **arguments)
        time.sleep(random.uniform(0, longest))
        server.process.kill()
        server.process.wait()
        # A reply the kill cut short is not the program's doing.
        said = [parse(line) for line in server.drain() if line.endswith(b"\n")]
        integrity = rows(folder, "PRAGMA integrity_check")
        saved = judge()
        if integrity != [("ok",)] or saved not in (True, False) or (said and not saved):
            wrong = "round %d: saved %s, integrity %s, answered %s" % (number, saved, integrity[0][0], bool(said))
            break  # What follows would only repeat it.
        count[saved] += 1
    check("killed while %s, %d rounds: all of it or none of it" % (what, rounds), not wrong, wrong)
    # Without both outcomes the kills never straddled the save, and the line above shows nothing.
    check("the kills fell on both sides of %s: %d saved, %d not" % (what, count[True], count[False]),
          count[True] > 0 and count[False] > 0, "change the range of the delay")


def check_killed_create(folder):
    tasks = [{"title": "Step %d" % i, "comment": "Comment %d" % i} for i in range(1, 21)]
    sessions = []  # The rounds that saved.

    def prepare(number):
        name = "Killed %d" % number

        def judge():
            found = rows(folder, "SELECT count(t.id), count(c.id) FROM sessions s LEFT JOIN tasks t ON t.session_id = s.id "
                                 "LEFT JOIN comments c ON c.task_id = t.id WHERE s.title = ? GROUP BY s.id", name)
            if found == [(20, 20)]:
                sessions.append(name)
            # Nothing may be left of a session that is not there.
            total = rows(folder, "SELECT (SELECT count(*) FROM tasks), (SELECT count(*) FROM comments)")[0]
            if found in ([], [(20, 20)]) and total == (20 * len(sessions), 20 * len(sessions)):
                return bool(found)
            return "(tasks, comments) %s, in all %s" % (found, total)

        return folder, "create_session", {"name": name, "tasks": tasks}, judge

    # A save takes about 4 ms from the request, so this kills before, during and after it.
    kill_while_saving("creating", 120, 0.008, prepare)


def contents(folder, known):
    """Every session, task and comment. What is not in `known` is "new": its id and time are random."""
    def mark(id, created):
        return [id, created] if id in known else ["new", "new"]

    comments = rows(folder, "SELECT task_id, id, created_at, body, deleted_at, deletion_id FROM comments ORDER BY created_at, rowid")
    tasks = rows(folder, "SELECT id, created_at, session_id, title, position, completed_at, deleted_at, deletion_id "
                         "FROM tasks ORDER BY session_id, position, rowid")
    return (rows(folder, "SELECT * FROM sessions ORDER BY rowid"),
            [mark(*t[:2]) + list(t[2:]) + [[mark(*c[1:3]) + list(c[3:]) for c in comments if c[0] == t[0]]] for t in tasks],
            len(comments))


def check_killed_update(folder):
    """An update that reverses, rewords and adds to a session with a checked task and comments."""
    base = os.path.join(folder, "base")
    shutil.copytree(os.path.join(folder, os.pardir, "template"), base)
    server = Server(base)
    tasks = [{"title": "Task %d" % i, "comment": "Kept %d" % i} if i % 2 else {"title": "Task %d" % i} for i in range(1, 10)]
    session = server.ask("create_session", name="Existing", tasks=tasks)["session"]["id"]
    rows(base, "UPDATE tasks SET completed_at = 1000 WHERE title = 'Task 3'")
    seen = server.ask("read_session", session_id=session)
    server.close()

    known = {id for table in ("tasks", "comments") for id, in rows(base, "SELECT id FROM " + table)}
    before = contents(base, known)
    reworded = seen["open"][0]["id"]  # It has a comment already, which must stay.
    plan = [{"id": task["id"]} for task in reversed(seen["open"])]
    plan[-1]["title"] = "Task 1, reworded"
    added = [{"title": "Added %d" % i, "comment": "Why %d" % i} for i in range(20)]
    plan = added[:10] + plan + added[10:]

    # What a whole save leaves: the plan's order, the checked task after the second of the old ones, as it was.
    old = {task[0]: task for task in before[1]}
    order = []
    for entry in plan:
        if "id" not in entry:
            order.append(["new", "new", session, entry["title"], None, None, None, None,
                          [["new", "new", entry["comment"], None, None]]])
            continue
        task = list(old[entry["id"]])
        if entry["id"] == reworded:
            task[8] = task[8] + [["new", "new", "Was: " + task[3], None, None]]
            task[3] = entry["title"]
        order.append(task)
    order.insert(12, next(list(task) for task in before[1] if task[5] is not None))
    for position, task in enumerate(order, 1):
        task[4] = float(position)
    after = (before[0], order, before[2] + len(added) + 1)

    def prepare(number):
        copy = os.path.join(folder, "round %d" % number)
        shutil.copytree(base, copy)

        def judge():
            found = contents(copy, known)
            if found in (before, after):
                return found == after
            return "neither as before nor as asked: %d tasks, %d comments" % (len(found[1]), found[2])

        return copy, "update_session", {"session_id": session, "revision": seen["revision"], "tasks": plan}, judge

    kill_while_saving("updating", 120, 0.008, prepare)


def check_change_in_app(folder):
    server = Server(folder)
    session = only_session(server)
    revision = server.ask("read_session", session_id=session)["revision"]
    tasks = [{"title": "Draft the abstract"}, {"title": "Send it", "comment": "To all."}]
    revision = server.ask("update_session", session_id=session, revision=revision, tasks=tasks)["revision"]
    seen = server.ask("read_session", session_id=session)

    rows(folder, "UPDATE tasks SET title = 'Draft the abstract today' WHERE title = 'Draft the abstract'")
    known = {id for table in ("tasks", "comments") for id, in rows(folder, "SELECT id FROM " + table)}
    before = contents(folder, known)
    plan = [{"id": task["id"]} for task in reversed(seen["open"])] + [{"title": "Add the figure", "comment": "One."}]
    server.call("update_session", session_id=session, revision=revision, tasks=plan)
    refused, text = server.answer()
    server.close()
    outdated = "The session changed since it was read. Nothing was saved. Read it again, plan again, and show the user the new list."
    unchanged = contents(folder, known) == before
    check("a task changed in the app: the older update is refused and changes nothing",
          refused and text == outdated and unchanged, "refused %s, unchanged %s, %s" % (refused, unchanged, str(text)[:200]))


def check_memory(folder):
    """Claude keeps one connector running for days."""
    server = Server(folder)

    def megabytes_after(requests):
        for _ in range(requests):
            server.ask("start_export")
        return int(subprocess.check_output(["ps", "-o", "rss=", "-p", str(server.process.pid)])) / 1024.0

    before, after = megabytes_after(300), megabytes_after(2000)
    server.close()
    check("2,000 more requests take no more memory", after - before < 3, "%.1f MB, then %.1f MB" % (before, after))


def script(name, folder, **variables):
    """Runs one of the set-up scripts. HOME is in the temporary folder, so even a script that
    ignored its test variables would not find the real settings."""
    return subprocess.run(["/bin/zsh", os.path.join(scripts, name)], env=dict(os.environ, HOME=folder, **variables),
                          stdin=subprocess.DEVNULL, capture_output=True, timeout=30)


def pretty(settings):
    """Settings as the Claude app writes them: 2 spaces, non-ASCII as it is, no final newline."""
    return json.dumps(settings, indent=2, ensure_ascii=False).encode()


def read(path):
    """A file's bytes, or None if it is not there."""
    if not os.path.exists(path):
        return None
    with open(path, "rb") as file:
        return file.read()


def connect(folder, case, original, mode=0o600, backup=None):
    """Runs connect-claude.sh on a made-up settings file, and returns what is left beside it."""
    home = os.path.join(folder, case)
    path = os.path.join(home, "Claude", "claude_desktop_config.json")
    os.makedirs(home)
    if original is not None:
        os.mkdir(os.path.dirname(path))
        for name, data in ((path, original), (path + ".before-doto", backup)):
            if data is not None:
                with open(name, "wb") as file:
                    file.write(data)
                os.chmod(name, mode)
    ran = script("connect-claude.sh", home, DOTO_CLAUDE_CONFIG=path)
    directory = os.path.dirname(path)
    return {
        "exit": ran.returncode, "out": ran.stdout.decode(), "err": ran.stderr.decode(),
        "file": read(path), "backup": read(path + ".before-doto"),
        "mode": os.stat(path).st_mode & 0o777 if os.path.exists(path) else None,
        "files": sorted(os.listdir(directory)) if os.path.isdir(directory) else [],
    }


def check_connect(folder):
    entry = {"command": installed}
    both = ["claude_desktop_config.json", "claude_desktop_config.json.before-doto"]
    settings = {"coworkUserFilesPath": "/Users/José/Claude", "mcpServers": {"other": {"command": "é", "args": ["-x"]}},
                "preferences": {"z": True, "a": [1, 2.5, None, "señal"]}}
    expected = json.loads(pretty(settings))
    expected["mcpServers"]["doto"] = entry

    found = connect(folder, "others", pretty(settings))
    command = "claude mcp add --scope user doto -- " + installed
    check("connecting Claude changes only mcpServers.doto, keeps permissions 600 and backs up",
          found["exit"] == 0 and found["file"] == pretty(expected) and found["mode"] == 0o600
          and found["backup"] == pretty(settings) and found["files"] == both and command in found["out"], found)

    # A new file is 600 by itself, so only other permissions show that they are copied.
    old = {"mcpServers": {"doto": {"command": "/old/doto-mcp", "env": {"A": "b"}}}, "last": 1}
    new = {"mcpServers": {"doto": {"command": installed, "env": {"A": "b"}}}, "last": 1}
    found = connect(folder, "moved", pretty(old) + b"\n", mode=0o640)
    check("an old doto entry: only its command changes, and permissions 640 are kept",
          found["exit"] == 0 and found["file"] == pretty(new) + b"\n" and found["mode"] == 0o640
          and found["backup"] == pretty(old) + b"\n", found)

    # Indented unlike the script writes, so that writing it again would show.
    connected = json.dumps({"mcpServers": {"doto": entry}}, indent=4).encode()
    found = connect(folder, "connected", connected, backup=b"an earlier backup")
    check("already connected: says so, and leaves the file and the backup alone",
          found["exit"] == 0 and "already connected" in found["out"] and found["file"] == connected
          and found["backup"] == b"an earlier backup" and found["files"] == both, found)

    found = connect(folder, "missing", None)
    check("no settings file: one is made with only the doto entry, for the user alone",
          found["exit"] == 0 and found["file"] == pretty({"mcpServers": {"doto": entry}}) and found["mode"] == 0o600
          and found["files"] == both[:1], found)

    wrong = []
    for case, bad in (("broken", b'{"a": 1,'), ("list", pretty({"mcpServers": ["doto"]}))):
        found = connect(folder, case, bad)
        if not (found["exit"] == 1 and found["file"] == bad and found["files"] == both[:1]
                and "Nothing was changed." in found["err"]):
            wrong.append("%s: %s" % (case, found))
    check("broken JSON, or mcpServers as a list: exit 1 and nothing changed", not wrong, wrong)


def check_connect_link(folder):
    """A settings file kept elsewhere, with a symbolic link where Claude looks for it."""
    real = os.path.join(folder, "dotfiles", "claude.json")
    path = os.path.join(folder, "Claude", "claude_desktop_config.json")
    os.makedirs(os.path.dirname(real))
    os.makedirs(os.path.dirname(path))
    original = pretty({"mcpServers": {}, "last": 1})
    with open(real, "wb") as file:
        file.write(original)
    os.symlink(real, path)
    ran = script("connect-claude.sh", folder, DOTO_CLAUDE_CONFIG=path)
    found = {"exit": ran.returncode, "err": ran.stderr.decode(), "link": os.path.islink(path),
             "file": read(real), "backup": read(real + ".before-doto")}
    check("settings that are a symbolic link: the real file changes and the link stays",
          found["exit"] == 0 and found["link"] and found["file"] == pretty({"mcpServers": {"doto": {"command": installed}}, "last": 1})
          and found["backup"] == original, found)


def check_duet(folder):
    out = os.path.join(folder, "out")
    variables = {"DOTO_DATA_DIR": folder, "DOTO_OUT": out, "DOTO_MCP": mcp}
    first = script("duet-skill.sh", folder, **variables)
    edited = "# Mis reglas\n\n- Máximo 3 tareas, sin “relleno”.\n".encode()
    with open(os.path.join(folder, "instructions.md"), "wb") as file:
        file.write(edited)
    second = script("duet-skill.sh", folder, **variables)

    front = ("---\nname: doto-tasks\ndescription: Use when the user asks for tasks for doto, their to-do app, "
             "or to break work into small steps they can tick off.\n---\n").encode()
    rules = subprocess.run([mcp, "--rules"], env=dict(os.environ, DOTO_DATA_DIR=folder), capture_output=True, timeout=10)
    names, skill = [], None
    if os.path.exists(os.path.join(out, "doto-tasks.zip")):
        with zipfile.ZipFile(os.path.join(out, "doto-tasks.zip")) as archive:
            names = archive.namelist()
            skill = archive.read(names[-1])
    check("the Duet skill is one file: its front matter, then the rules as they are now",
          first.returncode == second.returncode == 0 and rules.stdout == edited
          and names == ["doto-tasks/SKILL.md"] and skill == front + rules.stdout,
          (first.returncode, first.stderr, second.returncode, second.stderr, names, skill))

    without = script("duet-skill.sh", folder, **dict(variables, DOTO_MCP=os.path.join(folder, "none"),
                                                     DOTO_OUT=os.path.join(folder, "no-out")))
    check("the Duet skill without the connector: says to install, and writes nothing",
          without.returncode == 1 and b"Run ./scripts/install.sh first." in without.stderr
          and not os.path.exists(os.path.join(folder, "no-out")), (without.returncode, without.stderr))

    nowhere = os.path.join(folder, "no data")
    ran = subprocess.run([mcp, "--rules"], env=dict(os.environ, DOTO_DATA_DIR=nowhere), capture_output=True, timeout=10)
    check("--rules before doto was ever opened: exit 1, a message on stderr, nothing made",
          ran.returncode == 1 and ran.stderr.strip() and not ran.stdout and not os.path.exists(nowhere),
          (ran.returncode, ran.stdout[:100], ran.stderr))


def check_output():
    check("only messages on stdout, nothing on stderr, gone within 1 second", not unclean,
          "%d problems. %s" % (len(unclean), "; ".join(unclean[:3])))


def main():
    if not os.access(mcp, os.X_OK):
        check("doto-mcp is in the app", False, "no program at " + mcp)
        return
    with tempfile.TemporaryDirectory(prefix="doto-connector-") as work:
        try:
            template = os.path.join(work, "template")
            os.mkdir(template)
            make_data(template)
            for test in (check_restart, check_memory, check_race, check_change_in_app, check_killed_create, check_killed_update,
                         check_connect, check_connect_link, check_duet):
                folder = os.path.join(work, test.__name__)
                shutil.copytree(template, folder)
                try:
                    test(folder)
                except Exception as error:
                    check(test.__name__, False, repr(error))
            check_output()
        finally:
            for process in running:
                if process.poll() is None:
                    process.kill()
                    process.wait()


main()
print("\nAll connector checks passed." if not failures else "\n%d failed." % failures)
sys.exit(1 if failures else 0)
