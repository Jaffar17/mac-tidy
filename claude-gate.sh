#!/bin/bash
# Claude Code PreToolUse hook: before a session starts Docker, Pants or test work, wait until the Mac has room.
# Waiting sessions queue first come, first served, and the hook lets each through as soon as there is room,
# so nobody has to retry by hand. Light commands (docker ps, git, ls...) pass at once.
#   claude-gate.sh          the hook: reads the hook JSON on stdin; exit 0 runs the command, exit 2 = keep waiting
#   claude-gate.sh --wait   wait in the queue for room (at most GATE_RETRY_WAIT_S), for a session to run before a retry
set -uo pipefail
REPO=$(cd "$(dirname "$0")" && pwd)
export PATH="/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin:$PATH"

WAIT_ONLY=0
if [ "${1:-}" = --wait ]; then WAIT_ONLY=1; cmd="(waiting for room)"
else cmd=$(jq -r '.tool_input.command // empty' 2>/dev/null); [ -n "$cmd" ] || exit 0; fi

for f in core schedule; do . "$REPO/lib/$f.sh"; done
TRIGGER=gate
[ -n "${MAC_TIDY_GATE_WAIT_S:-}" ] && GATE_WAIT_S=$MAC_TIDY_GATE_WAIT_S   # for tests
[ "$GATE" = 1 ] || exit 0
[ "$WAIT_ONLY" = 1 ] || grep -qE "$GATE_HEAVY" <<<"$cmd" || exit 0
[ "$WAIT_ONLY" = 1 ] && GATE_WAIT_S=$GATE_RETRY_WAIT_S
NOW=$(date +%s)
HELD=$STATE/gate/held QUEUE=$STATE/gate/queue
mkdir -p "$HELD" "$QUEUE"
TICKET="$QUEUE/$NOW.$$"
: >"$TICKET"; trap 'rm -f "$TICKET"' EXIT

# Heavy work running now: busy pantsd, Docker builds/runs, test runners (pytest workers count once), plus
# commands this gate let through in the last GATE_HOLD_S that may not have started their processes yet.
running_jobs() {
  [ -n "${MAC_TIDY_GATE_NO_PS:-}" ] || ps -axo pid=,ppid=,command= | awk '
    # under(p): an ancestor is pantsd or another test runner, so this one is already counted.
    function under(p,  q, i) { q = par[p]; for (i = 0; i < 8 && q > 1; i++) { if (cmd[q] ~ /^pantsd \[|pytest/) return 1; q = par[q] } return 0 }
    { pid=$1; ppid=$2; $1=$2=""; sub(/^ +/, ""); cmd[pid]=$0; par[pid]=ppid }
    END {
      for (p in cmd) {
        c = cmd[p]
        if (c ~ /^pantsd \[/) { pd[p]=1; continue }
        if (c ~ /(^|\/)docker(-compose)? +(compose +)?(run|build|up|buildx)( |$)/ || c ~ /(^|\/)go test( |$)/ ||
            (c ~ /(^|[\/ ])(pytest|py\.test)( |$)/ && !under(p)))
          print "job " p " " substr(c, 1, 80)
      }
      for (p in cmd) if (par[p] in pd && !(par[p] in seen)) { seen[par[p]]=1; print "job " par[p] " " substr(cmd[par[p]], 1, 80) }
    }'
  local r
  for r in "$HELD"/*; do
    [ -f "$r" ] || continue
    if [ $((NOW - $(stat -f %m "$r"))) -lt "$GATE_HOLD_S" ]; then echo "reserved $(basename "$r") $(cat "$r")"; else rm -f "$r"; fi
  done
}

# Sessions queued before this one and still waiting (tickets of hooks that died are dropped).
ahead() {
  local t n=0
  for t in "$QUEUE"/*; do
    [ -f "$t" ] && [ "$t" != "$TICKET" ] || continue
    kill -0 "${t##*.}" 2>/dev/null || { rm -f "$t"; continue; }
    [[ $(basename "$t") < $(basename "$TICKET") ]] && n=$((n + 1))
  done
  echo "$n"
}

tight_reason() {
  if [ "$(mem_pressure)" -ge 4 ]; then echo "memory pressure is critical"
  elif flag_zone || memory_low; then echo "memory is tight (swap $(( $(swap_used_mb) / 1024 )) GB, free $(mem_free_pct)%)"
  fi
}

waited=0 jobs="" reason="" n=0 a=0
while :; do
  jobs=$(running_jobs | sort -u -k2,2)
  n=$(grep -c . <<<"$jobs")
  reason=$(tight_reason)
  a=$(ahead)
  # Room for this one once those queued earlier have theirs. One heavy job may always run unless memory
  # pressure is critical, so the sessions never all wait on each other.
  if { [ -z "$reason" ] && [ $((n + a)) -lt "$GATE_MAX_JOBS" ]; } || { [ "$n" -eq 0 ] && [ "$a" -eq 0 ] && [ "$(mem_pressure)" -lt 4 ]; }; then
    if [ "$WAIT_ONLY" = 1 ]; then echo "mac-tidy: there is room now; run your command."; exit 0; fi
    printf '%s\n' "${cmd:0:80}" >"$HELD/$$.$NOW"
    [ "$waited" -gt 0 ] && log "let a Claude session through after $((waited / 60)) min: ${cmd:0:100}"
    exit 0
  fi
  [ "$waited" -ge "$GATE_WAIT_S" ] && break
  sleep 10; waited=$((waited + 10)); NOW=$(date +%s)
done

why=${reason:-"$n heavy jobs are already running (limit $GATE_MAX_JOBS)"}
[ "$a" -gt 0 ] && why+="; $a session(s) queued ahead of you"
if [ "$WAIT_ONLY" = 1 ]; then echo "mac-tidy: still no room ($why). Run this again, then your command."; exit 0; fi
log "a Claude session is still waiting after $((waited / 60)) min (${why}): ${cmd:0:100}"
{
  echo "mac-tidy: this needs memory the Mac does not have yet: $why."
  [ -n "$jobs" ] && { echo "Running:"; sed 's/^/  /' <<<"$jobs" | head -6; }
  echo "Keep going on your own; do not stop or ask the user. Run: bash \"$REPO/claude-gate.sh\" --wait"
  echo "It returns as soon as there is room (it waits in the queue). Then rerun the same command. Repeat if it says there is still no room."
  echo "Do not work around this check: it lets parallel sessions take turns instead of running the Mac out of memory."
} >&2
exit 2
