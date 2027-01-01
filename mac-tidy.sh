#!/bin/bash
# mac-tidy: a memory manager for engineers on a Mac.
#   mac-tidy.sh tick              what launchd runs every minute: tracks activity, runs whatever is due
#   mac-tidy.sh run               full tidy now (processes, apps, containers, worktrees)
#   mac-tidy.sh dry-run           show what run would do, change nothing
#   mac-tidy.sh watch [--force]   memory-only tidy if memory is low (--force: now)
#   mac-tidy.sh stats [today|N] [--json]   what it did today or over N days, and the Mac now
#   mac-tidy.sh log [N|-f]        the last N runs in detail, or follow the log
#   mac-tidy.sh report [--no-open]  HTML dashboard of the last 30 days
#   mac-tidy.sh config            every setting and its current value
#   mac-tidy.sh version           the installed version
#   mac-tidy.sh close [n...|all|--claude|--copy]  what to close and the command for each; run, copy or hand to Claude
# Settings: mac-tidy.conf beside this script (see mac-tidy.conf.example; defaults in lib/core.sh).
set -uo pipefail

REPO=$(cd "$(dirname "$0")" && pwd)
export PATH="/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin:$HOME/.local/bin:$PATH"
for f in core activity schedule processes containers worktrees report; do
  # shellcheck source=/dev/null
  . "$REPO/lib/$f.sh"
done
TMP=$(mktemp -d "${TMPDIR:-/tmp}/mac-tidy.XXXXXX")
trap cleanup EXIT

MODE=${1:-help}; [ $# -gt 0 ] && shift
FORCE=0 ARGS=()
for a in "$@"; do case $a in --force) FORCE=1 ;; --dry-run) DRY=1 ;; *) ARGS+=("$a") ;; esac; done
[ "$MODE" = dry-run ] && DRY=1
# A dry run works on a copy of the state, so it never uses up a scheduled run or moves the idle clocks.
if [ "$DRY" = 1 ]; then cp -R "$STATE" "$TMP/state" 2>/dev/null || mkdir -p "$TMP/state"; rm -rf "$TMP/state/run.lock"; STATE=$TMP/state; fi

full_run() {
  take_lock || { log "another run is in progress"; return 0; }
  FREE_BEFORE=$(mem_free_pct)
  log "start: free memory ${FREE_BEFORE}%, pressure $(mem_pressure)"
  snapshot_procs 1
  sample_all
  [ "$STEP_PROCESSES" = 1 ] && tidy_processes 1
  [ "$STEP_WORKTREES" = 1 ] && tidy_worktrees
  [ "$STEP_CONTAINERS" = 1 ] && tidy_containers 1
  snapshot_procs 0
  [ "$STEP_PROCESSES" = 1 ] && flag_heavy
  record_run
  [ "$DRY" = 1 ] || echo "$NOW" >"$STATE/last-warn"
  LEVEL=1 summary "mac-tidy"
}

memory_run() {
  take_lock || return 0
  FREE_BEFORE=$(mem_free_pct)
  [ "$DRY" = 1 ] || echo "$NOW" >"$STATE/last-watch"
  log "low memory: free ${FREE_BEFORE}%, pressure $(mem_pressure)"
  snapshot_procs 0
  sample_all
  [ "$STEP_PROCESSES" = 1 ] && tidy_processes "${FACTOR:-2}"
  [ "$STEP_CONTAINERS" = 1 ] && tidy_containers 2
  snapshot_procs 0
  flag_heavy
  record_run
  [ "$DRY" = 1 ] || echo "$NOW" >"$STATE/last-warn"
  if [ "${FACTOR:-2}" -gt 2 ]; then LEVEL=3 summary "Mac about to stall"; else LEVEL=2 summary "Mac low on memory"; fi
}

