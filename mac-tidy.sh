#!/bin/bash
# Frees memory on this Mac: idle Pants daemons, finished git worktrees, a capped and fresh Colima VM.
#   mac-tidy.sh run        full tidy (launchd runs it hourly 12:00-18:00)
#   mac-tidy.sh guard      cheap check (launchd, every 5 min); tidies memory only when it runs low
#   mac-tidy.sh dry-run    show what run would do, change nothing
#   mac-tidy.sh guard --force [--dry-run]   tidy memory now as if it were low
#   mac-tidy.sh stats [days]    what it did over the last days (default 7) and the Mac's state now
# Settings: mac-tidy.conf beside this script (copy mac-tidy.conf.example; defaults below).
set -uo pipefail

REPO=$(cd "$(dirname "$0")" && pwd)
export PATH="/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin:$HOME/.local/bin:$PATH"

# Defaults; the machine's mac-tidy.conf overrides them.
WORKTREE_ROOTS=()
COLIMA_PROFILE=default
COLIMA_CPU=4
COLIMA_MEMORY=6               # GiB
COLIMA_MAX_UPTIME_H=24        # restart an idle VM older than this
COLIMA_MIN_AVAIL_PCT=25       # restart an idle VM with less memory available inside
COLIMA_IGNORE_CONTAINERS="portainer"
DOCKER_LOCK_GLOB="/tmp/*docker*.lock"
PANTSD_IDLE_MIN=30
PANTSD_IDLE_MIN_GUARD=10
PANTS_ORPHAN_MAX_H=2
GUARD_FREE_PCT=20             # kern.memorystatus_level; the Mac stalls near 10
GUARD_COOLDOWN_MIN=15
REVIEW_WORKTREE_MAX_DAYS=2
PR_GRACE_H=24                 # leave a worktree alone this long after its PR last changed
# Ignored paths that are only build output; anything else ignored must match the main checkout's copy.
DISPOSABLE_IGNORED="node_modules .pants.d dist build .venv venv __pycache__ .mypy_cache .pytest_cache .ruff_cache .jest-cache .nuxt .output .turbo coverage .terraform .terragrunt-cache Pods .gradle target .DS_Store .terraform.lock.hcl .claude/settings.local.json"
CONF="$REPO/mac-tidy.conf"
# shellcheck source=/dev/null
[ -f "$CONF" ] && . "$CONF"
export DOCKER_HOST="${DOCKER_HOST:-unix://$HOME/.colima/$COLIMA_PROFILE/docker.sock}"

STATE="$HOME/.local/state/mac-tidy"
LOG="$HOME/Library/Logs/mac-tidy.log"
mkdir -p "$STATE" "$(dirname "$LOG")"
TMP=$(mktemp -d "${TMPDIR:-/tmp}/mac-tidy.XXXXXX")

MODE=${1:-dry-run}
FORCE=0; DRY=0; [ "$MODE" = dry-run ] && DRY=1
for a in "${@:2}"; do case $a in --force) FORCE=1 ;; --dry-run) DRY=1 ;; esac; done

DONE=()     # what changed, for the summary
KEPT=()     # what was left alone and why it matters
FREED_KB=0

