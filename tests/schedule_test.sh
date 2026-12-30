#!/bin/bash
# Schedule rules: bash tests/schedule_test.sh
set -u
REPO=$(cd "$(dirname "$0")/.." && pwd)
export MAC_TIDY_STATE=$(mktemp -d) MAC_TIDY_LOGDIR=$(mktemp -d) MAC_TIDY_CONF=/dev/null
# shellcheck source=/dev/null
. "$REPO/lib/core.sh"; . "$REPO/lib/schedule.sh"
fail=0
at() { NOW=$(date -j -f '%F %H:%M' "$1" +%s); }
check() { # check <desc> <expected slot or "-"> 
  local got; got=$(run_slot); [ -n "$got" ] || got=-
  if [ "$got" = "$2" ]; then echo "ok   $1"; else echo "FAIL $1: got $got, want $2"; fail=1; fi
}
RUN_EVERY_MIN=60; RUN_WINDOW="12:00-18:00"; RUN_DAYS="Mon-Sun"
at "2026-12-30 11:59"; check "before the window" -
at "2026-12-30 12:00"; check "window start" 2026-12-30-0
at "2026-12-30 14:37"; check "mid window, after waking" 2026-12-30-2
at "2026-12-30 18:00"; check "window end is included" 2026-12-30-6
at "2026-12-30 18:01"; check "after the window" -
RUN_EVERY_MIN=30; at "2026-12-30 12:45"; check "every 30 min" 2026-12-30-1
RUN_EVERY_MIN=60; RUN_DAYS="Mon-Fri"
at "2027-01-02 13:00"; check "Saturday off on Mon-Fri" -
at "2027-01-04 13:00"; check "Monday on Mon-Fri" 2027-01-04-1
RUN_DAYS="Mon,Wed"; at "2026-12-30 13:00"; check "Wednesday in a list" 2026-12-30-1
RUN_DAYS="Sat-Mon"; at "2027-01-03 13:00"; check "Sunday in a wrapping range" 2027-01-03-1
RUN_DAYS="mon-fri"; at "2027-01-04 13:00"; check "lowercase day names" 2027-01-04-1
RUN_DAYS="Mon-Sun"; RUN_EVERY_MIN=45; at "2026-12-30 13:35"; check "cadence that doesn't divide the window" 2026-12-30-2
RUN_EVERY_MIN=60
RUN_DAYS="Mon-Sun"; RUN_WINDOW="22:00-02:00"
at "2026-12-30 23:30"; check "overnight window, before midnight" 2026-12-30-1
at "2026-12-31 01:10"; check "overnight window, after midnight counts from yesterday" 2026-12-30-3
at "2026-12-31 03:00"; check "overnight window, after it ends" -
RUN_WINDOW=""; at "2026-12-30 03:10"; check "no window: all day" 2026-12-30-3
# run_due only once per slot
RUN_WINDOW="12:00-18:00"; at "2026-12-30 13:00"
run_due && echo "ok   due in a new slot" || { echo "FAIL due in a new slot"; fail=1; }
mark_run_slot; at "2026-12-30 13:40"
run_due && { echo "FAIL ran twice in one slot"; fail=1; } || echo "ok   not due again in the same slot"
exit $fail
