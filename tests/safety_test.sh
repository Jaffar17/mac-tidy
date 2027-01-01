#!/bin/bash
# The paths that can lose work or block sessions, on throwaway repos and fixtures: bash tests/safety_test.sh
set -u
REPO=$(cd "$(dirname "$0")/.." && pwd)
W=$(mktemp -d); KIDS=""; trap 'kill $KIDS 2>/dev/null; rm -rf "$W"' EXIT
printf 'STEP_CONTAINERS=0\n' >"$W/conf"
export MAC_TIDY_STATE=$W/state MAC_TIDY_LOGDIR=$W/logs MAC_TIDY_CONF=$W/conf
# shellcheck source=/dev/null
for f in core activity schedule processes containers report worktrees; do . "$REPO/lib/$f.sh"; done
TMP=$W/tmp; mkdir -p "$TMP" "$STATE"; DRY=1; NOW=$(date +%s)
fail=0
ok() { if eval "$2"; then echo "ok   $1"; else echo "FAIL $1"; fail=1; fi; }
g() { git -C "$1" -c user.name=t -c user.email=t@t -c commit.gpgsign=false "${@:2}" >/dev/null 2>&1; }

# ---- Worktrees: unpushed work is never taken for landed ----
mkdir -p "$W/remote" && git init -q --bare -b develop "$W/remote"
git init -q -b develop "$W/repo"; g "$W/repo" commit --allow-empty -m base; g "$W/repo" remote add origin "$W/remote"; g "$W/repo" push -q origin develop
g "$W/repo" fetch -q origin
g "$W/repo" commit --allow-empty -m "local only"
ok "no origin/HEAD and no origin/main: an unpushed commit still counts" '[ -n "$(unlanded_commits "$W/repo")" ]'
g "$W/repo" remote set-head origin develop
ok "with the default branch known, the same commit counts" '[ -n "$(unlanded_commits "$W/repo")" ]'
g "$W/repo" push -q origin develop; g "$W/repo" fetch -q origin
ok "once pushed, nothing is unlanded" '[ -z "$(unlanded_commits "$W/repo")" ]'
touch "$W/repo/notes.txt"; git -C "$W/repo" config status.showUntrackedFiles no
st=$(git -C "$W/repo" -c status.showUntrackedFiles=all --no-optional-locks status --porcelain)
ok "untracked files show even when the repo hides them" '[ -n "$st" ]'

# ---- State files damaged by a crash don't stop every tick ----
: >"$STATE/last-sample"; echo garbage >"$STATE/last-watch"
ok "an empty timestamp file reads as never" '( sample_due ) 2>/dev/null'
ok "a damaged timestamp file reads as never" '( watch_cooled ) 2>/dev/null'
ok "epoch_of returns the default for junk" '[ "$(epoch_of "$STATE/last-watch" 7)" = 7 ]'

# ---- Locks left by a crash or reboot ----
mkdir -p "$W/lock"; sleep 300 >/dev/null 2>&1 & other=$!; KIDS+=" $other"; echo "$other" >"$W/lock/pid"
ok "a lock held by a pid that is now another program is stale" 'lock_stale "$W/lock" 7200 mac-tidy'
kill "$other" 2>/dev/null; wait "$other" 2>/dev/null
echo $$ >"$W/lock/pid"
ok "a lock held by a live mac-tidy process is not stale" '! lock_stale "$W/lock" 7200 safety_test'
touch -t 202001010000 "$W/lock"
ok "a lock older than its limit is stale" 'lock_stale "$W/lock" 7200 safety_test'
mkdir -p "$STATE/run.lock"; sleep 300 >/dev/null 2>&1 & other=$!; KIDS+=" $other"; echo "$other" >"$STATE/run.lock/pid"
ok "a run lock left by a reused pid doesn't stop runs" 'take_lock'
kill "$other" 2>/dev/null; wait "$other" 2>/dev/null; rm -rf "$STATE/run.lock"

