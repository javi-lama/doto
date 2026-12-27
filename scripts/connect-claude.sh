#!/bin/zsh
# Connects doto to the Claude app: adds one entry to its settings and leaves the rest as it was.
# DOTO_CLAUDE_CONFIG names another settings file, for tests.
set -e
mcp=/Applications/doto.app/Contents/MacOS/doto-mcp
config="${DOTO_CLAUDE_CONFIG:-$HOME/Library/Application Support/Claude/claude_desktop_config.json}"
if [[ -z "$DOTO_CLAUDE_CONFIG" ]]; then
  if [[ ! -x $mcp ]]; then
    echo "Run ./scripts/install.sh first." >&2
    exit 1
  fi
  # pgrep does not find the Claude app. An open one would write its settings over this change.
  # Anything but a plain false, an error included, leaves the settings alone.
  state=$(osascript -e 'application id "com.anthropic.claudefordesktop" is running') || state=unknown
  if [[ $state == true ]]; then
    echo "Quit Claude first, then run this in Terminal." >&2
    exit 1
  elif [[ $state != false ]]; then
    echo "Could not tell whether Claude is open. Quit it, then try again." >&2
    exit 1
  fi
fi
/usr/bin/python3 - "$config" "$mcp" <<'PYTHON'
import json, os, shutil, sys, tempfile

path, command = sys.argv[1:]
# A symbolic link stays one: the file it points to is the one changed.
path = os.path.realpath(path)


def stop(why):
    sys.exit("%s %s Nothing was changed." % (path, why))


try:
    with open(path, "rb") as file:
        original = file.read()
except FileNotFoundError:
    original = None

try:
    settings = {} if original is None else json.loads(original)
except ValueError:
    stop("is not valid JSON.")
if not isinstance(settings, dict) or not isinstance(settings.get("mcpServers", {}), dict):
    stop("does not have the shape Claude uses.")
entry = settings.setdefault("mcpServers", {}).setdefault("doto", {})
if not isinstance(entry, dict):
    stop("has a doto entry that is not the shape Claude uses.")
if entry.get("command") == command:
    print("doto is already connected.")
    sys.exit()
entry["command"] = command

text = json.dumps(settings, indent=2, ensure_ascii=False)
if original is not None and original.endswith(b"\n"):
    text += "\n"
data = text.encode()

os.makedirs(os.path.dirname(path) or ".", exist_ok=True)
if original is not None:
    shutil.copy2(path, path + ".before-doto")
# Written beside the file, then renamed over it, so a failure halfway leaves the old settings.
handle, temporary = tempfile.mkstemp(dir=os.path.dirname(path) or ".")
try:
    with os.fdopen(handle, "wb") as file:
        file.write(data)
    if original is not None:
        shutil.copymode(path, temporary)
    os.replace(temporary, path)
finally:
    if os.path.exists(temporary):
        os.remove(temporary)
print("Connected doto. Open Claude to use it.")
PYTHON
echo "For Claude Code in a terminal, run:"
echo "claude mcp add --scope user doto -- $mcp"
