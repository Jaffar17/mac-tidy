# shellcheck shell=bash
# When things are due. launchd wakes mac-tidy every minute; nothing here needs a reinstall to change.

hm_min() { local h=${1%%:*} m=${1##*:}; echo $((10#$h * 60 + 10#$m)); }
now_min() { echo $((10#$(date -r "$NOW" +%H) * 60 + 10#$(date -r "$NOW" +%M))); }

day_in() { # day_in <1-7> <spec like Mon-Fri or Mon,Wed,Sat or daily>
  local d=$1 spec part a b
  spec=$(tr '[:upper:]' '[:lower:]' <<<"${2:-daily}" | tr -d ' ' | sed 's/mon/1/g;s/tue/2/g;s/wed/3/g;s/thu/4/g;s/fri/5/g;s/sat/6/g;s/sun/7/g')
  [ "$spec" = daily ] || [ -z "$spec" ] && return 0
  local IFS=,
  for part in $spec; do
    case $part in
      *-*) a=${part%-*}; b=${part#*-}
        if [ "$a" -le "$b" ]; then [ "$d" -ge "$a" ] && [ "$d" -le "$b" ] && return 0
        else { [ "$d" -ge "$a" ] || [ "$d" -le "$b" ]; } && return 0; fi ;;
      *) [ "$d" = "$part" ] && return 0 ;;
    esac
  done
  return 1
}

# The current run slot ("<date>-<n>"), or nothing outside the window or on an off day.
# Slots are counted from the window's start, so runs land on the same minutes every day.
run_slot() {
  local m start=0 end=1439 since day=$NOW
  m=$(now_min)
  if [ -n "$RUN_WINDOW" ]; then start=$(hm_min "${RUN_WINDOW%-*}"); end=$(hm_min "${RUN_WINDOW#*-}"); fi
  if [ "$start" -le "$end" ]; then
    { [ "$m" -ge "$start" ] && [ "$m" -le "$end" ]; } || return 0
    since=$((m - start))
  elif [ "$m" -ge "$start" ]; then since=$((m - start))
  elif [ "$m" -le "$end" ]; then since=$((m + 1440 - start)); day=$((NOW - 86400)) # window began yesterday
  else return 0; fi
  day_in "$(date -r "$day" +%u)" "$RUN_DAYS" || return 0
  echo "$(date -r "$day" +%F)-$((since / RUN_EVERY_MIN))"
}
run_due() { local s; s=$(run_slot); [ -n "$s" ] && [ "$s" != "$(cat "$STATE/last-slot" 2>/dev/null)" ]; }
mark_run_slot() { run_slot >"$STATE/last-slot"; }

sample_due() { [ $((NOW - $(epoch_of "$STATE/last-sample" 0))) -ge $((WATCH_EVERY_MIN * 60 - 10)) ]; }
memory_low() {
  local p; p=$(mem_pressure)
  # Free % counts under memory pressure, which macOS judges for this Mac; a small Mac at rest sits near any
  # fixed level. Half of it, or it with swap past the line, counts whatever the pressure reads.
  local f; f=$(mem_free_pct); case $p in '' | *[!0-9]*) p=1 ;; esac
  { [ "$p" -ge 2 ] && [ "$f" -le "$WATCH_FREE_PCT" ]; } || [ "$p" -ge 4 ] || [ "$f" -le $((WATCH_FREE_PCT / 2)) ] ||
    { [ "$f" -le "$WATCH_FREE_PCT" ] && [ "$(swap_used_mb)" -ge "$(watch_swap_mb)" ]; } ||
    { [ "$p" -ge 2 ] && [ "$(swap_used_mb)" -ge "$(watch_swap_mb)" ] && [ "$(swap_growth_mb)" -ge "$WATCH_SWAP_GROWTH_MB" ]; }
}
# Warning zone: flag heavy things (in use too) and tell the user, before cleanup can no longer help.
flag_zone() {
  local p; p=$(mem_pressure)
  local g; g=$(swap_growth_mb); case $p in '' | *[!0-9]*) p=1 ;; esac
  # A high swap level counts only while it is still rising under pressure; macOS gives swap back slowly.
  local f; f=$(mem_free_pct)
  { [ "$p" -ge 2 ] && [ "$f" -le "$FLAG_ACTIVE_FREE_PCT" ]; } || [ "$p" -ge 4 ] || [ "$f" -le $((WATCH_FREE_PCT / 2)) ] ||
    { [ "$p" -ge 2 ] && [ "$g" -gt 0 ] && [ "$(swap_used_mb)" -ge "$(flag_swap_mb)" ]; } ||
    { [ "$p" -ge 2 ] && [ "$g" -ge "$WATCH_SWAP_GROWTH_MB" ]; }
}
warn_due() { [ $((NOW - $(epoch_of "$STATE/last-warn" 0))) -ge $((WATCH_EVERY_MIN * 60 - 10)) ]; }
# Swap is recorded every tick (one sysctl), so a fast climb is seen within a minute, not at the next sample.
record_swap() {
  { awk -v cut=$((NOW - WATCH_EVERY_MIN * 60 - 30)) '$1 >= cut' "$STATE/swap.hist" 2>/dev/null; echo "$NOW $(swap_used_mb)"; } >"$STATE/swap.hist.new"
  mv "$STATE/swap.hist.new" "$STATE/swap.hist"
}
# Growth over the last WATCH_EVERY_MIN minutes: newest minus lowest.
swap_growth_mb() { awk 'NR==1 || $2<lo {lo=$2} {last=$2} END{print (NR ? last-lo : 0)}' "$STATE/swap.hist" 2>/dev/null || echo 0; }
# About to stall: critical pressure, or under pressure with swap past three quarters of RAM and climbing fast. 30 Dec and 31 Dec froze at 14-16 GB.
emergency() {
  local p; p=$(mem_pressure)
  [ "$p" -ge 4 ] || { [ "$p" -ge 2 ] && [ "$(swap_used_mb)" -ge "$(emergency_swap_mb)" ] && [ "$(swap_growth_mb)" -ge "$WATCH_SWAP_GROWTH_MB" ]; }
}
emergency_cooled() { [ $((NOW - $(epoch_of "$STATE/last-watch" 0))) -ge $((EMERGENCY_COOLDOWN_MIN * 60)) ]; }
watch_cooled() { [ $((NOW - $(epoch_of "$STATE/last-watch" 0))) -ge $((WATCH_COOLDOWN_MIN * 60)) ]; }
digest_due() {
  [ -n "$DIGEST_AT" ] || return 1
  [ "$(now_min)" -ge "$(hm_min "$DIGEST_AT")" ] || return 1
  [ "$(cat "$STATE/last-digest" 2>/dev/null)" != "$(date -r "$NOW" +%F)" ]
}
describe_schedule() {
  printf 'full run every %s min, %s, %s; memory checked every %s min, low-memory run under memory pressure at <= %s%% free, or swap over %s GB and growing' \
    "$RUN_EVERY_MIN" "${RUN_WINDOW:-all day}" "$RUN_DAYS" "$WATCH_EVERY_MIN" "$WATCH_FREE_PCT" "$(awk -v m="$(watch_swap_mb)" 'BEGIN{printf "%g", int(m/1024*10)/10}')"
}
