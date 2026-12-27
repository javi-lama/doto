#!/bin/zsh
# Checks doto-mcp as a real process (restarts, two writers at once, killed while saving) and the set-up scripts.
# Takes under a minute. Uses throwaway data and shows no window: your tasks are not touched.
cd "${0:A:h}/.."
./scripts/build.sh --debug || exit 1
/usr/bin/python3 scripts/connector_check.py dist/doto-dev.app/Contents/MacOS/doto-mcp
