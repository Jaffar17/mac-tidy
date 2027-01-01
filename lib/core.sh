# shellcheck shell=bash
# Settings, logging, locking and the process snapshot shared by every step.

MAC_TIDY_VERSION=0.1.0

# ---------- Defaults (mac-tidy.conf overrides any of them) ----------
# Schedule. launchd wakes mac-tidy every minute; these decide what it does.
RUN_EVERY_MIN=60              # full run cadence inside the window
RUN_WINDOW="12:00-18:00"      # HH:MM-HH:MM, may cross midnight; "" = any time
RUN_DAYS="Mon-Sun"            # Mon-Fri, Mon,Wed,Fri, ...
WATCH_EVERY_MIN=5             # how often memory and activity are sampled
WATCH_FREE_PCT=20             # free memory % at which a low-memory run starts, while macOS reports memory pressure
# macOS counts memory it can swap out as free, so "free %" can read 30%+ while the Mac thrashes. Swap is the real alarm.
WATCH_SWAP_GB=""              # with memory pressure at warn or worse, this much swap in use (empty = 3/8 of RAM: 6 GB on 16 GB)...
WATCH_SWAP_GROWTH_MB=""      # ...and still growing this much (empty = 1/32 of RAM: 512 MB on 16 GB) between samples starts a low-memory run
                              # (macOS gives swap back slowly, so a high but flat level alone isn't an emergency)
WATCH_COOLDOWN_MIN=15         # gap between low-memory runs
DIGEST_AT="18:05"             # daily summary notification; "" = off

# Steps
STEP_PROCESSES=1
STEP_CONTAINERS=1
STEP_WORKTREES=1

# Activity: what counts as "you are using it"
ACTIVE_WINDOW_MIN=30          # an app focused this recently is active
IDLE_CPU_PCT=1                # average CPU below this between samples = idle

# Processes and apps
BG_CLEAN_MIN_MB=""            # background process size worth stopping (empty = 1/50 of RAM: 327 MB on 16 GB)
BG_IDLE_MIN=60                # idle this long before a background process is stopped
# Build daemons that detach and restart on demand (matched on the program or, for java/python/node, its main module).
# Not language servers or dev servers: those belong to a live editor or terminal.
DEV_DAEMONS='GradleDaemon|GradleWorkerMain|KotlinCompileDaemon|kotlin-daemon|dmypy|nx-daemon|bazel|buck2d|sccache'
DAEMON_IDLE_MIN=30            # stop a DEV_DAEMONS process idle this long (pantsd has its own PANTSD_* settings)
DAEMON_MAX=""                 # empty = one per 5 GB of RAM (3 on 16 GB). Most of each DEV_DAEMONS kind at once (parallel worktrees start one each); longest idle go first
DAEMON_CAP_MIN_IDLE=5         # DAEMON_MAX never stops one used in the last this many minutes
DAEMON_CHECK_EVERY_MIN=5      # how often dev daemons (pantsd and DEV_DAEMONS) are checked between full runs; 0 = only in full runs
BG_ORPHAN_ACTION=flag         # flag | stop: other detached processes (nohup jobs, servers) are only flagged by default
APP_AUTO_QUIT=0               # 1 = quit idle apps (like ⌘Q; apps with unsaved work ask first)
APP_QUIT_IDLE_H=4             # not used for this long
APP_QUIT_MIN_MB=""            # and at least this big (empty = 1/32 of RAM: 512 MB on 16 GB)
APP_NEVER_QUIT='Finder|Terminal|iTerm2|Ghostty|WezTerm|Alacritty|kitty|Warp|Herdr|Claude|Google Chrome|Safari|Firefox|Arc|Brave Browser|Microsoft Edge|Slack|Visual Studio Code|Code|Cursor|Windsurf|Zed|Xcode|PyCharm|GoLand|WebStorm|IntelliJ IDEA|DataGrip|Rider|CLion|Android Studio|zoom.us|Microsoft Teams|Docker|Docker Desktop|OrbStack|Rancher Desktop|Podman Desktop|1Password|Mail|Calendar|Messages|Notes|System Settings|Tailscale|Tunnelblick|Viscosity|WireGuard|GlobalProtect|Cisco Secure Client|NordVPN|ExpressVPN|Proton VPN|Little Snitch|LuLu|UTM|Parallels Desktop|VMware Fusion|VirtualBox|Simulator|LM Studio|Ollama|OBS|Postman|Insomnia|Bruno|TablePlus|DBeaver|Sequel Ace|Beekeeper Studio|Sublime Text|Nova|BBEdit|Obsidian|Spotify|Music|Podcasts|QuickTime Player|Screen Sharing|Microsoft Remote Desktop|Windows App|Figma|Keynote|Pages|Numbers|Microsoft Word|Microsoft Excel|Microsoft PowerPoint|Microsoft Outlook|Discord|WhatsApp|Telegram|Signal|Linear|Notion'
FLAG_APP_MB=""                # flag an app (all its processes) above this (empty = 1/8 of RAM, at most 8 GB: 2 GB on 16 GB)
FLAG_PROC_MB=""               # flag a single process above this (empty = 1/16 of RAM, at most 4 GB: 1 GB on 16 GB)
# Warning zone: heavy things are flagged, including ones in use, well before the Mac stalls. Any of these starts it:
FLAG_ACTIVE_FREE_PCT=30       # free memory at or below this %, while macOS reports memory pressure
FLAG_SWAP_GB=""               # swap at or above this; empty = half the Mac's RAM (a 16 GB Mac froze at 14-16 GB)
                              # ...or swap growing WATCH_SWAP_GROWTH_MB in WATCH_EVERY_MIN with pressure at warn
