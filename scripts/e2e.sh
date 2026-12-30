#!/bin/zsh
# Drives the real app end to end and checks what reached the database. Takes about two minutes.
# Runs on a fake display with throwaway data: your pointer, keyboard and tasks are not touched.
# macOS keeps menus on a real screen, so three flash for a moment in a corner.
# After a failure the folder with the app's log and data is kept, and its path printed.
# An open menu also takes the keyboard, so the script first waits until you have paused for 3 seconds.
cd "${0:A:h}/.."
./scripts/build.sh --debug || exit 1
work=$(mktemp -d); app=$PWD/dist/doto-dev.app; db=$work/data/doto.sqlite; failures=0
swiftc -O scripts/drive.swift -o $work/drive 2>/dev/null || exit 1

stop() { pkill $1 -x doto-dev; while pgrep -x doto-dev >/dev/null; do sleep 0.1; done; sleep 0.4 }
start() { : > $work/log; open -g --env DOTO_DRIVE=${1:-1} --env DOTO_DATA_DIR=$work/data --stdout $work/log --stderr $work/err $app
  # A first launch can take seconds. Go on once it answers.
  for i in {1..100}; do drive "status ready"; grep -q "^STATUS" $work/log && break; sleep 0.05; done; sleep 0.5
}
drive() { $work/drive "$1" }
check() { # name, actual, expected
  if [[ "$2" == "$3" ]]; then echo "ok    $1"; else echo "FAIL  $1\n      got:  $2\n      want: $3"; (( failures++ )); cp $work/log $work/failure-$failures.log; fi
}
shown() { drive "status now"; sleep 0.1; tail -1 $work/log | grep -oE "(Ring|Panel)Window" | sort -u | tr '\n' ' ' | sed 's/ $//' }
field() { drive "status now"; sleep 0.1; grep "^TEXT" $work/log | tail -1 }
pause() {
  for i in {1..240}; do
    (( $(ioreg -c IOHIDSystem | awk '/HIDIdleTime/ {print $NF; exit}') >= 3000000000 )) && return
    sleep 0.5
  done
  echo "You have been busy for two minutes. Run this again when the Mac is idle."; stop; exit 2
}
menu() { drive "sleep 0.4; menu"; sleep 0.1; grep "^MENU" $work/log | tail -1 }
panel() { drive "status now"; sleep 0.1; grep "^PANEL" $work/log | tail -1 }
listening() { drive "status now"; sleep 0.1; grep "^LISTENING" $work/log | tail -1 }
sql() { sqlite3 $db "$1" }
mcp() { # tool, arguments: asks doto-mcp as Claude does, prints what Claude would read
  print -r -- '{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"'$1'","arguments":'$2'}}' |
    DOTO_DATA_DIR=$work/data $app/Contents/MacOS/doto-mcp | json 'd["result"]["content"][0]["text"]'
}
claude_adds() { # how many times 20 tasks, the most one update may add
  local session=$(mcp start_export '{}' | json 'd["sessions"][0]["id"]')
  repeat $1; do
    local plan=$(mcp read_session '{"session_id":"'$session'"}' | json 'json.dumps({"session_id": d["session"]["id"], "revision": d["revision"], "tasks": [{"id": t["id"]} for t in d["open"]] + [{"title": "Claude step %d" % (len(d["open"]) + i)} for i in range(20)]})')
    local reply=$(mcp update_session "$plan")
    [[ $reply == '{'* ]] || echo "update_session refused: $reply"
  done
}
json() { /usr/bin/python3 -c "import json,sys; d=json.load(sys.stdin); print($1)" }
# The main display ends at 2560, where the second one starts. Pushing the pointer past that shows the ring.
push="pointer 1500 -8500; pointer 2600 -8500; sleep 0.3"
open_panel="$push; pointer 2524 -8500; click 38 38; sleep 0.6"
leave="pointer 1500 -8500; sleep 1"

stop; mkdir -p $work/data; start
check "greets at launch" "$(shown)" "RingWindow"
sleep 2.6
check "greeting leaves by itself" "$(shown)" ""
check "with nothing on screen doto does not listen to the pointer" "$(listening)" "LISTENING false"

