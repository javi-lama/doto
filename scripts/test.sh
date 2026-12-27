#!/bin/zsh
# Runs the unit tests. Extra arguments go to `swift test`, e.g. --filter EdgeTracker
# Stops if the build fails, so an old test binary can never report success. -v lists passing tests too.
cd "${0:A:h}/.." && source scripts/env.sh
show='✘|↳|PERF|Test run'
if [[ "$1" == "-v" ]]; then show="$show|✔"; shift; fi
log=$(mktemp)
if ! swift build --build-tests >"$log" 2>&1; then
  sed $'s/\x1b\\[[0-9;]*m//g' "$log" | grep -vE "swift-frontend|SwiftCompile" | grep -A4 "error:" | cut -c1-200 | head -40
  echo "BUILD FAILED"
  exit 1
fi
grep -E "\.swift:[0-9]+:[0-9]+: .*warning:" "$log" | sort -u
swift test --skip-build "$@" 2>&1 | grep -E "$show"
exit ${pipestatus[1]}