FLAG_REPEAT_H=3               # don't notify about the same thing more often
# Program names (basename) never stopped, whatever their size.
PROTECT_PROCESSES='hc|hc-.*|herdr.*|tmux|screen|mosh-server|ssh|ssh:|sshd|ssh-agent|autossh|gpg-agent|colima|limactl|vfkit|krunkit|gvproxy|qemu-system-.*|com\.docker\..*|docker|dockerd|containerd|orbstack|OrbStack Helper|podman|Tailscale|tailscaled|launchd|mac-tidy\.sh|bash|zsh|sh|fish|login'
PANTSD_IDLE_MIN=30
PANTSD_IDLE_MIN_WATCH=10
PANTSD_MAX=""                 # never more pantsd than this (each can hold 2-5 GB; empty = one per 5 GB of RAM, 3 on 16 GB); the longest idle go first
PANTSD_MAX_WATCH=""           # the same limit during a low-memory run (empty = 2/3 of PANTSD_MAX)
PANTSD_CAP_MIN_IDLE=5         # the limit never stops a pantsd used in the last this many minutes
EMERGENCY_STOP_BUSY=1         # when the Mac is about to stall, stop running pantsd (newest first) beyond PANTSD_MAX_EMERGENCY
PANTSD_MAX_EMERGENCY=""       # their checks fail and need a rerun; 0 = never stop a busy pantsd (empty = PANTSD_MAX_WATCH)
EMERGENCY_SWAP_GB=""          # swap level that, still rising, counts as about to stall; empty = three quarters of RAM
EMERGENCY_COOLDOWN_MIN=2      # minutes between emergency runs
PANTS_ORPHAN_MAX_H=2