drive "pointer 2500 -8500; pointer 2600 -8500; sleep 0.03; pointer 3000 -8500; sleep 0.4"
check "crossing between displays shows nothing" "$(shown)" ""
drive "pointer 2600 -8500; sleep 0.4"
check "nor does reaching the edge from the second display" "$(shown)" ""
check "and doto does not listen there" "$(listening)" "LISTENING false"
drive "pointer 4071.5 -8500; sleep 0.4"
check "the second display's own edge shows nothing" "$(shown)" ""
drive "pointer 2559.5 -8500 down; sleep 0.4; pointer 2600 -8500 down; sleep 0.3; pointer 2600 -8500; sleep 0.3"
check "dragging past the edge shows nothing" "$(shown)" ""
drive "$push"
check "pushing past the edge shows the ring" "$(shown)" "RingWindow"
check "on the main display only" "$(grep "^STATUS" $work/log | tail -1 | grep -oE "\{\{.*\}\}")" "{{2486, -8538}, {74, 76}}"
sleep 1.2
check "it leaves if the pointer stays on the second display" "$(shown)" ""
check "and doto stops listening" "$(listening)" "LISTENING false"
drive "pointer 2000 -8500; pointer 2559.5 -8500; sleep 0.4"
check "resting at the edge shows the ring" "$(shown)" "RingWindow"
check "and now it listens" "$(listening)" "LISTENING true"
drive "pointer 2524 -8500; click 38 38; sleep 0.6"
check "clicking the ring opens the panel" "$(shown)" "PanelWindow"

drive "paste 1. PHQ-9 Perú\n2. APEIM\n3. TRSS\n4. SRQ-13; return; sleep 0.5"
check "a pasted list becomes tasks" "$(sql "SELECT group_concat(title, '|') FROM (SELECT title FROM tasks ORDER BY position)")" "PHQ-9 Perú|APEIM|TRSS|SRQ-13"
drive "click 190 122; sleep 0.5; type  v2; return; sleep 0.5"
check "the first click on a row edits it, caret at the end" "$(sql 'SELECT title FROM tasks WHERE position = 1')" "PHQ-9 Perú v2"
drive "click 68 198; sleep 0.2; click 68 198; sleep 1.5"
check "clicking a check again undoes it" "$(sql 'SELECT count(*) FROM tasks WHERE completed_at IS NOT NULL')" "0"
drive "click 68 198; sleep 1.6"
check "checking a task" "$(sql 'SELECT title FROM tasks WHERE completed_at IS NOT NULL')" "TRSS"
drive "hover 190 160; sleep 0.3; click 384 160; sleep 0.5"
check "deleting a task" "$(sql 'SELECT title FROM tasks WHERE deleted_at IS NOT NULL')" "APEIM"
drive "capscmd z; sleep 0.5"
check "undoing the deletion, even with Caps Lock on" "$(sql 'SELECT count(*) FROM tasks WHERE deleted_at IS NOT NULL')" "0"
drive "down 190 122; drag 190 132; drag 190 150; drag 190 170; sleep 0.3; up 190 170; sleep 0.5"
check "dragging reorders" "$(sql "SELECT group_concat(title, '|') FROM (SELECT title FROM tasks WHERE completed_at IS NULL ORDER BY position)")" "APEIM|PHQ-9 Perú v2|SRQ-13"
drive "hover 190 122; sleep 0.3; click 360 122; sleep 0.5; type Ref. 35; return; sleep 0.4"
check "commenting" "$(sql "SELECT c.body || ' on ' || t.title FROM comments c JOIN tasks t ON t.id = c.task_id")" "Ref. 35 on APEIM"

drive "$leave"; pause; drive "$push; pointer 2524 -8500; rpress 38 38"
check "right-clicking the ring opens its menu" "$(menu)" "MENU Open at Login|-|Quit doto"
drive "pointer 1500 -8500; sleep 0.8"
check "the ring stays while its menu is open" "$(shown)" "RingWindow"
drive "closemenu; sleep 0.7; $open_panel; esc; sleep 0.3; rpress 190 122"
check "right-clicking a task opens its menu" "$(menu)" "MENU Edit|Comment|-|Delete"
drive "$leave"
check "the panel stays while a menu is open" "$(shown)" "PanelWindow"
drive "pointer 2400 -8500; pick Comment; sleep 0.5; type half a note; sleep 0.2"

drive "$leave"
check "moving away closes the panel" "$(shown)" ""
check "and doto stops listening again" "$(listening)" "LISTENING false"
drive "$open_panel"
check "an unsent comment is still there, cursor in it" "$(field)" "TEXT half a note {11, 0}"
drive "esc; sleep 0.4"
check "Esc closes the row first" "$(shown)" "PanelWindow"
drive "esc; sleep 1"
check "Esc again closes the panel" "$(shown)" ""

