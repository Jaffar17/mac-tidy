# shellcheck shell=bash
# Activity tracking: which app you last used, and which processes have been idle and for how long.
#   focus.tsv  app<TAB>last time it was in front
#   cpu.tsv    pid:start<TAB>cpu seconds<TAB>sampled at<TAB>idle since   (and app:<name> rows per app)

front_app() { lsappinfo info -only name "$(lsappinfo front 2>/dev/null)" 2>/dev/null | sed -n '1s/^"\([^"]*\)".*/\1/p'; }
user_idle_s() { local v; v=$(ioreg -c IOHIDSystem 2>/dev/null | awk '/HIDIdleTime/{print int($NF/1000000000); exit}'); echo "${v:-0}"; }

sample_focus() {
  local app; app=$(front_app)
  [ -f "$STATE/tracking-since" ] || echo "$NOW" >"$STATE/tracking-since"
  [ -n "$app" ] || return 0
  # Being in front while you're away from the keyboard doesn't count as use.
  [ "$(user_idle_s)" -lt 300 ] || return 0
  { grep -v -F -x -e "" "$STATE/focus.tsv" 2>/dev/null | awk -F'\t' -v a="$app" '$1!=a'; printf '%s\t%s\n' "$app" "$NOW"; } >"$STATE/focus.tsv.new"
  mv "$STATE/focus.tsv.new" "$STATE/focus.tsv"
}
focused_ago() { # seconds since the app was last in front; empty if never seen
  local t; t=$(awk -F'\t' -v a="$1" '$1==a{print $2}' "$STATE/focus.tsv" 2>/dev/null)
  [ -n "$t" ] && echo $((NOW - t))
}
tracking_age() { echo $((NOW - $(cat "$STATE/tracking-since" 2>/dev/null || echo "$NOW"))); }

# sample_cpu <seconds asleep since the last sample>. Updates cpu.tsv from the previous sample.
# Rows: pid<TAB>start<TAB>cpu s<TAB>sampled at<TAB>idle since; app rows use "app:<name>" and "-".
sample_cpu() {
  touch "$STATE/cpu.tsv"
  awk -F'\t' -v now="$NOW" -v thr="$IDLE_CPU_PCT" -v gap="${1:-0}" '
    function secs(t,  d,a,n){d=0; if(index(t,"-")){split(t,a,"-"); d=a[1]; t=a[2]} n=split(t,a,":"); return d*86400 + (n==3 ? a[1]*3600+a[2]*60+a[3] : a[1]*60+a[2])}
    FILENAME==ARGV[1] {ps[$1]=$2; pc[$1]=$3; pt[$1]=$4; pi[$1]=$5; next}
    {
      age=secs($3); start=now-age; k=$1
      same = (k in ps) && (start-ps[k] < 5 && ps[k]-start < 5)
      if (same && gap > 0) {   # the Mac slept: no verdict for this interval; idle time counts awake time only
        print k"\t"ps[k]"\t"$9"\t"now"\t"(pi[k]!="" ? pi[k]+gap : ""); gk[$10]=1; gs[$10]=1; next
      }
      if (same && now > pt[k]) { d=$9-pc[k]; dt=now-pt[k]; st=ps[k] }
      else if (age < 900) { d=$9; dt=age; st=start }   # new process: all its CPU is recent
      else { d=-1; dt=0; st=start }                     # first sighting of an old process: unknown
      idle=""
      if (d >= 0 && dt > 0) {
        if (d*100/dt < thr) idle = (same && pi[k]!="") ? pi[k] : (same ? pt[k] : now)
        gd[$10]+=d; if (dt>gdt[$10]) gdt[$10]=dt; gk[$10]=1
      } else gu[$10]=1
      print k"\t"st"\t"$9"\t"now"\t"idle
    }
    END {
      for (g in gk) {
        k="app:"g; r=(gdt[g]>0 ? gd[g]*100/gdt[g] : 100)
        if (g in gs) { print k"\t-\t-\t"now"\t"((k in pi) && pi[k]!="" ? pi[k]+gap : ""); continue }
        idle=""; if (!(g in gu) && r < thr) idle=(k in pi && pi[k]!="") ? pi[k] : ((k in pt) ? pt[k] : now)
        print k"\t-\t-\t"now"\t"idle
      }
    }' "$STATE/cpu.tsv" "$TMP/procs" 2>/dev/null >"$STATE/cpu.tsv.new" || true
  [ -s "$STATE/cpu.tsv.new" ] && mv "$STATE/cpu.tsv.new" "$STATE/cpu.tsv"
  return 0
}
# Needs snapshot_procs. Samples processes and containers at most once per minute, so a run right after a tick's
# sample doesn't reset the idle clocks.
sample_all() {
  local gap
  [ "$(cat "$STATE/last-sample" 2>/dev/null)" = "$NOW" ] && return 0
  gap=$(sample_gap)
  sample_cpu "$gap"; sample_containers "$gap"
  [ -f "$STATE/swap-now" ] && mv "$STATE/swap-now" "$STATE/swap-prev"
  swap_used_mb >"$STATE/swap-now"
  echo "$NOW" >"$STATE/last-sample"
}
# Seconds the Mac was asleep (or mac-tidy not running) since the last sample, beyond the normal interval; 0 if none.
sample_gap() {
  local last g; last=$(cat "$STATE/last-sample" 2>/dev/null) || { echo 0; return; }
  g=$((NOW - last - WATCH_EVERY_MIN * 60))
  if [ "$g" -gt $((WATCH_EVERY_MIN * 60)) ]; then echo "$g"; else echo 0; fi
}
# Called every tick: after a gap in ticks, shift "last used" times so sleep doesn't count as not using an app.
shift_for_sleep() {
  local last g; last=$(cat "$STATE/last-tick" 2>/dev/null) || { echo "$NOW" >"$STATE/last-tick"; return 0; }
  echo "$NOW" >"$STATE/last-tick"
  g=$((NOW - last - 60))
  [ "$g" -gt 300 ] || return 0
  [ -f "$STATE/focus.tsv" ] && awk -F'\t' -v g="$g" '{print $1"\t"$2+g}' "$STATE/focus.tsv" >"$STATE/focus.tsv.new" && mv "$STATE/focus.tsv.new" "$STATE/focus.tsv"
  [ -f "$STATE/tracking-since" ] && echo $(($(cat "$STATE/tracking-since") + g)) >"$STATE/tracking-since"
  return 0
}
# idle_s <pid> | idle_s app:<name>: seconds idle; 0 when active or not known yet
idle_s() {
  awk -F'\t' -v k="$1" -v now="$NOW" '$1==k {print ($5=="" ? 0 : now-$5); f=1} END{if(!f) print 0}' "$STATE/cpu.tsv" 2>/dev/null || echo 0
}