# ---- The gate: stale tickets, old jobs ----
G=$W/gate; mkdir -p "$G"; printf 'GATE=1\nGATE_MAX_JOBS=2\n' >"$G/conf"
mkdir -p "$G/state/gate/queue"; sleep 300 >/dev/null 2>&1 & other=$!; KIDS+=" $other"
touch "$G/state/gate/queue/1000.$other" "$G/state/gate/queue/1001.$other"
: >"$G/ps"
rc=$(echo '{"tool_input":{"command":"pytest -q"}}' | MAC_TIDY_CONF=$G/conf MAC_TIDY_STATE=$G/state MAC_TIDY_LOGDIR=$G/logs MAC_TIDY_GATE_PS=$G/ps MAC_TIDY_GATE_WAIT_S=1 bash "$REPO/claude-gate.sh" >/dev/null 2>&1; echo $?)
kill "$other" 2>/dev/null; wait "$other" 2>/dev/null
ok "tickets whose pid is now another program don't queue anyone" '[ "$rc" = 0 ]'
printf '500 1 02:00 /usr/bin/python3 /v/bin/pytest -q\n510 1 2-03:00:00 docker compose up\n520 1 00:30 node /w/node_modules/.bin/vitest --watch\n530 1 00:40 node /w/node_modules/.bin/jest -w 4\n' >"$G/ps"
jobs=$(MAC_TIDY_CONF=$G/conf MAC_TIDY_STATE=$G/state MAC_TIDY_GATE_PS=$G/ps bash "$REPO/claude-gate.sh" --jobs 2>/dev/null | awk '{print $1}' | tr '\n' ' ')
ok "a fresh test run counts; an attached compose up for days and a watcher don't" '[ "$jobs" = "500 530 " ]'

# ---- Dev daemons hosting work are busy ----
: >"$TMP/daemons"; DONE=(); KEPT=()
sleep 300 >/dev/null 2>&1 & parent=$!; KIDS+=" $parent"
printf '%s|512000|daemon|java|gradle|GradleDaemon\n' "$parent" >"$TMP/bg"
pgrep() { [ "$1" = -qP ] && [ "$2" = "$parent" ]; }
idle_s() { echo 99999; }
DAEMON_IDLE_MIN=30 DAEMON_MAX=3 tidy_daemons 1 >/dev/null
ok "a daemon with a child process is left alone, however idle" '[ ${#DONE[@]} = 0 ] && printf "%s\n" "${KEPT[@]}" | grep -q "running something"'
unset -f pgrep idle_s; . "$REPO/lib/activity.sh"; kill "$parent" 2>/dev/null; wait "$parent" 2>/dev/null

# ---- Testcontainers: protections apply ----
now_iso=$(date -u -v-3d +%Y-%m-%dT%H:%M:%SZ)
cat >"$TMP/inspect.json" <<EOF
[{"Id":"aaaaaaaaaaaa1","Name":"/old","Created":"$now_iso","State":{"Running":false,"FinishedAt":"$now_iso"},"Config":{"Labels":{"org.testcontainers":"true"}},"HostConfig":{"RestartPolicy":{"Name":"no"}}},
 {"Id":"bbbbbbbbbbbb1","Name":"/kept","Created":"$now_iso","State":{"Running":false,"FinishedAt":"$now_iso"},"Config":{"Labels":{"org.testcontainers":"true","mac-tidy.keep":"true"}},"HostConfig":{"RestartPolicy":{"Name":"no"}}},
 {"Id":"cccccccccccc1","Name":"/reused","Created":"$now_iso","State":{"Running":false,"FinishedAt":"$now_iso"},"Config":{"Labels":{"org.testcontainers":"true","org.testcontainers.hash":"x"}},"HostConfig":{"RestartPolicy":{"Name":"no"}}},
 {"Id":"dddddddddddd1","Name":"/running","Created":"$now_iso","State":{"Running":true,"FinishedAt":"0001-01-01T00:00:00Z"},"Config":{"Labels":{"org.testcontainers":"true"}},"HostConfig":{"RestartPolicy":{"Name":"no"}}}]
EOF
filter=$(sed -n "/dk inspect \$(cat \"\$TMP\/tcids\")/,/>\"\$TMP\/tc\"/p" "$REPO/lib/containers.sh" | sed -e '1s/.*jq -r/jq -r/' -e 's/ >"$TMP\/tc"$//')
tc=$(eval "$filter" <"$TMP/inspect.json" 2>/dev/null | tr '\n' ' ')
ok "only the unprotected, exited testcontainer is removed (running ones only with CONTAINER_ACTION=stop)" '[ "$tc" = "aaaaaaaaaaaa " ]'