drive "$leave; $open_panel; click 62 66; sleep 0.5; type Bariatrics hub; return; sleep 0.6; type Tabla 2; return; sleep 0.4"
check "a new session has its own list" "$(sql "SELECT s.title || ': ' || t.title FROM tasks t JOIN sessions s ON s.id = t.session_id WHERE s.title <> 'My tasks'")" "Bariatrics hub: Tabla 2"
drive "click 62 66; sleep 0.1; boxes; sleep 0.5; click 190 183; sleep 0.1; boxes; sleep 0.6"
check "only one text box can hold the cursor while screens change" "$(grep "^BOXES" $work/log | tail -2 | tr '\n' ' ')" "BOXES 1 BOXES 1 "
drive "click 388 66; sleep 0.5; click 384 141; sleep 0.5"
check "recovering from History" "$(sql 'SELECT count(*) FROM tasks WHERE completed_at IS NOT NULL')" "0"

pause; drive "click 62 66; sleep 0.5; click 62 66; sleep 0.5; press 354 66; sleep 0.4; closemenu; sleep 0.4; click 190 141; sleep 0.5; status now"; sleep 0.1
check "the first click after a menu counts" "$($work/drive "type marker; return; sleep 0.4"; sql "SELECT s.title FROM tasks t JOIN sessions s ON s.id = t.session_id WHERE t.title = 'marker'")" "My tasks"

drive "type written just before the crash; return; sleep 0.05"
stop -9; start
check "everything survives kill -9" "$(sql 'PRAGMA integrity_check; SELECT count(*) FROM tasks; SELECT title FROM tasks ORDER BY created_at DESC LIMIT 1' | tr '\n' ' ')" "ok 7 written just before the crash "

sleep 2.6
drive "$open_panel; paste $(printf 'extra %s\\n' {1..5}); return; sleep 0.8"
check "the panel grows with its tasks" "$(panel)" "PANEL 687 570 of 1325 clicks=true"
drive "paste $(printf 'more %s\\n' {1..30}); return; sleep 1"
check "it stops growing at the end of the screen" "$(panel)" "PANEL 0 1325 of 1325 clicks=true"
drive "pointer 2400 -7590; sleep 0.05"
check "clicks beside the panel are not taken" "$(panel)" "PANEL 0 1325 of 1325 clicks=false"
stop

# Claude saves while doto runs. Starts from no tasks, so the rows are at known places.
mv $work/data $work/before; mkdir $work/data; start; sleep 2.6
drive "$open_panel; type objective; return; type Send to co-authors; return; sleep 0.5; $leave"
session=$(mcp start_export '{}' | json 'd["sessions"][0]["id"]')
plan=$(mcp read_session '{"session_id":"'$session'"}' | json 'json.dumps({"session_id": d["session"]["id"], "revision": d["revision"], "tasks": [{"title": "Open the template"}, {"id": d["open"][0]["id"], "title": "Write the objective"}, {"id": d["open"][1]["id"]}]})')
reply=$(mcp update_session "$plan")
[[ $reply == '{'* ]] || echo "update_session refused: $reply"  # A saved session comes back as JSON.
drive "$push; speech"; sleep 0.1
check "the ring counts what Claude added" "$(grep -o "Open doto, [0-9]* tasks left" $work/log | tail -1)" "Open doto, 3 tasks left"
drive "pointer 2524 -8500; click 38 38; sleep 0.6; click 190 122; sleep 0.5"
check "the panel shows Claude's new task first" "$(field)" "TEXT Open the template {17, 0}"
drive "esc; sleep 0.4; click 190 160; sleep 0.5"
check "and the reworded task second" "$(field)" "TEXT Write the objective {19, 0}"
check "with the old words as a comment" "$(sql "SELECT c.body || ' on ' || t.title FROM comments c JOIN tasks t ON t.id = c.task_id")" "Was: objective on Write the objective"
drive "esc; sleep 0.4; hover 190 122; sleep 0.3; click 360 122; sleep 0.5; type half a note; sleep 0.2; $leave"; claude_adds 1; drive "$open_panel"
check "an unsent comment keeps the cursor when Claude adds tasks meanwhile" "$(field)" "TEXT half a note {11, 0}"

# Typing must always go somewhere: a field that closes may not take the cursor or the next click with it.
stop; rm -rf $work/data; mkdir $work/data; start; sleep 2.6
open_tasks() { sql "SELECT group_concat(title, '|') FROM (SELECT title FROM tasks WHERE completed_at IS NULL AND deleted_at IS NULL ORDER BY position)" }
drive "$open_panel; paste a\\nb\\nc\\nd; return; sleep 0.8; click 190 160; sleep 0.5; type 2; click 190 122; sleep 0.5; type 1; return; sleep 0.3"
check "clicking from one edit straight to another keeps both" "$(open_tasks)" "a1|b2|c|d"
drive "click 190 122; sleep 0.5; type x; return; sleep 0.3"
check "a row can be edited again right after Return" "$(open_tasks)" "a1x|b2|c|d"
drive "click 190 122; sleep 0.5; click 68 122; sleep 0.5; type e; return; sleep 1.4"
check "after ticking the row being edited, typing adds a task" "$(open_tasks)" "b2|c|d|e"
drive "click 190 160; sleep 0.5; type 3; hover 190 122; sleep 0.3; click 384 122; sleep 0.5; type f; return; sleep 0.5"
check "after deleting a row while editing another, too" "$(open_tasks)" "c3|d|e|f"
stop; rm -rf $work/data; mv $work/before $work/data

