#!/bin/zsh
# Builds doto, installs it in /Applications, turns on Open at Login and opens it. Tasks are kept.
set -e
cd "${0:A:h}/.."
./scripts/build.sh
if pgrep -x doto >/dev/null; then
  pkill -x doto
  while pgrep -x doto >/dev/null; do sleep 0.1; done
fi
rm -rf /Applications/doto.app
ditto dist/doto.app /Applications/doto.app
open /Applications/doto.app --args --open-at-login
echo "Installed /Applications/doto.app"