# Containers (Docker Desktop, Colima, OrbStack, Rancher Desktop, Podman)
CONTAINER_ACTION=flag         # flag | stop
CONTAINER_IDLE_MIN=120        # idle this long before a container is stopped
CONTAINER_IDLE_CPU_PCT=0.5
PROTECT_CONTAINERS='portainer'  # name regex; labels mac-tidy.keep=true and devcontainer.local_folder also protect
PROTECT_RESTART_ALWAYS=1      # keep containers whose restart policy is always/unless-stopped
TESTCONTAINER_EXITED_H=24
TESTCONTAINER_RUNNING_H=6
DOCKER_LOCK_GLOB="/tmp/*docker*.lock"
# Claude Code gate (claude-gate.sh, a PreToolUse hook): sessions wait for room before Docker, Pants or test work.
GATE=0                        # 1 = the Claude Code gate: sessions wait for memory before heavy commands (install.sh asks)
CLAUDE_TERMINAL=auto          # where "Close with Claude" opens Claude: auto (herdr, else iTerm, else Terminal), herdr, iterm, terminal, none (copy the prompt)
CLAUDE_CWD="$HOME"            # the folder that Claude session starts in
GATE_MAX_JOBS=""              # heavy jobs at once (empty = one per 8 GB of RAM, at most a quarter of the CPUs: 2 on 16 GB); one may always run unless memory pressure is critical
GATE_WAIT_S=1500              # how long the hook holds a command in the queue (the hook's timeout is 1800 s)
GATE_RETRY_WAIT_S=540         # claude-gate.sh --wait: under the 10 min a session's command may run
# Calls that only print or stop something, removed before matching: ./gradlew --stop frees memory.
GATE_LIGHT='(gradlew?|mvnw?|sbt|tox|nox|xcodebuild|rspec|phpunit|ctest|cargo|bazel|bazelisk|swift|dotnet|pytest|py\.test|jest|vitest)[[:space:]]+(-v|-h|-V|--version|-version|--help|--stop|--status|-list|--collect-only|--co)([[:space:]]|$)'
GATE_EXTRA=''                  # more heavy programs for the gate, as a regex of command names: 'mytool|other-build'
GATE_JOB_MAX_MIN=60            # a test run or build older than this (a dev server, an attached compose up) no longer counts as a job
GATE_HOLD_S=120               # a command let through counts as running for this long, until its processes show
GATE_HEAVY=$'(^|[;&|(`{]|[[:space:]]-c[[:space:]]+["\'])[[:space:]]*(env[[:space:]]+)?([A-Za-z_]+=[^[:space:]]*[[:space:]]+)*(timeout[[:space:]]+[0-9]+[[:space:]]+)?((uv|poetry|pipenv)[[:space:]]+run[[:space:]]+|bundle[[:space:]]+exec[[:space:]]+|npx[[:space:]]+|python[0-9.]*[[:space:]]+-m[[:space:]]+)?([^[:space:];&|]*/)?(docker([[:space:]]+-[^[:space:]]+([[:space:]]+[^-[:space:]][^[:space:]]*)?)*[[:space:]]+(run|build|((compose|buildx)([[:space:]]+-[^[:space:]]+([[:space:]]+[^-[:space:]][^[:space:]]*)?)*[[:space:]]+(up|run|build)))|docker-compose([[:space:]]+-[^[:space:]]+([[:space:]]+[^-[:space:]][^[:space:]]*)?)*[[:space:]]+(up|run|build)|colima[[:space:]]+(start|restart)|(nerdctl|podman)[[:space:]]+(run|build|compose)|pants([[:space:]]+-[^[:space:]]+)*[[:space:]]+(test|check|lint|package|run|fmt|fix|generate-lockfiles|export)|pytest|py\\.test|go[[:space:]]+test|make([[:space:]]+-[^[:space:]]+([[:space:]]+[^-[:space:]][^[:space:]]*)?)*[[:space:]]+([A-Za-z0-9_.-]*[-_.:])?test[A-Za-z0-9_.:-]*|(yarn|pnpm|npm)([[:space:]]+-[^[:space:];&|]+([[:space:]]+[^-[:space:];&|][^[:space:];&|]*)?)*([[:space:]]+workspace[[:space:]]+[^[:space:];&|]+)?[[:space:]]+(run[[:space:]]+)?test(:[A-Za-z0-9_.:-]*)?|jest|vitest|cargo([[:space:]]+[+][^[:space:]]+)?[[:space:]]+(build|test|run|check|clippy|bench|nextest)|gradlew?|mvnw?|(bazel|bazelisk)[[:space:]]+(build|test|run|coverage)|buck2[[:space:]]+(build|test|run)|sbt|rspec|(rake|rails)[[:space:]]+(test|spec)[A-Za-z0-9_:.-]*|swift[[:space:]]+(build|test)|dotnet[[:space:]]+(build|test|run)|xcodebuild|mix[[:space:]]+(test|compile)|phpunit|tox|nox|ctest)([[:space:]]|$|[;&|)\'"])'
RUNTIME_IDLE_FLAG_H=2         # flag a runtime with no containers for this long
COLIMA_CPU=""                 # set both to enforce a Colima cap
COLIMA_MEMORY=""              # GiB
COLIMA_MAX_UPTIME_H=24
COLIMA_MIN_AVAIL_PCT=25
COLIMA_IGNORE_CONTAINERS="portainer"

# History
HISTORY_DAYS=90               # run records kept for stats and the report (about 1-2 KB per run)

# Worktrees
WORKTREE_ROOTS=()
PR_GRACE_H=24
REVIEW_WORKTREE_MAX_DAYS=2
DISPOSABLE_IGNORED="node_modules .pants.d dist build .venv venv __pycache__ .mypy_cache .pytest_cache .ruff_cache .jest-cache .nuxt .output .turbo coverage .terraform .terragrunt-cache Pods .gradle target .DS_Store .terraform.lock.hcl .claude/settings.local.json"

