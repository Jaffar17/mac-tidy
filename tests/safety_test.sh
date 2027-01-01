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

exit $fail
