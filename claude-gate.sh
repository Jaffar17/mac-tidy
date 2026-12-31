#!/bin/bash
# Claude Code PreToolUse hook: before a session starts Docker, Pants or test work, wait until the Mac has room.
# Reads the hook's JSON on stdin. Exit 0 lets the command run; exit 2 tells the session to wait and retry.
# Light commands (docker ps, git, ls...) pass at once.
set -uo pipefail
REPO=$(cd "$(dirname "$0")" && pwd)
export PATH="/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin:$PATH"

cmd=$(jq -r '.tool_input.command // empty' 2>/dev/null)
[ -n "$cmd" ] || exit 0

for f in core schedule; do . "$REPO/lib/$f.sh"; done
TRIGGER=gate
[ -n "${MAC_TIDY_GATE_WAIT_S:-}" ] && GATE_WAIT_S=$MAC_TIDY_GATE_WAIT_S   # for tests
[ "$GATE" = 1 ] || exit 0
grep -qE "$GATE_HEAVY" <<<"$cmd" || exit 0
NOW=$(date +%s)
GATE_DIR=$STATE/gate
mkdir -p "$GATE_DIR"

# Heavy work running now: busy pantsd, Docker builds/runs, test runners (pytest workers count once), plus
# commands this gate let through in the last GATE_HOLD_S that may not have started their processes yet.
running_jobs() {
  ps -axo pid=,ppid=,command= | awk -v me=$$ '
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
  find "$GATE_DIR" -type f -mtime -1 2>/dev/null | while read -r r; do
    [ $((NOW - $(stat -f %m "$r"))) -lt "$GATE_HOLD_S" ] && echo "reserved $(cat "$r")" || rm -f "$r"
  done
}

tight_reason() {
  if [ "$(mem_pressure)" -ge 4 ]; then echo "memory pressure is critical"
  elif flag_zone || memory_low; then echo "memory is tight (swap $(( $(swap_used_mb) / 1024 )) GB, free $(mem_free_pct)%)"
  fi
}

waited=0 jobs="" reason=""
while :; do
  jobs=$(running_jobs | sort -u -k2,2)
  n=$(grep -c . <<<"$jobs")
  reason=$(tight_reason)
  # One heavy job may always run unless memory is critical, so the sessions never all wait on each other.
  if { [ -z "$reason" ] && [ "$n" -lt "$GATE_MAX_JOBS" ]; } || { [ "$n" -eq 0 ] && [ "$(mem_pressure)" -lt 4 ]; }; then
    printf '%s\n' "${cmd:0:80}" >"$GATE_DIR/$$.$NOW"
    [ "$waited" -gt 0 ] && log "let through after ${waited}s: ${cmd:0:100}"
    exit 0
  fi
  [ "$waited" -ge "$GATE_WAIT_S" ] && break
  sleep 15; waited=$((waited + 15)); NOW=$(date +%s)
done

why=${reason:-"$n heavy jobs are already running (limit $GATE_MAX_JOBS)"}
log "asked a Claude session to wait (${why}): ${cmd:0:100}"
{
  echo "mac-tidy: the Mac has no room for this right now: $why."
  [ -n "$jobs" ] && { echo "Running:"; sed 's/^/  /' <<<"$jobs" | head -6; }
  echo "Wait, then retry the same command: run 'sleep 120' first, or do other work that needs no Docker, Pants or tests in the meantime."
  echo "Do not work around this check; it stops the Mac running out of memory while several sessions work in parallel."
} >&2
exit 2