CONF=${MAC_TIDY_CONF:-$REPO/mac-tidy.conf}
# shellcheck source=/dev/null
[ -f "$CONF" ] && . "$CONF"
if [ -n "$GATE_EXTRA" ]; then
  _gh=${GATE_HEAVY/|ctest)(/|ctest|$GATE_EXTRA)(}
  grep -qE "$_gh" </dev/null 2>/dev/null
  if [ $? -eq 2 ]; then
    [ -t 2 ] && echo "mac-tidy: GATE_EXTRA is not a valid regex, ignoring it: $GATE_EXTRA" >&2
    GATE_EXTRA=""
  else GATE_HEAVY=$_gh; fi
fi
# Names from the first version.
[ -n "${GUARD_FREE_PCT:-}" ] && WATCH_FREE_PCT=$GUARD_FREE_PCT
[ -n "${GUARD_COOLDOWN_MIN:-}" ] && WATCH_COOLDOWN_MIN=$GUARD_COOLDOWN_MIN
[ -n "${PANTSD_IDLE_MIN_GUARD:-}" ] && PANTSD_IDLE_MIN_WATCH=$PANTSD_IDLE_MIN_GUARD

for v in RUN_EVERY_MIN:60 WATCH_EVERY_MIN:5 PANTSD_CAP_MIN_IDLE:5 DAEMON_IDLE_MIN:30 DAEMON_CAP_MIN_IDLE:5 EMERGENCY_COOLDOWN_MIN:2 GATE_WAIT_S:1500 GATE_RETRY_WAIT_S:540 GATE_HOLD_S:120 GATE_JOB_MAX_MIN:60; do
  _n=${v%%:*}
  case ${!_n} in '' | *[!0-9]* | 0)
    [ -t 2 ] && echo "mac-tidy: $_n must be a whole number above 0, using ${v#*:}" >&2
    printf -v "$_n" %s "${v#*:}" ;;
  esac
done
case $DAEMON_CHECK_EVERY_MIN in '' | *[!0-9]*) DAEMON_CHECK_EVERY_MIN=5 ;; esac
case $WATCH_SWAP_GB in *[!0-9]* | 0) WATCH_SWAP_GB="" ;; esac
# Sizes and counts left empty scale with the Mac, so the same defaults suit 8 GB and 128 GB.
RAM_MB=${MAC_TIDY_RAM_MB:-$(( $(sysctl -n hw.memsize) / 1048576 ))}
_per5=$((RAM_MB / 5120)); [ "$_per5" -lt 1 ] && _per5=1
_jobs=$((RAM_MB / 8192)); _cpu=$(( ${MAC_TIDY_NCPU:-$(sysctl -n hw.ncpu)} / 4 )); [ "$_cpu" -lt "$_jobs" ] && _jobs=$_cpu; [ "$_jobs" -lt 1 ] && _jobs=1
scaled() { # scaled <name> <value for this Mac>: an empty setting takes the value, a bad one too (with a warning)
  case ${!1} in
    '') printf -v "$1" %s "$2" ;;
    *[!0-9]* | 0) [ -t 2 ] && echo "mac-tidy: $1 must be a whole number above 0, using $2" >&2; printf -v "$1" %s "$2" ;;
  esac
}
scaled WATCH_SWAP_GROWTH_MB $((RAM_MB / 32)); scaled BG_CLEAN_MIN_MB $((RAM_MB / 50)); scaled APP_QUIT_MIN_MB $((RAM_MB / 32))
_fa=$((RAM_MB / 8)); [ "$_fa" -gt 8192 ] && _fa=8192; _fp=$((RAM_MB / 16)); [ "$_fp" -gt 4096 ] && _fp=4096
scaled FLAG_APP_MB "$_fa"; scaled FLAG_PROC_MB "$_fp"
scaled PANTSD_MAX "$_per5"; scaled DAEMON_MAX "$_per5"; scaled GATE_MAX_JOBS "$_jobs"
_w=$((PANTSD_MAX * 2 / 3)); [ "$_w" -lt 1 ] && _w=1; scaled PANTSD_MAX_WATCH "$_w"
case $PANTSD_MAX_EMERGENCY in '' | *[!0-9]*) PANTSD_MAX_EMERGENCY=$PANTSD_MAX_WATCH ;; esac
[ "$GATE_WAIT_S" -gt 1700 ] && GATE_WAIT_S=1700   # the hook is given 1800 s

