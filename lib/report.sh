# shellcheck shell=bash
# What happened: one JSON record per run in runs.jsonl, and the views built from it.

FREE_BEFORE=0

prune_runs() { # drop records older than HISTORY_DAYS, and lines cut short by a crash; checks the ends, so it costs nothing most runs
  local first; first=$(head -1 "$RUNS" 2>/dev/null | jq -r '.epoch // empty' 2>/dev/null)
  { [ -n "$first" ] && [ "$first" -lt $((NOW - HISTORY_DAYS * 86400)) ]; } ||
    { [ -s "$RUNS" ] && { [ -z "$first" ] || ! tail -1 "$RUNS" | jq -e . >/dev/null 2>&1; }; } || return 0
  jq -cR --argjson s $((NOW - HISTORY_DAYS * 86400)) 'fromjson? | select(.epoch >= $s)' "$RUNS" >"$RUNS.new" 2>/dev/null && mv "$RUNS.new" "$RUNS"
}
record_run() {
  local free_after freed
  prune_runs
  free_after=$(mem_free_pct)
  printf '%s\n' "${DONE[@]+"${DONE[@]}"}" | sed '/^$/d' >"$TMP/done"
  printf '%s\n' "${KEPT[@]+"${KEPT[@]}"}" | sed '/^$/d' >"$TMP/kept"
  printf '%s\n' "${FLAGS[@]+"${FLAGS[@]}"}" | sed '/^$/d' >"$TMP/flags"
  freed=$(awk -F'\t' '{s+=$3} END{print s+0}' "$TMP/done")
  FREED_MB=$freed
  [ "$DRY" = 1 ] || [ "${RECORD_SKIP:-0}" = 1 ] && return 0
  jq -nc --arg ts "$(date -r "$NOW" +%FT%T%z)" --argjson epoch "$NOW" --arg trigger "$TRIGGER" \
    --argjson fb "${FREE_BEFORE:-0}" --argjson fa "$free_after" --argjson freed "$freed" \
    --rawfile d "$TMP/done" --rawfile k "$TMP/kept" --rawfile f "$TMP/flags" '
    def lines: split("\n") | map(select(length > 0));
    {ts: $ts, epoch: $epoch, trigger: $trigger, free_before: $fb, free_after: $fa, freed_mb: $freed,
     done: ($d | lines | map(split("\t") | {cat: .[0], what: .[1], mb: ((.[2] // "0") | tonumber? // 0)})),
     kept: ($k | lines),
     flagged: ($f | lines | map(split("\t") | {name: .[0], mb: ((.[1] // "0") | tonumber? // 0), state: .[2], hint: (.[3] // ""), cmd: (.[4] // "")}))}' >>"$RUNS"
}

summary() { # prints the run and sends at most one notification
  local title=$1 d k f n new="" name mbs state last count=0
  while IFS=$'\t' read -r _ d _; do echo "  done:    $d"; done <"$TMP/done"
  while IFS= read -r k; do echo "  kept:    $k"; done <"$TMP/kept"
  while IFS=$'\t' read -r name mbs state _; do echo "  flagged: $name ${mbs} MB ($state)"; done <"$TMP/flags"
  n=$(wc -l <"$TMP/done" | tr -d ' ')
  log "$title: $n actions, ~${FREED_MB} MB freed, $(wc -l <"$TMP/flags" | tr -d ' ') flagged. Free memory now $(mem_free_pct)%."
  [ "$DRY" = 1 ] && return 0
  # A flag notifies again after FLAG_REPEAT_H, when things escalate (warning -> low memory), or when it grew by
  # a quarter and at least FLAG_PROC_MB (1 GB on 16 GB). flag-notified.tsv: name, time, level, MB.
  local level=${LEVEL:-1} top
  touch "$STATE/flag-notified.tsv"
  while IFS=$'\t' read -r name mbs state _; do
    if awk -F'\t' -v n="$name" -v now="$NOW" -v rep=$((FLAG_REPEAT_H * 3600)) -v lv="$level" -v mb="$mbs" -v step="$FLAG_PROC_MB" '
        $1==n {f=1; quiet = (now-$2 < rep) && (lv <= $3) && !(mb >= $4*1.25 && mb-$4 >= step)}
        END {exit (f && quiet) ? 1 : 0}' "$STATE/flag-notified.tsv"; then
      count=$((count + 1)); new+="${new:+, }$name"
      { awk -F'\t' -v n="$name" '$1!=n' "$STATE/flag-notified.tsv"; printf '%s\t%s\t%s\t%s\n' "$name" "$NOW" "$level" "$mbs"; } >"$STATE/flag-notified.tsv.new"
      mv "$STATE/flag-notified.tsv.new" "$STATE/flag-notified.tsv"
    fi
  done <"$TMP/flags"
  NEW_FLAGS=$count
  # The three heaviest, so the message always points at what matters most, not just what is new.
  top=$(sort -t$'\t' -k2,2nr "$TMP/flags" | head -3 | awk -F'\t' '{printf "%s%s %s (%s)", (NR>1?", ":""), $1, ($2>=1024 ? sprintf("%.1f GB", $2/1024) : $2" MB"), $3}')
  if [ "${WARN_ONLY_NEW:-0}" = 1 ]; then [ "$count" -gt 0 ] && notify "$title" "Heaviest: $top"; return 0; fi
  if [ -n "${PANTS_RERUN:-}" ]; then notify "$title: stopped Pants checks" "Rerun them in: $PANTS_RERUN. Freed ~${FREED_MB} MB."
  elif [ "$n" -gt 0 ] && [ -n "$top" ]; then notify "$title: freed ~${FREED_MB} MB" "Still heavy: $top"
  elif [ "$n" -gt 0 ]; then notify "$title" "Freed ~${FREED_MB} MB ($n actions). Free memory now $(mem_free_pct)%."
  elif [ "$level" -ge 2 ] && [ -n "$top" ] && { [ "$count" -gt 0 ] ||
      [ $((NOW - $(epoch_of "$STATE/last-alarm" 0))) -ge $((WATCH_COOLDOWN_MIN * 60)) ]; }; then
    [ "$DRY" = 1 ] || echo "$NOW" >"$STATE/last-alarm"; notify "$title: nothing it can free" "Heaviest: $top"
  elif [ "$count" -gt 0 ]; then notify "$title: needs you" "Heaviest: $top"; fi
  return 0
}

since_epoch() { # today | <days>
  case ${1:-today} in
    today) date -j -f '%F %T' "$(date -r "$NOW" +%F) 00:00:00" +%s ;;
    *) echo $((NOW - ${1} * 86400)) ;;
  esac
}

stats() {
  local span=${1:-today} since json
  since=$(since_epoch "$span")
  json=$( [ -f "$RUNS" ] && jq -s --argjson s "$since" '[.[] | select(.epoch >= $s)]' "$RUNS" || echo '[]')
  [ "${2:-}" = --json ] && { echo "$json"; return; }
  echo "mac-tidy, $([ "$span" = today ] && echo today || echo "last $span days")"
  jq -r '
    def full: (map(select(.trigger != "daemons" and .trigger != "pants")) | last) // last;
    def gb: if . >= 1024 then "\(. / 1024 * 10 | floor / 10) GB" else "\(.) MB" end;
    def cnt(c): [.[].done[] | select(.cat == c)] | length;
    def sum(c): [.[].done[] | select(.cat == c) | .mb] | add // 0;
    if length == 0 then "  no runs yet" else
    "  runs               \(length) (\([.[] | select(.trigger=="schedule")] | length) scheduled, \([.[] | select(.trigger=="low-memory" or .trigger=="emergency")] | length) low memory, \([.[] | select(.trigger=="warning")] | length) warnings, \([.[] | select(.trigger=="daemons")] | length) daemon checks, \([.[] | select(.trigger=="manual")] | length) manual)",
    "  memory freed       \([.[].freed_mb] | add | gb)",
    "  processes stopped  \(cnt("pantsd") + cnt("process")) (\(sum("pantsd") + sum("process") | gb))",
    "  apps quit          \(cnt("app")) (\(sum("app") | gb))",
    "  containers stopped \(cnt("container")) (\(sum("container") | gb)); \([.[].done[] | select(.cat=="testcontainers") | .what | capture("remove (?<n>[0-9]+)").n | tonumber] | add // 0) stale testcontainers removed",
    "  Colima restarts    \([.[].done[] | select(.cat=="colima" and (.what | startswith("stop")))] | length)",
    "  worktrees removed  \(cnt("worktree")) (\(cnt("branch")) merged branches deleted)",
    "  last run           \(last | .ts[0:16] | sub("T"; " ")) \(last.trigger), freed \(last.freed_mb | gb)",
    (if (full.flagged | length) > 0 then "\nneeds you (from the last run)", (full.flagged[] | "  \(.name)  \(.mb | gb)  \(.state)\n      \(.hint)") else empty end),
    (if ([full.flagged[] | select((.cmd // "") != "")] | length) > 0 then
      "\nrecommended to close (mac-tidy.sh close picks them up fresh, runs the ones you choose, or hands them to Claude)",
      ([full.flagged[] | select((.cmd // "") != "")] | to_entries[] | "  \(.key + 1). \(.value.name)  \(.value.mb | gb)  (\(.value.state))\n       \(.value.cmd)")
     else empty end),
    (if ([full.kept[] | select(test("Colima"))] | length) > 0 then "\nColima: " + ([full.kept[] | select(test("Colima"))][0]) else empty end)
    end' <<<"$json"
  echo
  echo "now"
  echo "  free memory        $(mem_free_pct)%, pressure $(mem_pressure), swap $(sysctl -n vm.swapusage | awk '{print $6}') used"
  snapshot_procs 0
  echo "  biggest apps       $(awk -F'\t' -v me="$ME" '$7==me {s[$10]+=$4} END{for (g in s) printf "%d\t%s\n", s[g]/1024, g}' "$TMP/procs" | sort -rn | head -5 | awk -F'\t' '{printf "%s%s %s", (NR>1?", ":""), $2, ($1>=1024 ? sprintf("%.1f GB", $1/1024) : $1" MB")}')"
  discover_runtimes 2>/dev/null | while IFS=$'\t' read -r name SOCK; do
    echo "  $name: $(dk ps -q 2>/dev/null | wc -l | tr -d ' ') containers running"
  done
  echo "  schedule           $(describe_schedule)"
  launchctl print "gui/$(id -u)/local.mac-tidy" >/dev/null 2>&1 && echo "  agent              loaded" || echo "  agent              NOT loaded (run ./install.sh)"
}

show_log() {
  if [ "${1:-}" = -f ]; then tail -f "$LOG"; return; fi
  [ -f "$RUNS" ] || { echo "no runs yet"; return; }
  tail -n "${1:-10}" "$RUNS" | jq -r '
    "\(.ts[0:16] | sub("T"; " "))  \(.trigger)  freed \(.freed_mb) MB  free \(.free_before)% -> \(.free_after)%",
    (.done[] | "    done     \(.what)"), (.flagged[] | "    flagged  \(.name) \(.mb) MB (\(.state)): \(.hint)"), (.kept[] | "    kept     \(.)"), ""'
}

digest() {
  local since msg
  since=$(since_epoch today)
  msg=$(jq -s -r --argjson s "$since" 'def full: (map(select(.trigger != "daemons" and .trigger != "pants")) | last) // last;
    [.[] | select(.epoch >= $s)] |
    if ([.[].done[]] | length) == 0 and ((full.flagged // []) | length) == 0 then empty else
    "\([.[].freed_mb] | add // 0) MB freed in \(length) runs · \([.[].done[] | select(.cat=="pantsd" or .cat=="process")] | length) processes, \([.[].done[] | select(.cat=="app")] | length) apps, \([.[].done[] | select(.cat=="container")] | length) containers stopped · \([.[].done[] | select(.cat=="worktree")] | length) worktrees removed" +
    (if length > 0 and (full.flagged | length) > 0 then " · \(full.flagged | length) need you" else "" end) end' "$RUNS" 2>/dev/null)
  [ -n "$msg" ] && notify "mac-tidy today" "$msg"
  date -r "$NOW" +%F >"$STATE/last-digest"
}

# A secret only the report knows, so another web page can't open Claude sessions through mac-tidy:// links.
report_token() {
  [ -s "$STATE/report-token" ] || { od -An -N12 -tx1 /dev/urandom | tr -d ' \n' >"$STATE/report-token"; chmod 600 "$STATE/report-token"; }
  cat "$STATE/report-token"
}
report() { # writes an HTML dashboard of the last 30 days and opens it
  local out="$LOGDIR/report.html" data
  data="$TMP/report-data.json"
  { [ -f "$RUNS" ] && jq -s --argjson s $((NOW - 30 * 86400)) '[.[] | select(.epoch >= $s)]' "$RUNS" || echo '[]'; } |
    sed 's#<#\\u003c#g' >"$data"
  awk -v f="$data" -v t="$(report_token)" '/__DATA__/ {while ((getline l < f) > 0) print l; next} {gsub(/__TOKEN__/, t); print}' "$REPO/report/template.html" >"$out"
  echo "$out"
  [ "${1:-}" = --no-open ] || open "$out"
}

# ---------- close: recommendations you act on ----------
# Each heavy or idle item mac-tidy would leave to you, with the command that closes it. Collected fresh (a dry
# run of the process and container steps), numbered, and kept for 10 minutes so the numbers stay put.
collect_recommendations() {
  local real_state=$STATE
  DRY=1; cp -R "$STATE" "$TMP/state" 2>/dev/null; rm -rf "$TMP/state/run.lock"; STATE=$TMP/state
  FLAGS=(); snapshot_procs 0; sample_all
  [ "$STEP_PROCESSES" = 1 ] && { tidy_background 1; tidy_apps 1; } >/dev/null 2>&1
  [ "$STEP_CONTAINERS" = 1 ] && tidy_containers 1 >/dev/null 2>&1
  FLAG_ALL=1 flag_heavy
  STATE=$real_state
  printf '%s\n' "${FLAGS[@]+"${FLAGS[@]}"}" | awk -F'\t' '$5!="" && !seen[$1]++' | sort -t$'\t' -k2,2nr >"$STATE/recommendations.tsv"
  printf '%s\n' "${FLAGS[@]+"${FLAGS[@]}"}" | awk -F'\t' 'NF && $5=="" && !seen[$1]++' | sort -t$'\t' -k2,2nr >"$STATE/recommendations-manual.tsv"
}

print_recommendations() {
  awk -F'\t' '{printf "%2d. %s  %s  (%s)\n    %s\n    $ %s\n", NR, $1, ($2>=1024 ? sprintf("%.1f GB", $2/1024) : $2" MB"), $3, $4, $5}' "$STATE/recommendations.tsv"
}
claude_prompt() { # claude_prompt [with-commands.tsv] [without.tsv]
  local f=${1:-$STATE/recommendations.tsv} m=${2:-$STATE/recommendations-manual.tsv}
  if [ -s "$f" ]; then
    echo "mac-tidy found these using memory on my Mac, each with the command that closes it:"
    awk -F'\t' '{printf "%d. %s, %s (%s): %s\n   command: %s\n", NR, $1, ($2>=1024 ? sprintf("%.1f GB", $2/1024) : $2" MB"), $3, $4, $5}' "$f"
  fi
  [ -s "$m" ] && { echo "Using memory, with no safe command to close it:"; awk -F'\t' '{printf "- %s, %s (%s): %s\n", $1, ($2>=1024 ? sprintf("%.1f GB", $2/1024) : $2" MB"), $3, $4}' "$m"; }
  echo
  echo "Free memory by closing the ones that are safe to close. Before each, check it is not doing work I need right now (a running build or test, unsaved work, a session I'm using); ask me about anything you're unsure of, and about any app I'm using. Then run the commands, and tell me what you closed and how much memory it freed."
}
close_cmd() { # close | close <n>... | close all | close --claude | close --copy   (add --yes to skip the question)
  local yes=0 a picks=() mode=list n line
  for a in "$@"; do case $a in --yes | -y) yes=1 ;; --claude) mode=claude ;; --copy) mode=copy ;; all) mode=run; picks=(all) ;; [0-9]*) mode=run; picks+=("$a") ;; esac; done
  local f=$STATE/recommendations.tsv
  if [ "$mode" = run ]; then
    [ -s "$f" ] && [ $((NOW - $(stat -f %m "$f"))) -lt 600 ] || { echo "List them first: mac-tidy.sh close (the list is kept for 10 minutes)"; return 1; }
  else
    echo "Looking at what is using memory..." >&2; collect_recommendations
  fi
  [ -s "$f" ] || [ -s "$STATE/recommendations-manual.tsv" ] || { echo "Nothing to close: nothing idle or heavy right now."; return 0; }
  case $mode in
    list)
      echo "Recommended to close:"; echo; print_recommendations; echo
      if [ -s "$STATE/recommendations-manual.tsv" ]; then
        echo "Also heavy, to close yourself (no safe command):"
        awk -F'\t' '{printf "  - %s  %s  (%s): %s\n", $1, ($2>=1024 ? sprintf("%.1f GB", $2/1024) : $2" MB"), $3, $4}' "$STATE/recommendations-manual.tsv"; echo
      fi
      echo "Run some:    mac-tidy.sh close 1 3     (or: close all)"
      echo "Ask Claude:  mac-tidy.sh close --claude   (opens a Claude Code session that checks each one and closes what is safe)"
      echo "Copy:        mac-tidy.sh close --copy     (puts the list and commands on the clipboard, ready to paste into any Claude session)" ;;
    copy) claude_prompt | pbcopy; echo "Copied $(wc -l <"$f" | tr -d ' ') recommendations; paste them into a Claude session." ;;
    claude)
      if command -v claude >/dev/null; then cd "$CLAUDE_CWD" 2>/dev/null; exec claude "$(claude_prompt)"; fi
      claude_prompt | pbcopy; echo "Claude Code isn't on PATH; the recommendations are on the clipboard to paste into a session." ;;
    run)
      # "all" leaves out what you are using; pick those by number if you mean it.
      [ "${picks[0]}" = all ] && picks=($(awk -F'\t' '$3 !~ /^in use/ {print NR}' "$f"))
      [ ${#picks[@]} -gt 0 ] || { echo "Everything listed is in use; pick by number to close one."; return 0; }
      for n in "${picks[@]}"; do
        line=$(sed -n "${n}p" "$f"); [ -n "$line" ] || { echo "no item $n"; continue; }
        echo "$n. $(cut -f1 <<<"$line"):  $(cut -f5 <<<"$line")"
      done
      if [ "$yes" = 0 ]; then
        [ -t 0 ] || { echo "Add --yes to run these without a terminal."; return 1; }
        read -r -p "Run these? [y/N] " a; [[ $a == [yY]* ]] || { echo "Nothing run."; return 0; }
      fi
      for n in "${picks[@]}"; do
        line=$(sed -n "${n}p" "$f"); [ -n "$line" ] || continue
        TRIGGER=manual log "close: $(cut -f1 <<<"$line"): $(cut -f5 <<<"$line")"
        bash -c "$(cut -f5 <<<"$line")" && echo "closed $(cut -f1 <<<"$line")" || echo "could not close $(cut -f1 <<<"$line")"
      done
      rm -f "$f" ;;
  esac
}

# ---------- Close with Claude (the report's buttons) ----------
# claude-open <item|all> [run time]: a Claude session in a new terminal tab, on one recommendation of that run
# (the latest when not given) or all of them.
claude_open() { # claude_open <item|all> <run time> <token>: always needs the report's token (CLAUDE_OPEN_LOCAL=1 for tests)
  local item=${1:-all} run=${2:-} token=${3:-} d=$STATE/claude-open key last p
  mkdir -p "$d"
  if [ "${CLAUDE_OPEN_LOCAL:-0}" != 1 ] && [ "$token" != "$(report_token)" ]; then log "ignored a mac-tidy:// link without the report's token"; return 1; fi
  # macOS can deliver one click twice: open one session per click, and at most 3 a minute whatever the links say.
  key="$item|$run"; last=$(cat "$d/last" 2>/dev/null)
  local lt=${last%%|*}; case $lt in '' | *[!0-9]*) lt=0 ;; esac
  [ "${last#*|}" = "$key" ] && [ $((NOW - lt)) -lt 60 ] && return 0
  [ "$(awk -v n="$NOW" '$1 > n - 60' "$d/opened" 2>/dev/null | wc -l)" -ge 3 ] && { log "Close with Claude: more than 3 sessions in a minute, ignored"; return 1; }
  echo "$NOW|$key" >"$d/last"
  { awk -v n="$NOW" '$1 > n - 60' "$d/opened" 2>/dev/null; echo "$NOW"; } >"$d/opened.new" && mv "$d/opened.new" "$d/opened"
  find "$d" -name 'prompt-*.txt' -mtime +1 -delete 2>/dev/null
  p=$d/prompt-$NOW-$$.txt
  jq -r --arg ts "$run" --arg it "$item" -s '
    (if $ts == "" then (map(select(.trigger != "daemons" and .trigger != "pants")) | last) else (map(select(.ts == $ts)) | last) end) // empty | .flagged | to_entries[]
    | select($it == "all" or (.key | tostring) == $it) | .value | [.name, (.mb | tostring), .state, .hint, (.cmd // "")] | @tsv' "$RUNS" >"$d/items.tsv"
  [ -s "$d/items.tsv" ] || { notify "mac-tidy" "That recommendation is no longer in the records; run mac-tidy.sh close for a fresh list."; return 1; }
  awk -F'\t' '$5!=""' "$d/items.tsv" >"$d/with.tsv"; awk -F'\t' '$5==""' "$d/items.tsv" >"$d/without.tsv"
  {
    claude_prompt "$d/with.tsv" "$d/without.tsv"
    echo
    echo "This list is from mac-tidy's run at ${run:-its latest run}; check that each thing is still running before you act."
    echo "The sizes are real memory footprint, including memory macOS has compressed or swapped out; ps RSS and Activity Monitor's Real Memory show less for the same process, so don't judge a process small by them."
    echo "PIDs in kill commands are from that run and may have been reused since: before killing one, check with ps -o pid,lstart,command that it is still the program named in its item."
  } >"$p"
  open_claude "$p"
}
open_claude() { # open_claude <prompt file>: a new terminal tab running claude with that prompt
  local f=$1 term=$CLAUDE_TERMINAL cwd=$CLAUDE_CWD launch
  command -v claude >/dev/null || { pbcopy <"$f"; notify "mac-tidy" "Claude Code isn't on PATH; the prompt is on the clipboard."; return 1; }
  if [ "$term" = auto ]; then
    if command -v hc >/dev/null && [ -d /Applications/Herdr.app ]; then term=herdr
    elif [ -d /Applications/iTerm.app ]; then term=iterm; else term=terminal; fi
  fi
  launch="cd $(printf %q "$cwd") && exec claude \"\$(cat $(printf %q "$f"))\""
  case $term in
    none) pbcopy <"$f"; notify "mac-tidy" "The prompt for Claude is on the clipboard."; return 0 ;;
    herdr)
      # The herdr.space label puts it in a tab of the space you are in.
      local sp addr tab
      sp=$(herdr-app ls 2>/dev/null | jq -r '[.spaces[] | select(.active == true)][0].id // empty')
      addr=$(hc run --bg --json --no-parent --outlive-parent --name "mac-tidy-$(date +%H%M%S)" ${sp:+--label herdr.space="$sp"} \
        --cwd "$cwd" "$(command -v claude)" "$(cat "$f")" 2>/dev/null | jq -r '.address // empty')
      if [ -n "$addr" ]; then
        local i; for i in 1 2 3 4 5 6 7 8 9 10; do   # the tab appears a moment after the terminal
          tab=$(herdr-app ls 2>/dev/null | jq -r --arg t "$addr" '.spaces[].tabs[] | select(any(.terminals[]; .terminal == $t)) | .id' | head -1)
          [ -n "$tab" ] && { herdr-app do tab.rename --id "$tab" --name "mac-tidy: close" >/dev/null 2>&1; break; }
          sleep 0.5
        done
        open -a Herdr 2>/dev/null; return 0
      fi
      term=terminal ;;
  esac
  case $term in
    iterm) osascript -e 'on run argv' -e 'tell application "iTerm" to create window with default profile command ("/bin/zsh -lc " & quoted form of (item 1 of argv))' -e 'end run' "$launch" >/dev/null ;;
    *) osascript -e 'on run argv' -e 'tell application "Terminal" to activate' -e 'tell application "Terminal" to do script (item 1 of argv)' -e 'end run' "$launch" >/dev/null ;;
  esac
}