# macOS neither scrolls nor cuts slides short on a display nobody can see, so these need the real one.
# The panel appears several times, for a few seconds each, once you have paused.
pause; start onscreen; sleep 2.6
read edge middle <<< $(osascript -l JavaScript -e 'ObjC.import("AppKit"); const f = $.NSScreen.screens.js[0].frame; `${f.origin.x + f.size.width - 0.5} ${f.origin.y + f.size.height / 2}`')
drive "pointer $edge $middle; sleep 0.4; pointer $(( edge - 36 )) $middle; click 38 38; sleep 0.8; scroll -200; sleep 0.4; scroll 5; sleep 0.4"
scrolls=($(grep "^SCROLL" $work/log | awk '{print $2 - $4}'))
check "a long list scrolls to its end and back" "$scrolls" "0 -50"
# Where the list stands now, without moving it. Its end is within 2 points: rows are not whole points tall.
position() { drive "scroll 0; sleep 0.4"; grep "^SCROLL" $work/log | tail -1 | awk '{print ($4 > 0 && $2 == 0) ? "top" : ($4 > 0 && $4 - $2 <= 2) ? "end" : $2 " of " $4}' }
drive "scroll 200; sleep 0.4; paste added by hand; return; sleep 1"
check "a task you add takes the long list to its end" "$(position)" "end"
drive "pointer $(( edge - 300 )) $middle; sleep 0.05; pointer $(( edge - 900 )) $middle; sleep 0.35"
check "after a fast exit the panel is still sliding out" "$(shown)" "PanelWindow"
sleep 1
check "and then it is gone" "$(shown)" ""
check "no errors logged" "$(cat $work/err)" ""

# Claude saves a long list while the panel is closed. It starts short, so the panel also has to grow as it opens.
restart_empty() { stop; pause; rm -rf $work/data; mkdir $work/data; start onscreen; sleep 2.6 }
# Waits for the ring: now and then the first message arrives late, and a pointer that is gone at once shows nothing.
reopen() {
  drive "pointer $edge $middle"
  for i in {1..10}; do [[ $(shown) == RingWindow ]] && break; sleep 0.1; done
  drive "sleep 0.2; pointer $(( edge - 36 )) $middle; click 38 38; sleep 1.2"
}
away="pointer $(( edge - 900 )) $middle; sleep 1"
restart_empty; reopen; drive "paste a\\nb\\nc; return; sleep 0.6; $away"
claude_adds 2; reopen
check "a long list from Claude opens at its top" "$(position)" "top"
# These 20 scroll while the panel grows, and SwiftUI may repeat that scroll when the panel next changes size.
restart_empty; reopen; drive "paste $(printf 'mine %s\\n' {1..20}); return; sleep 1.2; $away"
claude_adds 1; reopen
check "so does one that you had just added many tasks to" "$(position)" "top"
drive "paste $(printf 'more %s\\n' {1..40}); return; sleep 1.2"
check "your next tasks still take it to its end" "$(position)" "end"
drive "$away"; reopen
check "it stays there if Claude adds nothing" "$(position)" "end"
drive "$away"; claude_adds 1; reopen
check "and starts from its top again once Claude does" "$(position)" "top"
# As many rows as just fit. A comment of four lines on the first one then makes the list too long.
restart_empty; reopen
rows=$(( ($(panel | awk '{print $5}') - 131) / 38 ))
drive "paste $(printf 'row %s\\n' {1..$rows}); return; sleep 1.2"; fits=$(position)
drive "hover 190 122; sleep 0.3; click 360 122; sleep 0.5; paste one\\ntwo\\nthree\\nfour; sleep 0.8"
opened=$(position); [[ $opened == [12]" of "* ]] && opened=top  # Now and then macOS moves it a point by itself.
check "a row that you open stays in sight when the list outgrows the panel" "$fits, then $opened" "0 of 0, then top"
check "no errors logged while Claude saved" "$(cat $work/err)" ""
stop
echo; (( failures == 0 )) || { echo "$failures failed. Logs: $work"; exit 1 }
rm -rf $work; echo "All end-to-end checks passed."