STATE=${MAC_TIDY_STATE:-$HOME/.local/state/mac-tidy}
LOGDIR=${MAC_TIDY_LOGDIR:-$HOME/Library/Logs/mac-tidy}
LOG="$LOGDIR/mac-tidy.log"
RUNS="$LOGDIR/runs.jsonl"
mkdir -p "$STATE" "$LOGDIR"

# Bounded disk use: each log keeps 1 MB plus one older copy; run records keep HISTORY_DAYS (pruned in record_run).
for f in "$LOG" "$LOGDIR/launchd.log"; do
  [ -f "$f" ] && [ "$(stat -f %z "$f")" -gt 1048576 ] && mv "$f" "$f.1"
done

NOW=${MAC_TIDY_NOW:-$(date +%s)} # tests pin the clock
DRY=0
TRIGGER=manual
DONE=()   # "category<TAB>description<TAB>MB"
KEPT=()   # reasons something was left alone
FLAGS=()  # "name<TAB>MB<TAB>state<TAB>hint"

log() { printf '%s [%s] %s\n' "$(date '+%F %T')" "$([ "$DRY" = 1 ] && echo dry-run || echo "$TRIGGER")" "$*" >>"$LOG"; [ -t 2 ] || [ "${VERBOSE:-0}" = 1 ] && printf '%s\n' "$*" >&2; return 0; }
with_timeout() { local s=$1; shift; perl -e 'alarm shift; exec @ARGV' "$s" "$@"; }
# Notifications come from a small native "mac-tidy" app (notifier/main.swift): macOS asks once whether it may
# notify, and clicking one opens the report. Built on first use; rebuilt when the source or repo path changes.
NOTIFY_DIR="$HOME/Library/Application Support/mac-tidy"
NOTIFY_APP="$NOTIFY_DIR/mac-tidy.app"
NOTIFY_BIN="$NOTIFY_APP/Contents/MacOS/mac-tidy"
build_notifier() {
  local src="$REPO/notifier/main.swift" stamp
  stamp="$REPO alerts-links $(shasum "$src" 2>/dev/null | cut -c1-12)"
  [ -x "$NOTIFY_BIN" ] && [ "$(cat "$NOTIFY_DIR/built" 2>/dev/null)" = "$stamp" ] && return 0
  # An out-of-date app would still answer mac-tidy:// links the old way: it goes, even if no new one can be built.
  if [ -d "$NOTIFY_APP" ]; then
    /System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -u "$NOTIFY_APP" >/dev/null 2>&1
    rm -rf "$NOTIFY_APP"
  fi
  # /usr/bin/swiftc is a stub without the command line tools; a failed build is retried after a day.
  xcode-select -p >/dev/null 2>&1 && command -v swiftc >/dev/null || return 1
  [ "$(cat "$NOTIFY_DIR/build-failed" 2>/dev/null)" = "$stamp" ] &&
    [ $(( $(date +%s) - $(stat -f %m "$NOTIFY_DIR/build-failed" 2>/dev/null || echo 0) )) -lt 86400 ] && return 1
  mkdir -p "$NOTIFY_DIR"; rm -rf "$NOTIFY_APP"; mkdir -p "$NOTIFY_APP/Contents/MacOS"
  cat >"$NOTIFY_APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleIdentifier</key><string>local.mac-tidy.alerts</string>
  <key>NSUserNotificationAlertStyle</key><string>alert</string>
  <key>CFBundleName</key><string>mac-tidy</string>
  <key>CFBundleDisplayName</key><string>mac-tidy</string>
  <key>CFBundleExecutable</key><string>mac-tidy</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>1.0</string>
  <key>CFBundleURLTypes</key><array><dict>
    <key>CFBundleURLName</key><string>mac-tidy actions</string>
    <key>CFBundleURLSchemes</key><array><string>mac-tidy</string></array>
  </dict></array>
  <key>LSUIElement</key><true/>
</dict></plist>
PLIST
  with_timeout 180 swiftc -O -o "$NOTIFY_BIN" "$src" >>"$LOG" 2>&1 || { rm -rf "$NOTIFY_APP"; echo "$stamp" >"$NOTIFY_DIR/build-failed"; return 1; }
  codesign --force -s - "$NOTIFY_APP" >/dev/null 2>&1
  # So the report's mac-tidy:// links reach it.
  /System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f "$NOTIFY_APP" >/dev/null 2>&1
  echo "$REPO" >"$NOTIFY_DIR/repo"; echo "$stamp" >"$NOTIFY_DIR/built"
}
notify() { # notify <title> <message>
  [ "$DRY" = 1 ] && return 0
  # Through LaunchServices, not as a child: launchd kills a job's leftover processes when the tick exits.
  # Turned off in System Settings: say so in the log and still show it the plain way, so nothing goes silent.
  local off=0
  [[ $(cat "$NOTIFY_DIR/status" 2>/dev/null) == denied* ]] && off=1
  if build_notifier; then
    rm -f "$NOTIFY_DIR/status"
    open -g -n -a "$NOTIFY_APP" --args --notify "$1" "$2" >/dev/null 2>&1 && [ "$off" = 0 ] && return 0
  fi
  # Still tried above, so turning them back on is noticed at the next notification.
  [ "$off" = 1 ] && log "notifications for mac-tidy are off (System Settings > Notifications > mac-tidy); shown via Script Editor instead"
  osascript -e 'on run argv' -e 'display notification (item 2 of argv) with title (item 1 of argv)' -e 'end run' "$1" "$2" >/dev/null 2>&1 || true
}
# Asked through LaunchServices, as notifications are sent: run directly, macOS may not see it as the app.
notify_status() {
  build_notifier || { echo "unavailable (no swiftc)"; return; }
  rm -f "$NOTIFY_DIR/permission"
  open -g -n -W -a "$NOTIFY_APP" --args --status >/dev/null 2>&1
  cat "$NOTIFY_DIR/permission" 2>/dev/null || echo "unknown"
}
act() { # act <category> <MB freed> <description> <command...>: runs it unless dry-run
  local cat=$1 mb=$2 what=$3; shift 3
  if [ "$DRY" = 1 ]; then log "would: $what"; DONE+=("$cat"$'\t'"would $what"$'\t'"$mb"); return 0; fi
  if "$@" >>"$LOG" 2>&1; then log "did: $what"; DONE+=("$cat"$'\t'"$what"$'\t'"$mb"); return 0; fi
  log "failed: $what"; KEPT+=("failed: $what"); return 1
}
keep() { KEPT+=("$*"); }
flag() { FLAGS+=("$1"$'\t'"$2"$'\t'"$3"$'\t'"${4:-}"$'\t'"${5:-}"); } # flag <what> <MB> <state> <hint> [command that closes it]
quit_cmd() { # a name with quotes or backslashes is escaped for both AppleScript and the shell
  case $1 in *[\'\"\\]*) local n=${1//\\/\\\\}; n=${n//\"/\\\"}; printf 'osascript -e %q' "quit app \"$n\"" ;;
    *) printf "osascript -e 'quit app \"%s\"'" "$1" ;; esac
}
kill_gently() { # kill_gently <pid> [command it must still be running]
  local pid=$1 want=${2:-} i now
  if [ -n "$want" ]; then
    now=$(ps -o command= -p "$pid" 2>/dev/null)
    [ -n "$now" ] || return 0
    [ "${now:0:${#want}}" = "$want" ] || { echo "pid $pid is now a different program; left alone"; return 1; }
  fi
  kill -TERM "$pid" 2>/dev/null || return 0
  for i in 1 2 3 4 5 6 7 8 9 10; do kill -0 "$pid" 2>/dev/null || return 0; sleep 1; done
  kill -KILL "$pid" 2>/dev/null; return 0
}
kill_tree() { # kill_tree <pid> <command prefix>: its descendants first, so nothing it started is left running
  local want=$2 kids k now
  now=$(ps -o command= -p "$1" 2>/dev/null)
  [ -n "$now" ] || return 0
  [ "${now:0:${#want}}" = "$want" ] || { echo "pid $1 is now a different program; left alone"; return 1; }
  kids=$(descendants "$1")
  for k in $kids; do kill -TERM "$k" 2>/dev/null; done
  kill_gently "$1" "$want"
  sleep 2; for k in $kids; do kill -KILL "$k" 2>/dev/null; done
  return 0
}
descendants() { local c; for c in $(pgrep -P "$1" 2>/dev/null); do echo "$c"; descendants "$c"; done; }
etime_s() { # [[dd-]hh:]mm:ss -> seconds
  local t=$1 d=0 h=0 m s a b c
  case $t in *-*) d=${t%%-*}; t=${t#*-} ;; esac
  IFS=: read -r a b c <<<"$t"
  if [ -n "${c:-}" ]; then h=$a; m=$b; s=$c; else m=$a; s=$b; fi
  echo $((10#$d * 86400 + 10#$h * 3600 + 10#$m * 60 + 10#$s))
}
mem_free_pct() { sysctl -n kern.memorystatus_level; }
mem_pressure() { sysctl -n kern.memorystatus_vm_pressure_level; } # 1 normal, 2 warn, 4 critical
ram_mb() { echo "$RAM_MB"; }
without_heredocs() { # a command without its heredoc bodies, which are text, not commands
  # Follows quotes, $( ), backticks and (( )) like bash, so only a real << outside them starts a heredoc.
  # Stack entries: d = "...", s = $( ) or ( ), b = backtick, a = (( )); sq: 1 = '...', 2 = $'...'.
  awk -v SQ="'" -v DQ='"' '
    function top() { return d ? st[d] : "" }
    function push(m) { st[++d]=m }
    function pop() { if (d) d-- }
    nh > ih && !cont { t=$0; if (strip[ih+1]) sub(/^\t+/, "", t); if (t == term[ih+1] && ++ih == nh) nh=ih=0; next }
    { print; cont=0; n=length($0); i=1
      while (i <= n) {
        c=substr($0, i, 1); c2=substr($0, i, 2); m=top()
        if (sq == 1) { if (c == SQ) sq=0; i++; continue }
        if (sq == 2) { if (c == "\\") { i+=2; continue } if (c == SQ) sq=0; i++; continue }
        if (c == "\\") { if (i == n && m != "d") cont=1; i+=2; continue }
        if (m == "d") {
          if (c == DQ) pop()
          else if (substr($0, i, 3) == "$((") { push("a"); push("a"); i+=3; continue }
          else if (c2 == "$(") { push("s"); i+=2; continue }
          else if (c == "`") push("b")
          i++; continue
        }
        if (m == "a") { if (c == "(") push("a"); else if (c == ")") pop(); i++; continue }
        if (c2 == "$" SQ) { sq=2; i+=2; continue }
        if (c == SQ) { sq=1; i++; continue }
        if (c == DQ) { push("d"); i++; continue }
        if (substr($0, i, 3) == "$((" ) { push("a"); push("a"); i+=3; continue }
        if (c2 == "((") { push("a"); push("a"); i+=2; continue }
        if (c2 == "$(") { push("s"); i+=2; continue }
        if (c == "(") { push("s"); i++; continue }
        if (c == ")") { if (m == "s") pop(); i++; continue }
        if (c == "`") { if (m == "b") pop(); else push("b"); i++; continue }
        if (c == "#" && (i == 1 || substr($0, i-1, 1) ~ /[ \t;&|(]/)) break
        if (substr($0, i, 3) == "<<<") { i+=3; continue }
        if (c2 != "<<") { i++; continue }
        i+=2; s=0; w=""
        if (substr($0, i, 1) == "-") { s=1; i++ }
        while (substr($0, i, 1) ~ /[ \t]/) i++
        while (i <= n) {
          c=substr($0, i, 1)
          if (c ~ /[ \t;&|<>()]/) break
          if (c == SQ || c == DQ) { j=index(substr($0, i+1), c); if (!j) j=n-i+1; w=w substr($0, i+1, j-1); i+=j+1; continue }
          if (c == "\\") { w=w substr($0, i+1, 1); i+=2; continue }
          w=w c; i++
        }
        if (w != "") { nh++; term[nh]=w; strip[nh]=s }
      } }'
}
watch_swap_mb() { if [ -n "$WATCH_SWAP_GB" ]; then echo $((WATCH_SWAP_GB * 1024)); else echo $(($(ram_mb) * 3 / 8)); fi; }
emergency_swap_mb() { if [ -n "$EMERGENCY_SWAP_GB" ]; then echo $((EMERGENCY_SWAP_GB * 1024)); else echo $(($(ram_mb) * 3 / 4)); fi; }
flag_swap_mb() { if [ -n "$FLAG_SWAP_GB" ]; then echo $((FLAG_SWAP_GB * 1024)); else echo $(($(ram_mb) / 2)); fi; }
swap_used_mb() { sysctl -n vm.swapusage 2>/dev/null | awk '{v=$6; sub(/M$/,"",v); printf "%d\n", v} END{if (!NR) print 0}'; }
mb() { echo $(($1 / 1024)); } # KB -> MB

cleanup() { rm -rf "${TMP:-/nonexistent}"; [ -d "$STATE/run.lock" ] && [ "$(cat "$STATE/run.lock/pid" 2>/dev/null)" = $$ ] && rm -rf "$STATE/run.lock"; return 0; }
epoch_of() { # epoch_of <file> <default>: the number in it, or the default when missing, empty or damaged
  local v; v=$(cat "$1" 2>/dev/null); case $v in '' | *[!0-9]*) echo "$2" ;; *) echo "$v" ;; esac
}
# A lock older than this, or held by a pid that is no longer mac-tidy, is left over from a crash or reboot.
lock_stale() { # lock_stale <lock dir> <max age s> <command the holder must be running>
  local holder; holder=$(cat "$1/pid" 2>/dev/null)
  local m; m=$(stat -f %m "$1" 2>/dev/null) || return 1   # gone: someone else has just released it
  [ $(( $(date +%s) - m )) -ge "$2" ] && return 0
  [ -n "$holder" ] || return 1   # just created; the pid file follows
  kill -0 "$holder" 2>/dev/null || return 0
  ps -o command= -p "$holder" 2>/dev/null | grep -q "$3" || return 0
  return 1
}
take_lock() { # take_lock: non-zero when another run holds it
  if [ -d "$STATE/run.lock" ]; then
    local holder; holder=$(cat "$STATE/run.lock/pid" 2>/dev/null)
    [ "$holder" = $$ ] && return 0
    lock_stale "$STATE/run.lock" 7200 mac-tidy || return 1
    rm -rf "$STATE/run.lock"
  fi
  mkdir "$STATE/run.lock" 2>/dev/null || return 1
  echo $$ >"$STATE/run.lock/pid"
}

# Every process: pid ppid etime memKB cwd command uid tty cpu_s group is_app, tab-separated.
# memKB is the larger of RSS and top's footprint.
# group = the .app it belongs to, else the program name.
snapshot_procs() {
  local with_cwd=${1:-1}
  ps -axo pid=,ppid=,etime=,rss=,uid=,tty=,time=,command= | awk '
    function cpu(t,  a,n){n=split(t,a,":"); return n==3 ? a[1]*3600+a[2]*60+a[3] : a[1]*60+a[2]}
    {pid=$1; ppid=$2; et=$3; rss=$4; u=$5; tty=$6; t=$7; $1=$2=$3=$4=$5=$6=$7=""; sub(/^ +/,""); c=$0
     exe=c; i=index(exe, " -"); if (i) exe=substr(exe, 1, i-1)   # the program path, without its arguments
     g=""; app=0; if (match(exe, /\/[^\/]+\.app\//)) {g=substr(exe, RSTART+1, RLENGTH-6); app=1}
     if (g=="") {split(c, w, " "); g=w[1]; sub(/.*\//, "", g)}
     print pid"\t"ppid"\t"et"\t"rss"\t"c"\t"u"\t"tty"\t"cpu(t)"\t"g"\t"app}' >"$TMP/ps"
  # Real footprint, compressed pages included; RSS misses memory macOS has compressed.
  top -l 1 -stats pid,mem 2>/dev/null | awk '
    $1=="PID" {on=1; next}
    on && $1 ~ /^[0-9]+$/ {v=$2; sub(/[+-]$/,"",v); u=substr(v, length(v)); n=substr(v, 1, length(v)-1)+0
      k=(u=="G") ? n*1048576 : (u=="M") ? n*1024 : (u=="K") ? n : (u=="B") ? n/1024 : v/1024
      printf "%s\t%d\n", $1, k}' >"$TMP/footprint"
  : >"$TMP/cwd"
  [ "$with_cwd" = 1 ] && with_timeout 60 lsof -nP -a -d cwd -Fpn 2>/dev/null | awk '/^p/{p=substr($0,2)} /^n/{print p"\t"substr($0,2)}' >"$TMP/cwd"
  awk -F'\t' 'FILENAME==ARGV[1]{fp[$1]=$2; next} FILENAME==ARGV[2]{c[$1]=$2; next} {m=$4; if (($1 in fp) && fp[$1]>m) m=fp[$1]; print $1"\t"$2"\t"$3"\t"m"\t"(($1 in c)?c[$1]:"")"\t"$5"\t"$6"\t"$7"\t"$8"\t"$9"\t"$10}' "$TMP/footprint" "$TMP/cwd" "$TMP/ps" >"$TMP/procs"
  launchctl list 2>/dev/null | awk 'NR>1 && $1 ~ /^[0-9]+$/ {print $1}' >"$TMP/launchd-pids"
  # Processes macOS registers as apps (Dock apps, menu-bar apps, agents); never "background" for us.
  lsappinfo list 2>/dev/null | sed -n 's/.* pid = \([0-9][0-9]*\).*/\1/p' >"$TMP/app-pids"
}