# Warning zone: nothing to clean, but tell the user what is heavy while there is still room to act.
# Every DAEMON_CHECK_EVERY_MIN: the idle rules and limits for pantsd and DEV_DAEMONS, so daemons from parallel
# sessions don't pile up between hourly runs. Quiet: recorded only when it stopped something, and no notification.
daemon_run() {
  take_lock || return 0
  [ "$DRY" = 1 ] || echo "$NOW" >"$STATE/last-daemons"
  # Fresh activity and working folders: stale idle times or a missed Pants client would stop something in use.
  snapshot_procs 1
  sample_all
  FREE_BEFORE=$(mem_free_pct)
  tidy_pants "$PANTSD_IDLE_MIN" "$PANTSD_MAX"
  tidy_daemons 1
  [ ${#DONE[@]} -gt 0 ] || return 0
  record_run
  log "daemon check: stopped ${#DONE[@]}, free memory now $(mem_free_pct)%"
}
daemon_due() {
  [ "$DAEMON_CHECK_EVERY_MIN" -gt 0 ] &&
    [ $((NOW - $(epoch_of "$STATE/last-daemons" 0))) -ge $((DAEMON_CHECK_EVERY_MIN * 60 - 10)) ]
}

warning_run() {
  take_lock || return 0
  [ "$DRY" = 1 ] || echo "$NOW" >"$STATE/last-warn"
  FREE_BEFORE=$(mem_free_pct)
  [ -s "$TMP/procs" ] || snapshot_procs 0   # tick may have taken one this minute
  sample_all
  flag_heavy
  RECORD_SKIP=1 record_run
  LEVEL=1 WARN_ONLY_NEW=1 summary "Memory getting tight: swap $(( $(swap_used_mb) / 1024 )) GB"
  [ "${NEW_FLAGS:-0}" -gt 0 ] && record_run
  return 0
}

tick() {
  shift_for_sleep
  record_swap
  sample_focus
  if sample_due; then
    take_lock || return 0
    snapshot_procs 0
    sample_all
  fi
  if [ "$EMERGENCY_STOP_BUSY" = 1 ] && emergency && emergency_cooled; then
    TRIGGER=emergency; FACTOR=3 memory_run
  elif run_due; then
    mark_run_slot; TRIGGER=schedule; full_run
  elif memory_low && watch_cooled; then
    TRIGGER=low-memory; memory_run
  elif flag_zone && warn_due; then
    TRIGGER=warning; warning_run
  elif daemon_due; then
    TRIGGER=daemons; daemon_run
  fi
  digest_due && digest
  return 0
}

show_config() {
  printf '%-24s %s\n' "version" "$MAC_TIDY_VERSION"
  printf '%-24s %s\n' "this Mac" "$((RAM_MB / 1024)) GB RAM, $(sysctl -n hw.ncpu) CPUs (read from macOS; limits left unset scale with them)"
  local v
  for v in RUN_EVERY_MIN RUN_WINDOW RUN_DAYS WATCH_EVERY_MIN WATCH_FREE_PCT WATCH_SWAP_GB WATCH_SWAP_GROWTH_MB WATCH_COOLDOWN_MIN DIGEST_AT \
    STEP_PROCESSES STEP_CONTAINERS STEP_WORKTREES ACTIVE_WINDOW_MIN IDLE_CPU_PCT \
    BG_CLEAN_MIN_MB BG_IDLE_MIN BG_ORPHAN_ACTION DEV_DAEMONS APP_AUTO_QUIT APP_QUIT_IDLE_H APP_QUIT_MIN_MB APP_NEVER_QUIT \
    FLAG_APP_MB FLAG_PROC_MB FLAG_ACTIVE_FREE_PCT FLAG_SWAP_GB FLAG_REPEAT_H PROTECT_PROCESSES PANTSD_IDLE_MIN PANTSD_IDLE_MIN_WATCH DAEMON_CHECK_EVERY_MIN DAEMON_IDLE_MIN DAEMON_MAX DAEMON_CAP_MIN_IDLE GATE_MAX_JOBS EMERGENCY_STOP_BUSY PANTSD_MAX_EMERGENCY EMERGENCY_SWAP_GB EMERGENCY_COOLDOWN_MIN PANTSD_MAX PANTSD_MAX_WATCH PANTSD_CAP_MIN_IDLE PANTS_ORPHAN_MAX_H \
    CONTAINER_ACTION CONTAINER_IDLE_MIN CONTAINER_IDLE_CPU_PCT PROTECT_CONTAINERS PROTECT_RESTART_ALWAYS \
    TESTCONTAINER_EXITED_H TESTCONTAINER_RUNNING_H DOCKER_LOCK_GLOB RUNTIME_IDLE_FLAG_H \
    COLIMA_CPU COLIMA_MEMORY COLIMA_MAX_UPTIME_H COLIMA_MIN_AVAIL_PCT COLIMA_IGNORE_CONTAINERS \
    HISTORY_DAYS PR_GRACE_H REVIEW_WORKTREE_MAX_DAYS; do
    printf '%-24s %s\n' "$v" "${!v}"
  done
  [ -z "$WATCH_SWAP_GB" ] && printf '%-24s %s\n' "  (in use)" "$(awk -v m="$(watch_swap_mb)" 'BEGIN{printf "%.1f GB, 3/8 of RAM", m/1024}')"
  printf '%-24s %s\n' WORKTREE_ROOTS "${WORKTREE_ROOTS[*]+"${WORKTREE_ROOTS[*]}"}"
  echo; describe_schedule; echo
  echo "settings file: $CONF"
  echo "notifications: $(notify_status)"
}

case $MODE in
  tick) tick ;;
  run) full_run ;;
  dry-run) full_run ;;
  watch | guard)
    if [ "$FORCE" = 1 ] || { memory_low && watch_cooled; }; then TRIGGER=low-memory; [ "$FORCE" = 1 ] && TRIGGER=manual; memory_run; fi ;;
  stats)
    span=today json=""
    for a in "${ARGS[@]+"${ARGS[@]}"}"; do case $a in --json) json=--json ;; *) span=$a ;; esac; done
    [[ $span == today || $span =~ ^[1-9][0-9]*$ ]] || { echo "usage: mac-tidy.sh stats [today|N] [--json]" >&2; exit 1; }
    stats "$span" "$json" ;;
  log) show_log "${ARGS[0]:-10}" ;;
  report) report "${ARGS[0]:-}" ;;
  config) show_config ;;
  version | --version | -v) echo "mac-tidy $MAC_TIDY_VERSION" ;;
  close) close_cmd "${ARGS[@]+"${ARGS[@]}"}" ;;
  claude-open) claude_open "${ARGS[@]+"${ARGS[@]}"}" ;;
  test-notify) DRY=0; notify "mac-tidy test" "Notifications work. Click to open the report."; sleep 5; echo "notification: $(cat "$NOTIFY_DIR/status" 2>/dev/null || echo "no answer yet (allow mac-tidy in the prompt, then rerun)")" ;;
  *) sed -n '2,12p' "$0" | sed 's/^# \{0,1\}//'; [ "$MODE" = help ] || exit 1 ;;
esac