log() { printf '%s [%s] %s\n' "$(date '+%F %T')" "$([ "$DRY" = 1 ] && echo dry-run || echo "$MODE")" "$*" | tee -a "$LOG" >&2; }
with_timeout() { local s=$1; shift; perl -e 'alarm shift; exec @ARGV' "$s" "$@"; }
notify() {
  [ "$DRY" = 1 ] && return
  osascript -e 'on run argv' -e 'display notification (item 2 of argv) with title (item 1 of argv)' -e 'end run' "$1" "$2" >/dev/null 2>&1 || true
}
act() { # act <description> <command...>: runs it unless dry-run
  local what=$1; shift
  if [ "$DRY" = 1 ]; then log "would: $what"; DONE+=("would $what"); return 0; fi
  if "$@" >>"$LOG" 2>&1; then log "did: $what"; DONE+=("$what"); return 0; fi
  log "failed: $what"; KEPT+=("failed: $what"); return 1
}
etime_s() { # ps etime [[dd-]hh:]mm:ss -> seconds
  local t=$1 d=0 h=0 m s
  case $t in *-*) d=${t%%-*}; t=${t#*-} ;; esac
  IFS=: read -r a b c <<<"$t"
  if [ -n "${c:-}" ]; then h=$a; m=$b; s=$c; else m=$a; s=$b; fi
  echo $(( 10#$d * 86400 + 10#$h * 3600 + 10#$m * 60 + 10#$s ))
}
mem_free_pct() { sysctl -n kern.memorystatus_level; }
mem_pressure() { sysctl -n kern.memorystatus_vm_pressure_level; } # 1 normal, 2 warn, 4 critical

cleanup() { rm -rf "$TMP"; [ -d "$STATE/run.lock" ] && [ "$(cat "$STATE/run.lock/pid" 2>/dev/null)" = $$ ] && rm -rf "$STATE/run.lock"; }
trap cleanup EXIT

take_lock() {
  if [ -d "$STATE/run.lock" ]; then
    local holder; holder=$(cat "$STATE/run.lock/pid" 2>/dev/null)
    if [ -n "$holder" ] && kill -0 "$holder" 2>/dev/null; then log "another run ($holder) is in progress"; exit 0; fi
    rm -rf "$STATE/run.lock"
  fi
  mkdir "$STATE/run.lock" 2>/dev/null || exit 0
  echo $$ >"$STATE/run.lock/pid"
}

# Snapshot of every process and its working directory: "pid<TAB>ppid<TAB>etime<TAB>rss<TAB>cwd<TAB>command".
snapshot_procs() {
  ps -axo pid=,ppid=,etime=,rss=,command= | awk '{pid=$1; ppid=$2; et=$3; rss=$4; $1=$2=$3=$4=""; sub(/^ +/,""); print pid"\t"ppid"\t"et"\t"rss"\t"$0}' >"$TMP/ps"
  with_timeout 60 lsof -nP -a -d cwd -Fpn 2>/dev/null | awk '/^p/{p=substr($0,2)} /^n/{print p"\t"substr($0,2)}' >"$TMP/cwd"
  awk -F'\t' 'NR==FNR{c[$1]=$2; next} {print $1"\t"$2"\t"$3"\t"$4"\t"(($1 in c)?c[$1]:"")"\t"$5}' "$TMP/cwd" "$TMP/ps" >"$TMP/procs"
}

kill_gently() { # kill_gently <pid>
  local pid=$1 i
  kill -TERM "$pid" 2>/dev/null || return 0
  for i in 1 2 3 4 5 6 7 8 9 10; do kill -0 "$pid" 2>/dev/null || return 0; sleep 1; done
  kill -KILL "$pid" 2>/dev/null; return 0
}

# ---------- Pants ----------
# awk test for a Pants client process (not pantsd): judged by the program, never by its arguments.
PANTS_CLIENT='$6 !~ /^pantsd/ && ($6 ~ /^[^ ]*\/(native_client|pants|scie-pants)( |$)/ || $6 ~ /^[^ ]*\/python[0-9.]*( -[^ ]+)* ([^ ]*\/bin\/pants|[^ ]*pants\.pex|-m pants)( |$)/)'

tidy_pants() {
  local idle_min=$1 now pid ppid et rss cwd cmd root age line last ago busy
  now=$(date +%s)
  awk -F'\t' '$6 ~ /^pantsd \[/' "$TMP/procs" >"$TMP/pantsd"
  while IFS=$'\t' read -r pid ppid et rss cwd cmd; do
    root=${cmd#pantsd [}; root=${root%]*}; root=${root%"${root##*[![:space:]]}"}
    age=$(etime_s "$et")
    if [ ! -d "$root" ]; then
      act "kill pantsd $pid (worktree gone: $(basename "$root"), $((rss / 1024)) MB)" kill_gently "$pid" && FREED_KB=$((FREED_KB + rss))
      continue
    fi
    # Busy: a child process (tests, tools), a Pants client in this buildroot, or a request still open in the log.
    busy=$(awk -F'\t' -v r="$root" -v me="$pid" "\$2==me || (\$1!=me && ($PANTS_CLIENT) && (\$5==r || index(\$5, r\"/\")==1))" "$TMP/procs" | head -1)
    if [ -n "$busy" ]; then KEPT+=("pantsd $(basename "$root"): a Pants run is in progress"); continue; fi
    line=$(grep -E 'handling request|request completed' "$root/.pants.d/workdir/pants.log" 2>/dev/null | tail -1)
    last=$(cut -c1-8 <<<"$line")
    if [ -n "$last" ]; then
      ago=$(( now - $(date -j -f '%H:%M:%S' "$last" +%s 2>/dev/null || echo "$now") ))
      [ "$ago" -lt 0 ] && ago=$((ago + 86400))
      [ "$ago" -gt "$age" ] && ago=$age
      if [[ $line == *"handling request"* ]] && [ "$ago" -lt 21600 ]; then
        KEPT+=("pantsd $(basename "$root"): request open for $((ago / 60)) min"); continue
      fi
    else
      ago=$age
    fi
    if [ "$ago" -ge $((idle_min * 60)) ]; then
      act "kill pantsd $pid ($(basename "$root"), idle $((ago / 60)) min, $((rss / 1024)) MB)" kill_gently "$pid" && FREED_KB=$((FREED_KB + rss))
    fi
  done <"$TMP/pantsd"

  # Orphaned Pants clients hold ~/.cache/pants/lmdb_store and make every new Pants run hang.
  awk -F'\t' -v max=$((PANTS_ORPHAN_MAX_H * 3600)) '
    function secs(t,  d,a,n){d=0; if(index(t,"-")){split(t,a,"-"); d=a[1]; t=a[2]} n=split(t,a,":"); return d*86400 + (n==3 ? a[1]*3600+a[2]*60+a[3] : a[1]*60+a[2])}
    $2==1 && ('"$PANTS_CLIENT"') && secs($3) > max {print $1"\t"$4"\t"$3}' "$TMP/procs" |
    while IFS=$'\t' read -r pid rss et; do
      act "kill orphaned Pants client $pid (running $et)" kill_gently "$pid"
    done
}

# ---------- Worktrees ----------
in_use_by() { # in_use_by <path>: prints "command (pid)" of a live process working inside it, pantsd aside
  awk -F'\t' -v r="$1" '$6 !~ /^pantsd/ && ($5==r || index($5, r"/")==1) {split($6,c," "); n=c[1]; sub(/.*\//,"",n); print n" ("$1")"; exit}' "$TMP/procs"
}

unlanded_commits() { # commits on no remote whose change is not on the default branch either (rebase merges rewrite SHAs)
  local base; base=$(git -C "$1" symbolic-ref -q --short refs/remotes/origin/HEAD || echo origin/main)
  git -C "$1" rev-list HEAD --not --remotes 2>/dev/null >"$TMP/unpushed"
  [ -s "$TMP/unpushed" ] || return 0
  git -C "$1" cherry "$base" HEAD 2>/dev/null | awk '/^\+/{print $2}' | grep -Fxf "$TMP/unpushed"
}

precious_ignored() { # precious_ignored <worktree> <main checkout>: ignored paths that are not build output and differ from main
  local p skip d
  git -C "$1" --no-optional-locks status --porcelain --ignored 2>/dev/null | sed -n 's/^!! //p' | while IFS= read -r p; do
    p=${p%/}; skip=0
    for d in $DISPOSABLE_IGNORED; do
      case "/$p/" in *"/$d/"*) skip=1; break ;; esac
    done
    [ "$skip" = 1 ] && continue
    if [ -d "$1/$p" ]; then diff -rq "$1/$p" "$2/$p" >/dev/null 2>&1 && continue
    else cmp -s "$1/$p" "$2/$p" && continue; fi
    echo "$p"
  done
}

pr_list() { # pr_list <repo dir>: caches the author's PRs for the repo; non-zero when gh can't answer
  local slug url out="$TMP/prs-$(basename "$1").json"
  url=$(git -C "$1" remote get-url origin 2>/dev/null) || return 1
  slug=$(sed -E 's#(git@github.com:|https://github.com/)##; s#\.git$##' <<<"$url")
  with_timeout 60 gh pr list -R "$slug" --author @me --state all --limit 500 \
    --json headRefName,state,headRefOid,updatedAt >"$out" 2>>"$LOG" || return 1
  echo "$out"
}

tidy_worktrees() {
  local root repo prs wt branch head line state oid updated user gitdir mtime st extra now
  now=$(date +%s)
  if ! grep -q "^$$"$'\t' "$TMP/cwd"; then KEPT+=("worktrees: could not read process folders (lsof), none removed"); return; fi
  for root in "${WORKTREE_ROOTS[@]+"${WORKTREE_ROOTS[@]}"}"; do
    for repo in "$root"/*/; do
      repo=${repo%/}
      [ -d "$repo/.git" ] || continue
      [ "$(git -C "$repo" worktree list | wc -l)" -gt 1 ] || continue
      prs=$(pr_list "$repo") || { KEPT+=("$(basename "$repo"): gh could not list PRs, no worktree removed"); continue; }
      git -C "$repo" worktree list --porcelain | awk '/^worktree /{w=substr($0,10)} /^branch /{b=substr($0,19)} /^detached/{b=""} /^$/{print w"\t"b; w=""; b="-"} END{if(w!="") print w"\t"b}' | tail -n +2 >"$TMP/wts"
      while IFS=$'\t' read -r wt branch; do
        [ -d "$wt" ] || continue
        user=$(in_use_by "$wt")
        if [ -n "$user" ]; then KEPT+=("$(basename "$wt"): open in $user"); continue; fi
        st=$(git -C "$wt" --no-optional-locks status --porcelain 2>/dev/null) || { KEPT+=("$(basename "$wt"): git status failed"); continue; }
        if [ -n "$st" ]; then KEPT+=("$(basename "$wt"): uncommitted changes"); continue; fi
        head=$(git -C "$wt" rev-parse HEAD 2>/dev/null) || continue
        if [ -z "$branch" ]; then # detached, e.g. review-* checkouts
          gitdir=$(git -C "$wt" rev-parse --absolute-git-dir)
          mtime=$(stat -f %m "$gitdir/HEAD" 2>/dev/null)
          [ -n "$mtime" ] || continue
          [ $(( now - mtime )) -ge $((REVIEW_WORKTREE_MAX_DAYS * 86400)) ] || continue
          if [ -n "$(git -C "$wt" rev-list -n1 HEAD --not --remotes 2>/dev/null)" ]; then
            KEPT+=("$(basename "$wt"): detached HEAD has commits on no remote"); continue
          fi
          extra=$(precious_ignored "$wt" "$repo" | head -3 | tr '\n' ' ')
          if [ -n "$extra" ]; then KEPT+=("$(basename "$wt"): ignored files not in main checkout: $extra"); continue; fi
          act "remove worktree $(basename "$wt") (detached, idle ${REVIEW_WORKTREE_MAX_DAYS}d+)" git -C "$repo" worktree remove "$wt"
          continue
        fi
        case $branch in main | master | dev | release*) continue ;; esac
        line=$(jq -r --arg b "$branch" '[.[] | select(.headRefName==$b)] | sort_by(.updatedAt) |
          if length==0 then "NONE" elif any(.state=="OPEN") then "OPEN"
          else (last | .state+"\t"+.headRefOid+"\t"+(.updatedAt|fromdateiso8601|tostring)) end' "$prs")
        IFS=$'\t' read -r state oid updated <<<"$line"
        case $state in NONE | OPEN) continue ;; esac
        [ $(( now - updated )) -ge $((PR_GRACE_H * 3600)) ] || continue
        # Keep commits made after the PR closed that exist nowhere else.
        if [ "$head" != "$oid" ] && ! git -C "$wt" merge-base --is-ancestor "$head" "$oid" 2>/dev/null &&
          [ -n "$(unlanded_commits "$wt")" ]; then
          KEPT+=("$(basename "$wt"): PR $state but has local commits not on GitHub"); continue
        fi
        extra=$(precious_ignored "$wt" "$repo" | head -3 | tr '\n' ' ')
        if [ -n "$extra" ]; then KEPT+=("$(basename "$wt"): ignored files not in main checkout: $extra"); continue; fi
        act "remove worktree $(basename "$wt") (PR $(tr "[:upper:]" "[:lower:]" <<<"$state"))" git -C "$repo" worktree remove "$wt" || continue
        if [ "$state" = MERGED ] && ! git -C "$repo" worktree list --porcelain | grep -qx "branch refs/heads/$branch"; then
          act "delete merged branch $branch" git -C "$repo" branch -D "$branch"
        fi
      done <"$TMP/wts"
      [ "$DRY" = 1 ] || git -C "$repo" worktree prune
    done
  done
}

# ---------- Colima ----------
tidy_colima() {
  local guard=$1 info status cpus mem_b docker_ok=0 busy="" lock="" vm avail total up reasons=() vm_rss ids
  info=$(colima list --json 2>/dev/null | jq -c --arg p "$COLIMA_PROFILE" 'select(.name==$p)')
  status=$(jq -r '.status // "Missing"' <<<"$info")
  if [ "$status" != Running ]; then KEPT+=("Colima is $status, left as is"); return; fi
  cpus=$(jq -r .cpus <<<"$info"); mem_b=$(jq -r .memory <<<"$info")

  if with_timeout 15 docker info >/dev/null 2>&1; then docker_ok=1; [ "$DRY" = 1 ] || rm -f "$STATE/docker-down-since"; fi
  # shellcheck disable=SC2086
  lock=$(ls -d $DOCKER_LOCK_GLOB 2>/dev/null | head -1)

  if [ "$docker_ok" = 1 ]; then
    # Testcontainers leftovers: exited for a day, or still running after 6 h with no test holding the lock.
    ids=$(docker ps -aq --filter label=org.testcontainers 2>/dev/null)
    if [ -n "$ids" ] && [ -z "$lock" ]; then
      # shellcheck disable=SC2086
      docker inspect $ids 2>/dev/null | jq -r '.[] | (.Created | sub("\\.[0-9]+";"") | fromdateiso8601) as $c |
        select((.State.Running|not) and $c < now-86400 or .State.Running and $c < now-21600) | .Id[0:12]' >"$TMP/tc"
      [ -s "$TMP/tc" ] && act "remove $(wc -l <"$TMP/tc" | tr -d ' ') stale testcontainers" xargs docker rm -f <"$TMP/tc"
    fi
    busy=$(docker ps --format '{{.Names}}' 2>/dev/null | grep -vxE "${COLIMA_IGNORE_CONTAINERS// /|}" | tr '\n' ' ')
  fi

  vm=$(with_timeout 20 colima ssh -p "$COLIMA_PROFILE" -- sh -c 'cut -d" " -f1 /proc/uptime; grep -E "^(MemTotal|MemAvailable):" /proc/meminfo' 2>/dev/null)
  up=$(sed -n 1p <<<"$vm" | cut -d. -f1)
  total=$(awk '/MemTotal/{print $2}' <<<"$vm"); avail=$(awk '/MemAvailable/{print $2}' <<<"$vm")
  vm_rss=$(awk -F'\t' '$6 ~ /com.apple.Virtualization.VirtualMachine/ {s+=$4} END{print s+0}' "$TMP/procs")

  if [ "$docker_ok" = 0 ]; then
    # Only a daemon that stays silent across two checks is wedged; until then, and while anything
    # might be talking to it, leave the VM alone.
    local since; since=$(cat "$STATE/docker-down-since" 2>/dev/null)
    [ -n "$since" ] || { since=$(date +%s); [ "$DRY" = 1 ] || echo "$since" >"$STATE/docker-down-since"; }
    busy=$(awk -F'\t' -v pp="$(awk -F'\t' '$6 ~ /^pantsd \[/{printf "%s ", $1}' "$TMP/procs")" '
      BEGIN{n=split(pp,a," "); for(i=1;i<=n;i++) pd[a[i]]=1}
      ($2 in pd) || $6 ~ /^[^ ]*\/(docker|com\.docker\.cli|pytest|native_client|go)( |$)/ || $6 ~ /^[^ ]*\/python[0-9.]*( -[^ ]+)* [^ ]*pytest/ {split($6,c," "); n=c[1]; sub(/.*\//,"",n); printf "%s(%s) ", n, $1}' "$TMP/procs" | cut -c1-120)
    if [ $(( $(date +%s) - since )) -ge 240 ]; then reasons+=("Docker not answering for $(( ($(date +%s) - since) / 60 )) min")
    else KEPT+=("Docker not answering; will restart Colima if it is still silent at the next check"); fi
  fi
  [ "$cpus" != "$COLIMA_CPU" ] || [ "$mem_b" != $((COLIMA_MEMORY * 1073741824)) ] && reasons+=("cap ${cpus} CPU/$((mem_b / 1073741824)) GB -> ${COLIMA_CPU}/${COLIMA_MEMORY}")
  [ -n "$total" ] && [ $((avail * 100 / total)) -lt "$COLIMA_MIN_AVAIL_PCT" ] && reasons+=("VM $((avail * 100 / total))% free")
  [ -n "$up" ] && [ "$up" -gt $((COLIMA_MAX_UPTIME_H * 3600)) ] && reasons+=("up $((up / 3600)) h")
  [ "$guard" = 1 ] && [ "$vm_rss" -gt 1572864 ] && reasons+=("Mac low on memory, VM holds $((vm_rss / 1048576)) GB")

  if [ ${#reasons[@]} -gt 0 ]; then
    local why; why=$(IFS=,; echo "${reasons[*]}")
    if [ -n "$lock" ]; then KEPT+=("Colima restart ($why) skipped: Docker tests hold $lock"); return; fi
    if [ -n "$busy" ]; then KEPT+=("Colima restart ($why) skipped: in use by $busy"); return; fi
    act "stop Colima ($why)" with_timeout 180 colima stop -p "$COLIMA_PROFILE" && FREED_KB=$((FREED_KB + vm_rss))
    act "start Colima at ${COLIMA_CPU} CPU / ${COLIMA_MEMORY} GB" with_timeout 300 colima start -p "$COLIMA_PROFILE" --cpu "$COLIMA_CPU" --memory "$COLIMA_MEMORY"
    if [ "$DRY" = 0 ]; then
      if with_timeout 30 docker info >/dev/null 2>&1; then rm -f "$STATE/docker-down-since"
      else notify "Colima did not come back" "Run: colima start --cpu $COLIMA_CPU --memory $COLIMA_MEMORY (see ~/Library/Logs/mac-tidy.log)"; fi
    fi
    return
  fi
  # Cheap freshening when no restart is due: hand page cache back inside the VM.
  act "drop Colima page cache" with_timeout 30 colima ssh -p "$COLIMA_PROFILE" -- sudo sh -c 'sync; echo 3 > /proc/sys/vm/drop_caches'
}

top_users() { # biggest memory users by program, for the notification
  awk -F'\t' '{split($6,c," "); n=c[1]; sub(/.*\//,"",n); a[n]+=$4} END{for(k in a) printf "%d %s\n", a[k]/1024, k}' "$TMP/procs" |
    sort -rn | head -4 | awk '{printf "%s%s %.1f GB", (NR>1?", ":""), $2, $1/1024}'
}

summary() {
  local title=$1 body d k
  for d in "${DONE[@]+"${DONE[@]}"}"; do echo "  done: $d"; done
  for k in "${KEPT[@]+"${KEPT[@]}"}"; do echo "  kept: $k"; [ "$DRY" = 1 ] || printf '%s [%s] kept: %s\n' "$(date '+%F %T')" "$MODE" "$k" >>"$LOG"; done
  body="${#DONE[@]} actions, ~$((FREED_KB / 1024)) MB freed. Free memory now $(mem_free_pct)%."
  [ ${#KEPT[@]} -gt 0 ] && body+=" ${#KEPT[@]} items kept (see log)."
  log "$title: $body"
  [ ${#DONE[@]} -gt 0 ] && notify "$title" "$body"
}

# Keep the log under ~1 MB.
[ -f "$LOG" ] && [ "$(stat -f %z "$LOG")" -gt 1048576 ] && mv "$LOG" "$LOG.1"

stats() {
  local days=${1:-7} since label next
  since=$(date -v-"${days}"d '+%F %T')
  echo "mac-tidy, last $days days (since $since)"
  cat "$LOG.1" "$LOG" 2>/dev/null | awk -v since="$since" '
    substr($0,1,19) < since || / \[dry-run\] / {next}
    / \[run\] start:/ {runs++}
    / \[guard\] low memory:/ {guards++}
    / (Mac tidy|Mac low on memory): / {if (match($0, /~[0-9]+ MB/)) mb += substr($0, RSTART+1, RLENGTH-4); last=$0}
    / did: kill pantsd/ {pantsd++}
    / did: kill orphaned Pants/ {orphans++}
    / did: remove worktree/ {wt++}
    / did: delete merged branch/ {br++}
    / did: remove [0-9]+ stale testcontainers/ {match($0, /remove [0-9]+/); tc += substr($0, RSTART+7, RLENGTH-7)}
    / did: start Colima/ {colima++}
    / failed: / {failed++; lastfail=$0}
    / kept: Colima restart/ {lastcolima=$0}
    END {
      printf "  hourly runs        %d\n  low-memory guards  %d\n  memory freed       ~%.1f GB\n", runs, guards, mb/1024
      printf "  pantsd stopped     %d (+%d orphaned clients)\n  worktrees removed  %d (%d merged branches deleted)\n", pantsd, orphans, wt, br
      printf "  testcontainers     %d removed\n  Colima restarts    %d\n  failures           %d\n", tc, colima, failed
      if (last) print "  last run           " substr(last,1,19) " " substr(last, index(last,": ")+2)
      if (lastcolima) print "  Colima on hold     " substr(lastcolima, index(lastcolima,"skipped: ")+9) " (" substr(lastcolima,1,16) ")"
      if (lastfail) print "  last failure       " lastfail
    }'
  echo; echo "now"
  snapshot_procs
  echo "  free memory        $(mem_free_pct)% (guard acts at ${GUARD_FREE_PCT}%), pressure $(mem_pressure), swap $(sysctl -n vm.swapusage | awk '{print $6}') used"
  awk -F'\t' '$6 ~ /^pantsd \[/ {n++; s+=$4} END{printf "  pantsd             %d running, %d MB\n", n, s/1024}' "$TMP/procs"
  local root repo n=0
  for root in "${WORKTREE_ROOTS[@]+"${WORKTREE_ROOTS[@]}"}"; do
    for repo in "$root"/*/; do [ -d "$repo/.git" ] && n=$((n + $(git -C "$repo" worktree list | wc -l) - 1)); done
  done
  echo "  worktrees          $n"
  colima list 2>/dev/null | awk -v p="$COLIMA_PROFILE" '$1==p {printf "  Colima             %s, %s CPU, %s %s (cap %s CPU / %s GiB)\n", $2, $4, $5, "", c, m}' c="$COLIMA_CPU" m="$COLIMA_MEMORY"
  for label in local.mac-tidy local.mac-tidy-guard; do
    launchctl print "gui/$(id -u)/$label" >/dev/null 2>&1 && echo "  $label  loaded" || echo "  $label  NOT loaded"
  done
  next=$(( $(date +%H | sed 's/^0//') + 1 ))
  if [ "$next" -ge 12 ] && [ "$next" -le 18 ]; then echo "  next hourly run    $(printf %02d "$next"):00"; else echo "  next hourly run    12:00"; fi
}

case $MODE in
  stats) stats "${2:-7}" ;;
  run | dry-run)
    take_lock
    log "start: free memory $(mem_free_pct)%, pressure $(mem_pressure)"
    snapshot_procs
    tidy_pants "$PANTSD_IDLE_MIN"
    tidy_worktrees
    snapshot_procs
    tidy_colima 0
    summary "Mac tidy"
    ;;
  guard)
    free=$(mem_free_pct); pressure=$(mem_pressure)
    if [ "$FORCE" = 0 ] && [ "$free" -gt "$GUARD_FREE_PCT" ] && [ "$pressure" -lt 4 ]; then exit 0; fi
    last=$(cat "$STATE/last-guard" 2>/dev/null || echo 0)
    if [ "$FORCE" = 0 ] && [ $(( $(date +%s) - last )) -lt $((GUARD_COOLDOWN_MIN * 60)) ]; then exit 0; fi
    take_lock
    [ "$DRY" = 1 ] || date +%s >"$STATE/last-guard"
    log "low memory: free ${free}%, pressure $pressure"
    snapshot_procs
    tidy_pants "$PANTSD_IDLE_MIN_GUARD"
    tidy_colima 1
    snapshot_procs
    summary "Mac low on memory"
    log "biggest users: $(top_users)"
    if [ ${#DONE[@]} -eq 0 ] && [ $(( $(date +%s) - $(cat "$STATE/last-nothing" 2>/dev/null || echo 0) )) -ge 3600 ]; then
      [ "$DRY" = 1 ] || date +%s >"$STATE/last-nothing"
      notify "Mac low on memory" "Nothing safe to free. Biggest: $(top_users)"
    fi
    ;;
  *) sed -n '2,7p' "$0" | sed 's/^# \{0,1\}//'; exit 1 ;;
esac
