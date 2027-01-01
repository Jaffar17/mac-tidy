#!/bin/bash
# Claude Code PreToolUse hook: before a session starts Docker, Pants or test work, wait until the Mac has room.
# Waiting sessions queue first come, first served, and the hook lets each through as soon as there is room,
# so nobody has to retry by hand. Light commands (docker ps, git, ls...) pass at once. Any failure lets the
# command run: a broken gate must never block a session.
#   claude-gate.sh          the hook: reads the hook JSON on stdin; exit 0 runs the command, exit 2 = keep waiting
#   claude-gate.sh --wait   wait in the queue for room (at most GATE_RETRY_WAIT_S), for a session to run before a retry
#   claude-gate.sh --jobs   list the heavy jobs it counts right now
set -uo pipefail
REPO=$(cd "$(dirname "$0")" && pwd)
export PATH="/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin:$PATH"

MODE=hook cmd=""
case ${1:-} in
  --wait) MODE=wait; cmd="(waiting for room)" ;;
  --jobs) MODE=jobs ;;
  *)
    cmd=$(jq -r '.tool_input.command // empty' 2>/dev/null) || exit 0
    # Cheap word check before loading anything: most commands are light.
    extra=$(sed -n 's/^GATE_EXTRA=//p' "${MAC_TIDY_CONF:-$REPO/mac-tidy.conf}" 2>/dev/null | tail -1)
    extra=${extra%%[[:space:]]#*}; extra=${extra//[\"\']/}; extra=${extra%%[[:space:]]*}
    grep -qE "docker|colima|nerdctl|podman|pants|pytest|py\.test|go +test|make|yarn|pnpm|npm|jest|vitest|cargo|gradle|mvn|bazel|buck2|sbt|rspec|rake|rails|swift|dotnet|xcodebuild|mix|phpunit|tox|nox|ctest${extra:+|$extra}" <<<"$cmd" || exit 0 ;;
esac

for f in core schedule; do . "$REPO/lib/$f.sh" || exit 0; done
TRIGGER=gate
[ -n "${MAC_TIDY_GATE_WAIT_S:-}" ] && GATE_WAIT_S=$MAC_TIDY_GATE_WAIT_S   # for tests
[ "$GATE" = 1 ] || [ "$MODE" = jobs ] || exit 0
[ "$MODE" = hook ] && { grep -qE "$GATE_HEAVY" <<<"$(without_heredocs <<<"$cmd" | sed -E "s/$GATE_LIGHT/ /g")" || exit 0; }
[ "$MODE" = wait ] && GATE_WAIT_S=$GATE_RETRY_WAIT_S
NOW=$(date +%s)
HELD=$STATE/gate/held QUEUE=$STATE/gate/queue LOCKD=$STATE/gate/lock
mkdir -p "$HELD" "$QUEUE" || exit 0

# Real heavy jobs: busy pantsd (one with children), Docker builds/runs, test runners. A runner under pantsd or
# under another runner is part of that job. Shell wrappers (Claude runs commands as zsh -c '...') are ignored.
real_jobs() {
  { if [ -n "${MAC_TIDY_GATE_PS:-}" ]; then cat "$MAC_TIDY_GATE_PS"; else ps -axo pid=,ppid=,etime=,command=; fi; } | GATE_EXTRA="$GATE_EXTRA" awk -v maxs=$((GATE_JOB_MAX_MIN * 60)) '
    BEGIN { extra = ENVIRON["GATE_EXTRA"] }
    function secs(t,  d, a, n) { d=0; if (t ~ /-/) { d=t; sub(/-.*/, "", d); sub(/^[^-]*-/, "", t) } n=split(t, a, ":")
      return d*86400 + (n==3 ? a[1]*3600+a[2]*60+a[3] : a[1]*60+a[2]) }
    function wrapper(c) { return c ~ /^(\/bin\/|\/usr\/bin\/)?(zsh|bash|sh) (-[a-z]+ )*-c / }
    function runner(c) {
      return c ~ /(^|\/)(pytest|py\.test)( |$)/ || c ~ /(^|\/)python[0-9.]*( -[^ ]+)* (-m pytest|[^ ]*\/(pytest|py\.test))( |$)/ ||
             c ~ /(^|\/)go test( |$)/ || c ~ /(^|\/)(jest|vitest)( |$)/ || c ~ /(^|\/)node( -[^ ]+)* [^ ]*\/(jest|vitest)(\.[mc]?js)?( |$)/ ||
             c ~ /(^|\/)docker(-compose)?( +-[^ ]+( [^- ][^ ]*)?)* +((compose|buildx)( +-[^ ]+( [^- ][^ ]*)?)* +)?(run|build|up)( |$)/ ||
             c ~ /(^|\/)(cargo( \+[^ ]+)? (build|test|check|clippy|bench|nextest)|bazel(isk)? (build|test|coverage)|buck2 (build|test)|swift-(build|test)|dotnet (build|test)|xcodebuild|mix (test|compile)|phpunit|rspec|tox|nox|ctest)( |$)/ ||
             (c ~ /GradleWrapperMain|org\.gradle\.launcher\.GradleMain|plexus\.classworlds\.launcher\.Launcher/ && c !~ /bootRun|quarkusDev|spring-boot:run|exec:java|jetty:run| run( |$)/) ||
             (extra != "" && c ~ ("(^|/)(" extra ")( |$)"))
    }
    function under(p,  q, i) {
      q = par[p]
      for (i = 0; i < 12 && q > 1; i++) { if (cmd[q] ~ /^pantsd \[/ || (!wrapper(cmd[q]) && runner(cmd[q]))) return 1; q = par[q] }
      return 0
    }
    # Runners older than GATE_JOB_MAX_MIN (a dev server, docker compose up in a terminal, a watcher) stop counting.
    { pid=$1; ppid=$2; old[pid]=0
      if ($3 ~ /^([0-9]+-)?[0-9]+(:[0-9]+)+$/) { old[pid]=(secs($3) > maxs); $3="" }
      $1=$2=""; sub(/^ +/, ""); cmd[pid]=$0; par[pid]=ppid }
    END {
      for (p in cmd) if (cmd[p] ~ /^pantsd \[/) pd[p]=1
      for (p in cmd) {
        c = cmd[p]
        if (p in pd || wrapper(c)) continue
        if (par[p] in pd && !(par[p] in seen)) { seen[par[p]]=1; print par[p] " " substr(cmd[par[p]], 1, 90) }
        else if (runner(c) && !under(p) && !old[p] && c !~ / --watch(All)?( |=|$)/ && !(c ~ /vitest/ && c ~ / (-w|watch|dev)( |$)/)) print p " " substr(c, 1, 90)
      }
    }' | sort -u -k1,1
}

# Commands let through recently whose processes have not shown up yet. Each records how many jobs there would
# be once it started; it is dropped as soon as that many are running, or after GATE_HOLD_S.
held_jobs() { # held_jobs <real job count>
  local r t want c
  for r in "$HELD"/*; do
    [ -f "$r" ] || continue
    t=$(stat -f %m "$r" 2>/dev/null) || continue
    IFS='|' read -r want c <"$r"
    if [ $((NOW - t)) -ge "$GATE_HOLD_S" ] || [ "$1" -ge "${want:-0}" ] 2>/dev/null; then rm -f "$r"; continue; fi
    echo "held $(basename "$r") ${c:0:90}"
  done
}

if [ "$MODE" = jobs ]; then real_jobs; held_jobs "$(real_jobs | grep -c .)"; exit 0; fi

TICKET="$QUEUE/$NOW.$$"
: >"$TICKET"; trap 'rm -f "$TICKET"; [ "$(cat "$LOCKD/pid" 2>/dev/null)" = $$ ] && rm -rf "$LOCKD"' EXIT

# Sessions queued before this one and still waiting (tickets of hooks that died are dropped).
ahead() {
  local t n=0
  for t in "$QUEUE"/*; do
    [ -f "$t" ] && [ "$t" != "$TICKET" ] || continue
    # Dead hooks, reused pids and tickets older than any wait are left over from a crash or reboot.
    if ! kill -0 "${t##*.}" 2>/dev/null || ! ps -o command= -p "${t##*.}" 2>/dev/null | grep -q claude-gate ||
      [ $(( NOW - $(stat -f %m "$t" 2>/dev/null || echo "$NOW") )) -gt 1920 ]; then rm -f "$t"; continue; fi   # past the hook's 1800 s timeout
    [[ $(basename "$t") < $(basename "$TICKET") ]] && n=$((n + 1))
  done
  echo "$n"
}
# One hook at a time between counting and reserving, so two cannot take the same free slot.
lock() {
  local i holder
  for i in 1 2 3 4 5 6 7 8 9 10; do
    mkdir "$LOCKD" 2>/dev/null && { echo $$ >"$LOCKD/pid"; return 0; }
    lock_stale "$LOCKD" 20 claude-gate && rm -rf "$LOCKD"
    sleep 0.3
  done
  return 1
}
unlock() { rm -rf "$LOCKD"; }

tight_reason() {
  local p; p=$(mem_pressure)
  if [ "$p" -ge 4 ]; then echo "memory pressure is critical"
  elif memory_low || { [ "$p" -ge 2 ] && [ "$(swap_used_mb)" -ge "$(flag_swap_mb)" ]; }; then
    echo "memory is tight (swap $(( $(swap_used_mb) / 1024 )) GB, free $(mem_free_pct)%)"
  fi
}

START=$NOW waited=0 jobs="" reason="" n=0 a=0
while :; do
  if lock; then
    real=$(real_jobs); nr=$(grep -c . <<<"$real")
    jobs=$(printf '%s\n%s\n' "$real" "$(held_jobs "$nr")" | grep .)
    n=$(grep -c . <<<"$jobs")
    reason=$(tight_reason)
    a=$(ahead)
    # Room once those queued earlier have theirs. One heavy job may always run unless memory pressure is
    # critical, so the sessions never all wait on each other.
    if { [ -z "$reason" ] && [ $((n + a)) -lt "$GATE_MAX_JOBS" ]; } || { [ "$n" -eq 0 ] && [ "$a" -eq 0 ] && [ "$(mem_pressure)" -lt 4 ]; }; then
      if [ "$MODE" = wait ]; then unlock; echo "mac-tidy: there is room now; run your command."; exit 0; fi
      printf '%s|%s\n' "$((nr + 1 + $(grep -c '^held' <<<"$jobs")))" "${cmd//$'\n'/ }" >"$HELD/$NOW.$$"
      unlock
      [ "$waited" -gt 0 ] && log "let a Claude session through after $((waited / 60)) min: ${cmd:0:100}"
      exit 0
    fi
    unlock
  fi
  [ "$waited" -ge "$GATE_WAIT_S" ] && break
  sleep 10; NOW=$(date +%s); waited=$((NOW - START))
done

why=${reason:-"$n heavy jobs are already running (limit $GATE_MAX_JOBS)"}
[ "$a" -gt 0 ] && why+="; $a session(s) queued ahead of you"
if [ "$MODE" = wait ]; then echo "mac-tidy: still no room ($why). Run this again, then your command."; exit 0; fi
log "a Claude session is still waiting after $((waited / 60)) min (${why}): ${cmd:0:100}"
{
  echo "mac-tidy: this needs memory the Mac does not have yet: $why."
  [ -n "$jobs" ] && { echo "Running:"; sed 's/^/  /' <<<"$jobs" | head -6; }
  echo "Keep going on your own; do not stop or ask the user. Run: bash \"$REPO/claude-gate.sh\" --wait"
  echo "Give that command the Bash tool's longest timeout (600000 ms): it can wait up to $((GATE_RETRY_WAIT_S / 60)) minutes, longer than the default 2."
  echo "It returns as soon as there is room (it waits in the queue). Then rerun the same command. Repeat if it says there is still no room."
  echo "Do not work around this check: it lets parallel sessions take turns instead of running the Mac out of memory."
} >&2
exit 2