# ---- Commands built from names can't inject ----
c=$(quit_cmd "Bob's \"App\"; touch $W/pwned")
( eval "set -- $c"; [ "$#" = 3 ] ) && ok "an app name with quotes stays one argument" 'true' || ok "an app name with quotes stays one argument" 'false'
ok "and runs nothing" '[ ! -e "$W/pwned" ]'

# ---- Close with Claude: token, rate limit, close all ----
RUNS=$TMP/runs.jsonl; printf '%s\n' '{"ts":"t1","trigger":"warning","flagged":[{"name":"A","mb":1,"state":"idle","hint":"h","cmd":"echo a"}]}' >"$RUNS"
OPENED=0; open_claude() { OPENED=$((OPENED + 1)); }
claude_open all t1 2>/dev/null
ok "a link with no token at all opens nothing (an old notifier build)" '[ "$OPENED" = 0 ]'
claude_open all t1 wrongtoken 2>/dev/null
ok "a link without the report's token opens nothing" '[ "$OPENED" = 0 ]'
for i in 0 1 2 3 4; do claude_open all "t$i" "$(report_token)" 2>/dev/null; done
ok "at most 3 sessions a minute" '[ "$OPENED" -le 3 ]'
unset -f open_claude
printf 'Chrome\t5000\tin use, 30 processes\tq\techo closed-chrome\nOld\t900\tidle\tq\techo closed-old\n' >"$STATE/recommendations.tsv"
out=$(close_cmd all --yes </dev/null)
ok "close all leaves out what you are using" '[[ $out == *closed-old* && $out != *closed-chrome* ]]'

# ---- A line cut short by a crash doesn't break the history ----
printf '%s\n{"ts":"t2","epoch":%s,"trig' "{\"ts\":\"t1\",\"epoch\":$NOW}" "$NOW" >"$RUNS"
prune_runs
ok "a damaged last line is dropped, the rest kept" '[ "$(wc -l <"$RUNS" | tr -d " ")" = 1 ] && jq -s . "$RUNS" >/dev/null'

# ---- Worktrees open in an editor count as in use (editors run from /) ----
AS=$W/appsupport; export MAC_TIDY_APPSUPPORT=$AS; WT=$W/wt
mkdir -p "$WT/a" "$WT/b" "$WT/c" "$WT/d" "$WT/e" "$AS/Code/User/globalStorage" "$AS/JetBrains/PyCharm2026.1/options"
printf '{"windowsState":{},"backupWorkspaces":{"folders":[{"folderUri":"file://%s"}],"workspaces":[{"id":"1","configURIPath":"file://%s"}],"emptyWindows":[]}}\n' \
  "$(sed 's/ /%20/g' <<<"$WT/a")" "$W/team.code-workspace" >"$AS/Code/User/globalStorage/storage.json"
printf '{"folders":[{"path":"wt/b"},{"path":"wt/e"}]}\n' >"$W/team.code-workspace"
cat >"$AS/JetBrains/PyCharm2026.1/options/recentProjects.xml" <<XML
<map>
  <entry key="$WT/c">
    <value>
      <RecentProjectMetaInfo opened="true" projectWorkspaceId="x">
  </entry>
  <entry key="$WT/d">
    <value>
      <RecentProjectMetaInfo projectWorkspaceId="y">
  </entry>
</map>
XML
printf '1\t0\tx\tx\t/\t/bin/zsh\n' >"$TMP/procs"
editor_folders
ok "an editor that isn't running keeps nothing" '[ -z "$(in_use_by "$WT/a")" ] && [ -z "$(in_use_by "$WT/c")" ]'
printf '1\t0\tx\tx\t/\t/Applications/Visual Studio Code.app/Contents/MacOS/Electron\n2\t0\tx\tx\t/\t/Applications/PyCharm.app/Contents/MacOS/pycharm\n' >"$TMP/procs"
editor_folders
ok "a folder open in VS Code is in use" '[ "$(in_use_by "$WT/a")" = "Visual Studio Code" ]'
ok "every folder in an open VS Code workspace is in use, even on one line" '[ "$(in_use_by "$WT/b")" = "Visual Studio Code" ] && [ "$(in_use_by "$WT/e")" = "Visual Studio Code" ]'
ok "a project open in a JetBrains IDE is in use; a closed recent one isn't" '[ "$(in_use_by "$WT/c")" = "JetBrains IDE" ] && [ -z "$(in_use_by "$WT/d")" ]'
ok "a window on one folder doesn't hold its siblings" '[ -z "$(in_use_by "$WT/d")" ]'

