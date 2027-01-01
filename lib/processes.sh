# shellcheck shell=bash
# Processes and apps. Stops only what restarts on its own or is plainly abandoned, quits apps you haven't
# used for hours, and flags the rest. Anything you are using is never stopped.

ME=$(id -u)

# ---------- Pants ----------
# awk test for a Pants client process (not pantsd): judged by the program, never by its arguments.
PANTS_CLIENT='$6 !~ /^pantsd/ && ($6 ~ /^[^ ]*\/(native_client|pants|scie-pants)( |$)/ || $6 ~ /^[^ ]*\/python[0-9.]*( -[^ ]+)* ([^ ]*\/bin\/pants|[^ ]*pants\.pex|-m pants)( |$)/)'

# Fresh check just before a kill: the snapshot can be a minute old by then.
pantsd_busy_now() { # pantsd_busy_now <pid> <buildroot>
  pgrep -P "$1" >/dev/null 2>&1 && return 0
  [[ $(grep -E 'handling request|request completed' "$2/.pants.d/workdir/pants.log" 2>/dev/null | tail -1) == *"handling request"* ]]
}
tidy_pants() { # tidy_pants <idle minutes> <most pantsd to keep> [most to keep even if busy]
  local idle_min=$1 max=$2 hard=${3:-} pid et rss cmd root age line last ago busy nbusy=0 nlive extra
  : >"$TMP/pantsd-idle"; : >"$TMP/pantsd-busy"; : >"$TMP/pantsd-stopped"
  awk -F'\t' '$6 ~ /^pantsd \[/ {print $1"|"$3"|"$4"|"$6}' "$TMP/procs" >"$TMP/pantsd"
  while IFS='|' read -r pid et rss cmd; do
    root=${cmd#pantsd [}; root=${root%]*}; root=${root%"${root##*[![:space:]]}"}
    age=$(etime_s "$et")
    # Gone only when its parent folder can be read and it is missing there, never a folder macOS keeps from us.
    if [ ! -e "$root" ] && [ -r "$(dirname "$root")" ] && [ -x "$(dirname "$root")" ] && ! pgrep -qP "$pid"; then
      act pantsd "$(mb "$rss")" "stop pantsd $pid (worktree gone: $(basename "$root"), $(mb "$rss") MB)" kill_gently "$pid" "pantsd ["
      continue
    fi
    [ -d "$root" ] || { keep "pantsd $(basename "$root"): its folder is missing or unreadable, and it may be busy; left alone"; continue; }
    # Busy: a child process (tests, tools), a Pants client in this buildroot, or a request still open in the log.
    busy=$(awk -F'\t' -v r="$root" -v me="$pid" "\$2==me || (\$1!=me && ($PANTS_CLIENT) && (\$5==r || index(\$5, r\"/\")==1))" "$TMP/procs" | head -1)
    if [ -n "$busy" ]; then
      keep "pantsd $(basename "$root"): a Pants run is in progress"; nbusy=$((nbusy + 1))
      printf '%s|%s|%s|%s\n' "$age" "$pid" "$rss" "$root" >>"$TMP/pantsd-busy"; continue
    fi
    line=$(grep -E 'handling request|request completed' "$root/.pants.d/workdir/pants.log" 2>/dev/null | tail -1)
    last=$(cut -c1-8 <<<"$line")
    if [ -n "$last" ]; then
      ago=$((NOW - $(date -j -f '%H:%M:%S' "$last" +%s 2>/dev/null || echo "$NOW")))
      [ "$ago" -lt 0 ] && ago=$((ago + 86400))
      [ "$ago" -gt "$age" ] && ago=$age
      if [[ $line == *"handling request"* ]] && [ "$ago" -lt 21600 ]; then
        keep "pantsd $(basename "$root"): request open for $((ago / 60)) min"; nbusy=$((nbusy + 1))
        printf '%s|%s|%s|%s\n' "$age" "$pid" "$rss" "$root" >>"$TMP/pantsd-busy"; continue
      fi
    else
      ago=$age
    fi
    if [ "$ago" -ge $((idle_min * 60)) ]; then
      act pantsd "$(mb "$rss")" "stop pantsd $pid ($(basename "$root"), idle $((ago / 60)) min, $(mb "$rss") MB)" kill_gently "$pid" "pantsd"
    else
      printf '%s|%s|%s|%s\n' "$ago" "$pid" "$rss" "$root" >>"$TMP/pantsd-idle"
    fi
  done <"$TMP/pantsd"

  # Too many daemons at once (one per worktree in use) is what fills memory: keep only the most recently used.
  nlive=$((nbusy + $(wc -l <"$TMP/pantsd-idle")))
  extra=$((nlive - max))
  if [ "$extra" -gt 0 ]; then
    awk -F'|' -v floor=$((PANTSD_CAP_MIN_IDLE * 60)) '$1 >= floor' "$TMP/pantsd-idle" | sort -t'|' -k1,1nr | head -n "$extra" >"$TMP/pantsd-cap"
    while IFS='|' read -r ago pid rss root; do
      if pantsd_busy_now "$pid" "$root"; then keep "pantsd $(basename "$root"): became busy"; continue; fi
      act pantsd "$(mb "$rss")" "stop pantsd $pid ($(basename "$root"), idle $((ago / 60)) min; $nlive running, limit $max, $(mb "$rss") MB)" kill_gently "$pid" "pantsd [$root" &&
        echo "$pid" >>"$TMP/pantsd-stopped"
    done <"$TMP/pantsd-cap"
  fi

  # About to stall: running checks are cheaper to rerun than a frozen Mac. Stop the newest daemons (least work lost)
  # with everything they started, until at most <hard> are left.
  if [ -n "$hard" ] && [ "$hard" -gt 0 ]; then
    local alive stopped=""
    alive=$((nlive - $(wc -l <"$TMP/pantsd-stopped")))
    extra=$((alive - hard))
    if [ "$extra" -gt 0 ]; then
      # Recently used but idle ones first (no work lost), then busy ones, newest first.
      { sort -t'|' -k1,1nr "$TMP/pantsd-idle"; sort -t'|' -k1,1n "$TMP/pantsd-busy"; } >"$TMP/pantsd-hard"
      while IFS='|' read -r age pid rss root; do
        [ "$extra" -gt 0 ] || break
        grep -qx "$pid" "$TMP/pantsd-stopped" && continue
        extra=$((extra - 1))
        act pantsd "$(mb "$rss")" "stop pantsd $pid ($(basename "$root"), any running check will need a rerun; Mac about to stall, $alive running, limit $hard)" kill_tree "$pid" "pantsd [$root" &&
          stopped+="${stopped:+, }$(basename "$root")"
      done <"$TMP/pantsd-hard"
      [ -n "$stopped" ] && { PANTS_RERUN=$stopped; keep "rerun the Pants checks that were stopped in: $stopped"; }
    fi
  fi

  # Orphaned Pants clients hold ~/.cache/pants/lmdb_store and make every new Pants run hang.
  awk -F'\t' -v max=$((PANTS_ORPHAN_MAX_H * 3600)) '
    function secs(t,  d,a,n){d=0; if(index(t,"-")){split(t,a,"-"); d=a[1]; t=a[2]} n=split(t,a,":"); return d*86400 + (n==3 ? a[1]*3600+a[2]*60+a[3] : a[1]*60+a[2])}
    $2==1 && ('"$PANTS_CLIENT"') && secs($3) > max {print $1"\t"$4"\t"$3}' "$TMP/procs" >"$TMP/pants-orphans"
  while IFS=$'\t' read -r pid rss et; do
    act pantsd "$(mb "$rss")" "stop orphaned Pants client $pid (running $et)" kill_gently "$pid"
  done <"$TMP/pants-orphans"
}

# ---------- Background processes ----------
# Detached = no terminal, parent gone (adopted by launchd) and not a launchd job or app.
# Detached processes into $TMP/bg: pid|kb|daemon or orphan|program|command|daemon name. Never one with a live parent.
classify_background() {
  awk -F'\t' -v me="$ME" -v min=$((BG_CLEAN_MIN_MB * 1024)) -v prot="^(${PROTECT_PROCESSES})\$" -v dev="^(${DEV_DAEMONS})\$" '
    FILENAME==ARGV[1] {ld[$1]=1; next}
    FILENAME==ARGV[2] {ap[$1]=1; next}
    $7!=me || $4<min || $8!="??" || $2!=1 || ($1 in ld) || ($1 in ap) || $6 ~ /^pantsd/ {next}
    $6 ~ /^\/(System|usr\/libexec|usr\/sbin|sbin|Library\/Apple)\// {next}
    {
      n=split($6, w, " "); b=w[1]; sub(/.*\//, "", b)
      if (b ~ prot) next
      kind="orphan"; main=""; dn=""
      if (b ~ dev) {kind="daemon"; dn=b}
      else {   # interpreters: judge only by the main class, module or script, never other arguments
        skip=0
        for (i=2; i<=n; i++) {
          t=w[i]
          if (skip) {skip=0; continue}
          if (b=="java" && t ~ /^(-cp|-classpath|--class-path|-jar|-p|--module-path|--add-opens|--add-exports|--add-modules)$/) {skip=1; continue}
          if (b ~ /^python[0-9.]*$/ && t=="-m") {main=w[i+1]; break}
          if (t ~ /^-/) continue
          main=t; break
        }
        if (b !~ /^(java|python[0-9.]*|node)$/) main=""
        if (main ~ /\/nx\/src\/daemon\// && "nx-daemon" ~ dev) {kind="daemon"; dn="nx-daemon"; main=""}   # runs as start.js
        if (main!="") { m=split(main, q, /[.\/]/); last=q[m]; if (m>1 && last ~ /^(js|py|jar)$/) last=q[m-1]; if (last ~ dev) {kind="daemon"; dn=last} }
      }
      c=substr($6, 1, 60); gsub(/\|/, " ", c); print $1"|"$4"|"kind"|"b"|"c"|"dn
    }' "$TMP/launchd-pids" "$TMP/app-pids" "$TMP/procs" >"$TMP/bg"
}

# Any detached process other than a dev daemon (a nohup job, a local server) is only flagged unless BG_ORPHAN_ACTION=stop.
tidy_background() {
  local factor=$1 min_idle pid rss kind grp cmd dn idle
  min_idle=$((BG_IDLE_MIN * 60 / factor))
  classify_background
  while IFS='|' read -r pid rss kind grp cmd dn; do
    [ "$kind" = orphan ] || continue
    idle=$(idle_s "$pid")
    [ "$idle" -ge "$min_idle" ] || continue
    if [ "$BG_ORPHAN_ACTION" = stop ]; then
      act process "$(mb "$rss")" "stop $grp $pid (detached, idle $((idle / 60)) min, $(mb "$rss") MB)" kill_gently "$pid" "$cmd"
    else
      flag "$grp $pid" "$(mb "$rss")" "detached, idle $((idle / 60)) min" "stop it if you no longer need it: $cmd" "kill $pid"
    fi
  done <"$TMP/bg"
  tidy_daemons "$factor"
}

# Dev daemons in DEV_DAEMONS: stopped after DAEMON_IDLE_MIN idle; beyond DAEMON_MAX of one kind the longest idle
# go first, never one used in the last DAEMON_CAP_MIN_IDLE minutes.
tidy_daemons() { # tidy_daemons <factor>
  local factor=${1:-1} min_idle pid rss kind grp cmd dn idle count
  min_idle=$((DAEMON_IDLE_MIN * 60 / factor))
  [ -s "$TMP/bg" ] || classify_background
  : >"$TMP/daemons"
  while IFS='|' read -r pid rss kind grp cmd dn; do
    [ "$kind" = daemon ] || continue
    # Hosting work (a test JVM, an app started by bootRun): busy, whatever its own CPU says.
    if pgrep -qP "$pid"; then keep "$dn $pid: running something"; continue; fi
    idle=$(idle_s "$pid")
    if [ "$idle" -ge "$min_idle" ]; then
      act process "$(mb "$rss")" "stop $dn $pid (idle $((idle / 60)) min, $(mb "$rss") MB)" kill_gently "$pid" "$cmd"
    else
      printf '%s|%s|%s|%s|%s\n' "$dn" "$idle" "$pid" "$rss" "$cmd" >>"$TMP/daemons"
    fi
  done <"$TMP/bg"
  sort -t'|' -k1,1 -k2,2nr "$TMP/daemons" >"$TMP/daemons.sorted"
  awk -F'|' -v max="$DAEMON_MAX" -v floor=$((DAEMON_CAP_MIN_IDLE * 60)) '
    NR==FNR {n[$1]++; next}
    n[$1] - max - stopped[$1] > 0 && $2 >= floor {stopped[$1]++; print $0"|"n[$1]}' "$TMP/daemons.sorted" "$TMP/daemons.sorted" >"$TMP/daemons-cap"
  while IFS='|' read -r dn idle pid rss cmd count; do
    act process "$(mb "$rss")" "stop $dn $pid (idle $((idle / 60)) min; $count running, limit $DAEMON_MAX, $(mb "$rss") MB)" kill_gently "$pid" "$cmd"
  done <"$TMP/daemons-cap"
}

# ---------- Apps ----------
gui_apps() { # name<TAB>pid for regular apps (Dock icon), not menu-bar helpers
  lsappinfo list 2>/dev/null | awk '
    /^ *[0-9]+\) "/ {match($0, /"[^"]*"/); n=substr($0, RSTART+1, RLENGTH-2)}
    / pid = [0-9]+/ && /type="Foreground"/ {match($0, /pid = [0-9]+/); print n"\t"substr($0, RSTART+6, RLENGTH-6)}'
}
quit_app() { # asks the app to quit, like ⌘Q; fails if it is still open after 20 s
  local pid=$1 i
  osascript -l JavaScript -e "ObjC.import('AppKit'); var a=\$.NSRunningApplication.runningApplicationWithProcessIdentifier($pid); if (a) a.terminate; ''" >/dev/null 2>&1
  for i in $(seq 1 20); do kill -0 "$pid" 2>/dev/null || return 0; sleep 1; done
  return 1
}
group_kb() { awk -F'\t' -v g="$1" -v me="$ME" '$10==g && $7==me {s+=$4} END{print s+0}' "$TMP/procs"; }

tidy_apps() {
  local factor=$1 name pid kb ago idle need
  [ "$APP_AUTO_QUIT" = 1 ] || return 0
  need=$((APP_QUIT_IDLE_H * 3600 / factor))
  # Until tracking has run that long, "not used" can't be told from "not seen yet".
  [ "$(tracking_age)" -ge "$need" ] || return 0
  gui_apps >"$TMP/apps"
  while IFS=$'\t' read -r name pid; do
    [ -n "$name" ] && [ -n "$pid" ] || continue
    [[ $name =~ ^(${APP_NEVER_QUIT})$ ]] && continue
    kb=$(group_kb "$name")
    [ "$kb" -ge $((APP_QUIT_MIN_MB * 1024)) ] || continue
    ago=$(focused_ago "$name"); ago=${ago:-$(tracking_age)}
    [ "$ago" -ge "$need" ] || continue
    idle=$(idle_s "app:$name")
    if [ "$idle" -lt 1800 ]; then keep "$name: not used for $((ago / 3600)) h but still working"; continue; fi
    if ! act app "$(mb "$kb")" "quit $name (not used for $((ago / 3600)) h, $(mb "$kb") MB)" quit_app "$pid"; then
      flag "$name" "$(mb "$kb")" "asked to quit, still open" "probably has unsaved work; save and quit it" "$(quit_cmd "$name")"
    fi
  done <"$TMP/apps"
}

# ---------- Flags ----------
# Anything big that wasn't cleaned: apps and program groups over FLAG_APP_MB, or one process over FLAG_PROC_MB.
flag_heavy() {
  local tight=0 grp kb n big idlen state ago hint fcmd=""
  # FLAG_ALL (mac-tidy.sh close): list apps in use too, since you asked what you could close.
  { [ "${FLAG_ALL:-0}" = 1 ] || flag_zone; } && tight=1
  awk -F'\t' -v me="$ME" '$7==me && $10!="com.apple.Virtualization.VirtualMachine" && $10 !~ /^(mds|mds_stores|mdworker|mdworker_shared|corespotlightd)$/ {s[$10]+=$4; n[$10]++; if ($4>m[$10]) m[$10]=$4; if ($11==1) a[$10]=1}
    END{for (g in s) print g"\t"s[g]"\t"n[g]"\t"m[g]"\t"(g in a)}' "$TMP/procs" |
    awk -F'\t' -v ga=$((FLAG_APP_MB * 1024)) -v gp=$((FLAG_PROC_MB * 1024)) '$2>=ga || $4>=gp' | sort -t$'\t' -k2,2nr >"$TMP/heavy"
  # Memory held outside your apps: VMs and system services, mentioned only in the warning zone.
  if [ "$tight" = 1 ]; then
    awk -F'\t' -v me="$ME" -v gp=$((FLAG_PROC_MB * 1024)) '
      $10=="com.apple.Virtualization.VirtualMachine" {vm+=$4; next}
      $10 ~ /^(mds|mds_stores|mdworker|mdworker_shared|corespotlightd)$/ {sp+=$4; next}
      END {if (vm>=gp) print "vm\tvirtual machines\t"vm; if (sp>=gp) print "spotlight\tSpotlight indexing\t"sp}' "$TMP/procs" >"$TMP/heavy-sys"
    while IFS=$'\t' read -r kind grp kb; do
      fcmd=""
      case $kind in
        vm) hint="Colima/Docker VMs: stop the ones you're not using; a lower COLIMA_MEMORY keeps it smaller"
          fcmd=$(colima list 2>/dev/null | awk 'NR>1 && $2=="Running" {printf "%scolima stop -p %s", (n++ ? "; " : ""), $1}') ;;
        spotlight) hint="exclude code folders in System Settings > Spotlight > Search Privacy" ;;
      esac
      flag "$grp" "$(mb "$kb")" "outside your apps" "$hint" "$fcmd"
    done <"$TMP/heavy-sys"
  fi
  gui_apps | cut -f1 >"$TMP/gui-names"
  while IFS=$'\t' read -r grp kb n big isapp; do
    # Only real GUI apps have a "last used" time; a bundled CLI (Claude Code ships as claude.app) is judged per process.
    isapp=0; grep -qxF "$grp" "$TMP/gui-names" && isapp=1
    idlen=$(awk -F'\t' -v g="$grp" -v me="$ME" -v now="$NOW" -v min=$((BG_IDLE_MIN * 60)) 'FILENAME==ARGV[1]{if ($5!="" && now-$5>=min) i[$1]=1; next} $10==g && $7==me && ($1 in i){c++} END{print c+0}' "$STATE/cpu.tsv" "$TMP/procs")
    if [ "$isapp" = 1 ]; then
      ago=$(focused_ago "$grp")
      if [ -n "$ago" ] && [ "$ago" -lt $((ACTIVE_WINDOW_MIN * 60)) ]; then state="in use"
      elif [ "$(idle_s "app:$grp")" -ge 1800 ]; then state="idle"; else state="working in the background"; fi
      hint="close tabs or windows you don't need, or quit it"; fcmd=$(quit_cmd "$grp")
    else
      fcmd=""
      if [ "$idlen" -ge "$n" ]; then state="idle"; elif [ "$idlen" -gt 0 ]; then state="$idlen of $n idle"; else state="in use"; fi
      # Only detached processes get a kill command; ones in a terminal are yours to close there.
      hint=$(awk -F'\t' -v g="$grp" -v me="$ME" -v now="$NOW" -v min=$((BG_IDLE_MIN * 60)) 'FILENAME==ARGV[1]{if ($5!="" && now-$5>=min) i[$1]=1; next} $10==g && $7==me && $8=="??" && $2==1 && ($1 in i){c++; if (c<=8) printf "%s ", $1} END{if (c>8) printf "... (%d in all)", c}' "$STATE/cpu.tsv" "$TMP/procs")
      # Never a kill command for protected processes or ones launchd restarts.
      [[ $grp =~ ^(${PROTECT_PROCESSES})$ ]] && hint=""
      [ -n "$hint" ] && [ -s "$TMP/launchd-pids" ] && hint=$(tr ' ' '\n' <<<"${hint%% ...*}" | grep . | grep -vxFf "$TMP/launchd-pids" | tr '\n' ' ')
      if [ -n "$hint" ]; then fcmd="kill ${hint%% ...*}"; fcmd=${fcmd% }; hint="stop the idle detached ones"
      elif [ "$idlen" -gt 0 ]; then hint="close the idle ones in their terminals"
      else hint="in use"; fi
    fi
    # Don't nag about what you're using unless memory is getting tight (the warning zone).
    if [ "$state" = "in use" ] && [ "$tight" = 0 ]; then continue; fi
    [ "$state" = "in use" ] && hint="you're using it; close what you can spare before the Mac stalls"
    # pantsd restarts on the next Pants run; stopping a busy one fails its running check.
    if [ "$grp" = pantsd ]; then
      fcmd="kill $(awk -F'\t' -v me="$ME" '$10=="pantsd" && $7==me {printf "%s ", $1}' "$TMP/procs")"; fcmd=${fcmd% }
      [ "$state" != idle ] && hint="$hint; stopping a busy one fails its running Pants check"
    fi
    [ "$n" -gt 1 ] && state="$state, $n processes"
    flag "$grp" "$(mb "$kb")" "$state" "$hint" "$fcmd"
  done <"$TMP/heavy"
}

tidy_processes() { # tidy_processes <factor>: 1 on schedule, 2 when memory is low (halves the waits), 3 in an emergency
  local factor=${1:-1} pidle=$PANTSD_IDLE_MIN pmax=$PANTSD_MAX
  local hard=""
  [ "$factor" -gt 1 ] && { pidle=$PANTSD_IDLE_MIN_WATCH; pmax=$PANTSD_MAX_WATCH; }
  [ "$factor" -gt 2 ] && [ "$EMERGENCY_STOP_BUSY" = 1 ] && hard=$PANTSD_MAX_EMERGENCY
  tidy_pants "$pidle" "$pmax" "$hard"
  [ "$factor" -gt 2 ] && factor=2   # an emergency only goes further with pantsd
  tidy_background "$factor"
  tidy_apps "$factor"
}
