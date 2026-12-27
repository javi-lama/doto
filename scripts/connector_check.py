"""Checks the real doto-mcp the way Claude runs it: one process, one JSON message per line.

Run by scripts/connector.sh with the path to doto-mcp. All data is in a temporary folder.
"""
import json, os, random, shutil, sqlite3, subprocess, sys, tempfile, threading, time

mcp = os.path.abspath(sys.argv[1])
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
            self.process.wait(timeout=1)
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
    database = sqlite3.connect(os.path.join(folder, "doto.sqlite"), timeout=5)
    try:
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


def check_kill(folder, rounds=120, longest=0.008):
    # A save takes about 4 ms from the request, so this kills before, during and after it.
    tasks = [{"title": "Step %d" % i, "comment": "Comment %d" % i} for i in range(1, 21)]
    wrong, saved, unsaved = [], 0, 0
    for number in range(rounds):
        name = "Killed %d" % number
        server = Server(folder)
        server.call("create_session", name=name, tasks=tasks)
        time.sleep(random.uniform(0, longest))
        server.process.kill()
        server.process.wait()
        # A reply the kill cut short is not the program's doing.
        said = [parse(line) for line in server.drain() if line.endswith(b"\n")]

        found = rows(folder, "SELECT count(t.id), count(c.id) FROM sessions s LEFT JOIN tasks t ON t.session_id = s.id "
                             "LEFT JOIN comments c ON c.task_id = t.id WHERE s.title = ? GROUP BY s.id", name)
        # Nothing may be left of a session that is not there.
        total = rows(folder, "SELECT (SELECT count(*) FROM tasks), (SELECT count(*) FROM comments)")[0]
        integrity = rows(folder, "PRAGMA integrity_check")
        saved += found == [(20, 20)]
        unsaved += not found
        if (found not in ([], [(20, 20)]) or total != (20 * saved, 20 * saved) or integrity != [("ok",)]
                or (said and not found)):
            wrong.append("round %d: (tasks, comments) %s, in all %s, integrity %s, answered %s"
                         % (number, found, total, integrity[0][0], bool(said)))
            break  # The totals are off from here on.
    check("killed while saving, %d rounds: all of a session or none of it" % rounds, not wrong, "; ".join(wrong))
    # Without both outcomes the kills never straddled the save, and the line above shows nothing.
    check("the kills fell on both sides of the save: %d saved, %d not" % (saved, unsaved),
          saved > 0 and unsaved > 0, "change the range of the delay")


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
            for test in (check_restart, check_race, check_kill):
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