# ---- The gate reads heredocs the way bash does ----
nh() { without_heredocs <<<"$1" | grep -cE "$GATE_HEAVY"; }
c1=$'git commit -m "see <<EOF"\npytest'
c2=$'cat <<A <<B\npytest a\nA\npytest b\nB\nmake test'
c3=$'cat <<\\EOF\npytest\nEOF\nls'
c4=$'git commit -m "msg\nrun <<EOF\n"\npytest'
c5=$'echo $((1<<2))\npytest'
c6=$'git commit -m "$(cat <<\'EOF\'\nFix flaky suite\npytest tests/ now passes; make test too\nEOF\n)"'
c7=$'gh pr create --title x --body "$(cat <<\'EOF\'\n## Test plan\nyarn test\nEOF\n)"'
c8=$'echo $\'a\\\'b <<X\'\npytest'
c9=$'echo $((x << y))\n(( n <<= 1 ))\npytest'
c10=$'cat <<EOF \\\n  | sort\nbody\nEOF\nls'
ok "<< inside quotes starts no heredoc: the next command still counts" '[ "$(nh "$c1")" = 1 ]'
ok "two heredocs on one line: both bodies skipped, the command after counts" '[ "$(nh "$c2")" = 1 ]'
ok "<<\\EOF is a heredoc" '[ "$(nh "$c3")" = 0 ]'
ok "a quoted string over several lines hides its <<" '[ "$(nh "$c4")" = 1 ]'
ok "an arithmetic shift is not a heredoc" '[ "$(nh "$c5")" = 1 ] && [ "$(nh "$c9")" = 1 ]'
ok "a commit message in \"\$(cat <<'EOF' ...)\" is text" '[ "$(nh "$c6")" = 0 ]'
ok "a PR body in \"\$(cat <<'EOF' ...)\" is text" '[ "$(nh "$c7")" = 0 ]'
ok "an escaped quote in \$'...' doesn't end it" '[ "$(nh "$c8")" = 1 ]'
ok "a heredoc line ending in a backslash continues before the body" '[ "$(without_heredocs <<<"$c10" | grep -c sort)" = 1 ]'

# ---- Defaults scale with the Mac ----
sz() { MAC_TIDY_RAM_MB=$1 MAC_TIDY_NCPU=$2 bash -c '. "$0/lib/core.sh"; echo "$PANTSD_MAX $PANTSD_MAX_WATCH $PANTSD_MAX_EMERGENCY $DAEMON_MAX $GATE_MAX_JOBS $FLAG_APP_MB $BG_CLEAN_MIN_MB $WATCH_SWAP_GROWTH_MB"' "$REPO" 2>/dev/null; }
ok "128 GB flags stay at 8 GB an app, 4 GB a process" '[ "$(MAC_TIDY_RAM_MB=131072 bash -c ". \"\$0/lib/core.sh\"; echo \$FLAG_APP_MB \$FLAG_PROC_MB" "$REPO" 2>/dev/null)" = "8192 4096" ]'
ok "16 GB, 10 CPUs: the old defaults" '[ "$(sz 16384 10)" = "3 2 2 3 2 2048 327 512" ]'
ok "8 GB, 8 CPUs: one of each, smaller sizes" '[ "$(sz 8192 8)" = "1 1 1 1 1 1024 163 256" ]'
ok "128 GB, 16 CPUs: more daemons, jobs bounded by CPUs" '[ "$(sz 131072 16)" = "25 16 16 25 4 8192 2621 4096" ]'
printf 'PANTSD_MAX=5\nGATE_MAX_JOBS=abc\n' >"$W/conf2"
ok "a value in the conf wins; a bad one falls back to the scaled value" '[ "$(MAC_TIDY_CONF=$W/conf2 sz 16384 10 | cut -d" " -f1-5)" = "5 3 3 3 2" ]'

exit $fail
