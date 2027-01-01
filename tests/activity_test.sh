#!/bin/bash
# Idle detection and which processes get stopped, on fixture data: bash tests/activity_test.sh
set -u
REPO=$(cd "$(dirname "$0")/.." && pwd)
W=$(mktemp -d); trap 'rm -rf "$W"' EXIT
printf 'STEP_CONTAINERS=0\nBG_IDLE_MIN=60\nBG_CLEAN_MIN_MB=300\n' >"$W/conf"
export MAC_TIDY_STATE=$W/state MAC_TIDY_LOGDIR=$W/logs MAC_TIDY_CONF=$W/conf
# shellcheck source=/dev/null
for f in core activity schedule processes containers report; do . "$REPO/lib/$f.sh"; done
TMP=$W/tmp; mkdir -p "$TMP"; ME=501; DRY=1
fail=0
ok() { if eval "$2"; then echo "ok   $1"; else echo "FAIL $1"; fail=1; fi; }
T0=1800000000
# pid ppid etime memKB cwd command uid tty cpu_s group is_app
procs() { # procs <elapsed for all> <cpu of 100> <cpu of 200>
  {
    printf '100\t1\t%s\t512000\t\t/opt/x/bin/java -Xmx1g org.gradle.launcher.daemon.bootstrap.GradleDaemon 8.5\t501\t??\t%s\tjava\t0\n' "$1" "$2"
    printf '200\t1\t%s\t512000\t\t/usr/local/bin/python3 backfill.py --all\t501\t??\t%s\tpython3\t0\n' "$1" "$3"
    printf '300\t1\t%s\t512000\t\t/usr/local/bin/herdr-core --hc-launchd\t501\t??\t0\therdr-core\t0\n' "$1"
    printf '400\t999\t%s\t512000\t\t/usr/local/bin/rust-analyzer\t501\t??\t0\trust-analyzer\t0\n' "$1"
    printf '500\t1\t%s\t512000\t\tssh: /Users/x/.colima/_lima/colima/ssh.sock [mux]\t501\t??\t0\tssh:\t0\n' "$1"
    printf '600\t1\t%s\t512000\t\t/usr/local/bin/node server.js\t501\tttys001\t0\tnode\t0\n' "$1"
    printf '700\t1\t%s\t512000\t\t/usr/local/bin/node build.js --target bazel\t501\t??\t0\tnode\t0\n' "$1"
    printf '710\t1\t%s\t512000\t\t/usr/bin/python3 sync.py --out /tmp/sccache\t501\t??\t0\tpython3\t0\n' "$1"
    printf '720\t1\t%s\t512000\t\t/usr/bin/python3 tool.py dmypy.json\t501\t??\t0\tpython3\t0\n' "$1"
    printf '730\t1\t%s\t512000\t\t/usr/bin/python3 -m mypy.dmypy daemon\t501\t??\t0\tpython3\t0\n' "$1"
    printf '740\t1\t%s\t512000\t\t/usr/local/bin/node /w/node_modules/nx/src/daemon/server/start.js\t501\t??\t0\tnode\t0\n' "$1"
  } >"$TMP/procs"
}
: >"$TMP/launchd-pids"; : >"$TMP/app-pids"

# Two samples 5 min apart, both near-idle: idle since the first.
NOW=$T0; procs 01:00:00 10 10; sample_all
NOW=$((T0 + 300)); procs 01:05:00 10.5 10.5; sample_all
ok "first sighting of an old process is unknown, then idle from the first sample" '[ "$(idle_s 100)" = 300 ]'
# A run in the same minute must not reset the clocks.
sample_all
ok "a second sample in the same minute keeps the idle clock" '[ "$(idle_s 100)" = 300 ]'
# Busy process resets.
NOW=$((T0 + 600)); procs 01:10:00 11 40; sample_all
ok "a busy process is not idle" '[ "$(idle_s 200)" = 0 ]'
ok "an idle process keeps counting" '[ "$(idle_s 100)" = 600 ]'
# Sleep for 2 hours: the gap doesn't count as idle time.
NOW=$((T0 + 600 + 7200 + 300)); procs 03:15:00 11 40; sample_all
ok "sleep is not idle time" '[ "$(idle_s 100)" = 900 ]'
# pid reused by a new program: start time differs, so not the same process.
NOW=$((NOW + 300)); procs 00:02:00 0 0; sample_all
ok "a reused pid starts fresh" '[ "$(idle_s 100)" = 0 ]'

# Which detached processes are candidates, and how.
NOW=$T0; procs 05:00:00 1 1; tidy_background 1 >/dev/null
ok "build daemon (Gradle under java) is a stop candidate" 'grep -q "^100|.*|daemon|" "$TMP/bg"'
ok "nohup job is only flagged" 'grep -q "^200|.*|orphan|" "$TMP/bg"'
ok "herdr-core is protected" '! grep -q "^300|" "$TMP/bg"'
ok "a language server with a live parent is left alone" '! grep -q "^400|" "$TMP/bg"'
ok "the ssh mux is protected" '! grep -q "^500|" "$TMP/bg"'
ok "something in a terminal is left alone" '! grep -q "^600|" "$TMP/bg"'
ok "a daemon name in a node job's arguments doesn't make it a daemon" 'grep -q "^700|.*|orphan|" "$TMP/bg"'
ok "a daemon name in an output path doesn't make it a daemon" 'grep -q "^710|.*|orphan|" "$TMP/bg"'
ok "a daemon name in a file argument doesn't make it a daemon" 'grep -q "^720|.*|orphan|" "$TMP/bg"'
ok "python -m mypy.dmypy is a daemon" 'grep -q "^730|.*|daemon|" "$TMP/bg"'
ok "the nx daemon (node .../nx/src/daemon/server/start.js) is a daemon" 'grep -q "^740|.*|daemon|.*|nx-daemon$" "$TMP/bg"'

# Dev daemons: the idle rule, then DAEMON_MAX per kind (longest idle first, never one used in the last few minutes).
{ for p in 801 802 803 804 805; do echo "$p|512000|daemon|java|gradle $p|GradleDaemon"; done
  echo "901|512000|daemon|dmypy|dmypy|dmypy"; echo "950|512000|orphan|node|node x|"; } >"$TMP/bg"
idle_s() { case $1 in 801) echo 2400 ;; 802) echo 900 ;; 803) echo 600 ;; 804) echo 120 ;; 805) echo 60 ;; *) echo 600 ;; esac; }
DONE=(); DAEMON_IDLE_MIN=30 DAEMON_MAX=2 DAEMON_CAP_MIN_IDLE=5 tidy_daemons 1 >/dev/null
d=$(printf '%s\n' "${DONE[@]}")
ok "a daemon idle past DAEMON_IDLE_MIN is stopped" 'grep -q "stop GradleDaemon 801 (idle 40 min," <<<"$d"'
ok "beyond DAEMON_MAX the longest idle of that kind go first" 'grep -q "stop GradleDaemon 802 .*4 running, limit 2" <<<"$d" && grep -q "stop GradleDaemon 803 " <<<"$d"'
ok "the limit never stops one used in the last few minutes" '! grep -q " 804 \| 805 " <<<"$d"'
ok "the limit counts each kind on its own; orphans are not daemons" '! grep -q "dmypy\|950" <<<"$d" && [ ${#DONE[@]} = 3 ]'
unset -f idle_s; . "$REPO/lib/activity.sh"

# Low memory: free %, critical pressure, or swap under pressure.
WATCH_FREE_PCT=20 WATCH_SWAP_GB=6 WATCH_SWAP_GROWTH_MB=512
mem_free_pct() { echo "$F"; }; mem_pressure() { echo "$P"; }; swap_used_mb() { echo "$SW"; }
lowmem() { F=$1 P=$2 SW=$3; printf '%s %s\n%s %s\n' $((NOW - 240)) "$4" "$NOW" "$3" >"$STATE/swap.hist"; memory_low; } # free pressure swap swap_4min_ago
ok "low at 15% free under memory pressure" 'lowmem 15 2 0 0'
ok "not low at 15% free without memory pressure (a small Mac at rest)" '! lowmem 15 1 0 0'
ok "low at 10% free whatever the pressure reads" 'lowmem 10 1 0 0'
ok "low at 18% free with swap past the line, whatever the pressure reads" 'lowmem 18 1 7000 7000'
ok "an unreadable pressure level counts as normal, not as an error" 'F=10 P= SW=0; mem_pressure() { echo ""; }; memory_low; r=$?; mem_pressure() { echo "$P"; }; [ $r = 0 ]'
ok "not low at 33% free, normal pressure, no swap" '! lowmem 33 1 0 0'
ok "low at 33% free with swap climbing to 14 GB under warn pressure (the 30 Dec freeze)" 'lowmem 33 2 14692 13000'
ok "not low with 14 GB swap that is flat (macOS returns swap slowly)" '! lowmem 33 2 14692 14600'
ok "not low with growing swap but normal pressure" '! lowmem 33 1 14692 13000'
ok "low at critical pressure" 'lowmem 40 4 0 0'
# Warning zone (flags, including apps in use) starts well before cleanup can no longer help.
FLAG_ACTIVE_FREE_PCT=30 FLAG_SWAP_GB=8
zone() { F=$1 P=$2 SW=$3; printf '%s %s\n%s %s\n' $((NOW - 240)) "$4" "$NOW" "$3" >"$STATE/swap.hist"; flag_zone; }
ok "warn at 9 GB swap even with 35% free (the second 30 Dec crash)" 'zone 35 2 9166 9100'
ok "warn on a fast swap climb below 8 GB" 'zone 40 2 5000 4000'
ok "no warning at 45% free, 2 GB flat swap" '! zone 45 2 2000 2000'
ok "no warning at 9 GB swap that is flat (swap drains slowly after a spike)" '! zone 35 2 9200 9200'
ok "no warning at 9 GB swap rising without memory pressure" '! zone 35 1 9300 9200'
ok "warn at 30% free under memory pressure" 'zone 30 2 0 0'
ok "no warning at 30% free without memory pressure" '! zone 30 1 0 0'
FLAG_SWAP_GB=""; ram_mb() { echo 16384; }
ok "default swap line is half of RAM" '[ "$(flag_swap_mb)" = 8192 ]'

# Colima counts host-side Docker work as busy, typed with or without a path.
busy_re='^([^ ]*\/)?(docker|com\.docker\.cli|docker-buildx|docker-compose|nerdctl|pytest|native_client|go)( |$)'
for c in "docker pull postgres:16" "/opt/homebrew/bin/docker build ." "go test ./..." "docker-compose up"; do
  ok "busy: $c" '[ "$(printf "%s\n" "$c" | awk -v r="$busy_re" "\$0 ~ r" )" = "$c" ]'
done
ok "not busy: godoc" '[ -z "$(echo "godoc -http" | awk -v r="$busy_re" "\$0 ~ r")" ]'
grep -qF "$busy_re" "$REPO/lib/containers.sh" || { echo "FAIL busy pattern in containers.sh differs from the test"; fail=1; }
# Notifications: a flag repeats after FLAG_REPEAT_H, on escalation (warning -> low memory), or when much bigger.
mem_free_pct() { echo 50; }
DRY=0; FREED_MB=0; FLAG_REPEAT_H=3; : >"$STATE/flag-notified.tsv"; SENT=""
notify() { SENT="$1 | $2"; }
flags() { printf '%s\n' "$@" >"$TMP/flags"; : >"$TMP/done"; : >"$TMP/kept"; }
say() { SENT=""; LEVEL=$1 WARN_ONLY_NEW=$2 summary "T" >/dev/null; }
flags $'pantsd\t8000\tin use\th' $'Chrome\t7000\tin use\th'
say 1 1; ok "first warning notifies, heaviest first" '[[ $SENT == *"Heaviest: pantsd 7.8 GB"* ]]'
say 1 1; ok "the same warning again stays quiet" '[ -z "$SENT" ]'
say 2 0; ok "low memory with nothing freed still notifies (escalation)" '[[ $SENT == *"nothing it can free"* ]]'
flags $'pantsd\t11000\tin use\th' $'Chrome\t7000\tin use\th'
say 1 1; ok "a flag that grew by over 1 GB and 25% notifies again" '[[ $SENT == *"pantsd 10.7 GB"* ]]'
NOW=$((NOW + 4 * 3600)); flags $'Chrome\t7000\tin use\th'
say 1 1; ok "after FLAG_REPEAT_H it notifies again" '[ -n "$SENT" ]'
DRY=1

# Claude Code gate: which commands wait for room.
heavy() { grep -qE "$GATE_HEAVY" <<<"$1"; }
while IFS= read -r c; do ok "gate holds: $c" 'heavy "$c"'; done <<'EOF'
pants test src/python::
cd x && pants check ::
./pants test ::
pants --changed-since=origin/main test
pants fmt lint ::
docker compose up -d
docker compose -f x.yml up
docker compose --profile p up -d
docker run --rm img
docker build .
docker-compose up
bash -c "docker run img"
colima start -p default
colima restart
pytest -n 10
uv run pytest tests
python -m pytest -q
go test ./...
make test-run TEST=.
make -C x test
yarn test --changedSince=origin/dev
pnpm --filter web run test:unit --run
npx vitest run
FOO=1 timeout 600 pytest
podman run img
cargo test --workspace
cargo +nightly build
./gradlew build
gradle test
mvn -q verify
./mvnw package
bazel test //...
bazelisk build //app
buck2 test //x:y
bundle exec rspec spec/models
rails test
rake spec
swift test
dotnet test
xcodebuild -scheme App test
mix test
tox -e py312
sbt test
phpunit
EOF
while IFS= read -r c; do ok "gate passes: $c" '! heavy "$c"'; done <<'EOF'
docker ps
docker logs build-1
docker exec -it pg psql
docker stop x
git status
git commit -m "pants runtime fix"
printf 'run pytest later' > notes.txt
echo "pytest"
gh run list
ls -la
colima list
pants list :: && git push origin x-test
grep -r pytest src
cargo fmt
swift --version
bazel info
brew install maven
git commit -m "bump gradle wrapper"
EOF
ok "the gate is off unless you turn it on" '[ "$GATE" = 0 ]'
hd=$(printf '%s\n' "cat > t.txt <<'EOF'" "pytest -n 10" "cargo test" "EOF" "git add t.txt")
ok "text in a heredoc is not a command" '! without_heredocs <<<"$hd" | grep -qE "$GATE_HEAVY"'
hd=$(printf '%s\n' "python3 - <<PY" "x = 1" "PY" "pytest -q")
ok "a command after a heredoc still counts" 'without_heredocs <<<"$hd" | grep -qE "$GATE_HEAVY"'
gate_hook() { GATE=1 bash -c 'REPO=$1; . "$REPO/lib/core.sh"; grep -qE "$GATE_HEAVY" <<<"$(without_heredocs <<<"$2" | sed -E "s/$GATE_LIGHT/ /g")"' _ "$REPO" "$1"; }
ok "version and stop calls are light" '! gate_hook "./gradlew --stop" && ! gate_hook "mvn -v" && ! gate_hook "sbt --version"'
ok "a light call chained with a heavy one still counts" 'gate_hook "./gradlew --stop && pytest -q"'
long=$(printf 'pytest -q\n'; for i in $(seq 1 2500); do echo "echo line $i"; done)
ok "a very long heavy command still counts" 'gate_hook "$long"'
printf 'GATE_EXTRA=mytool   # my build\n' >"$W/conf-extra2"
ok "GATE_EXTRA with a comment works, with the usual prefixes" '( MAC_TIDY_CONF=$W/conf-extra2; . "$REPO/lib/core.sh"; for c in "mytool --all" "FOO=1 mytool" "zsh -c '"'"'mytool'"'"'" "mytool;"; do grep -qE "$GATE_HEAVY" <<<"$c" || exit 1; done )'
printf 'GATE_EXTRA="foo("\n' >"$W/conf-bad"
ok "an invalid GATE_EXTRA is ignored, the gate keeps working" '( MAC_TIDY_CONF=$W/conf-bad; . "$REPO/lib/core.sh" 2>/dev/null; [ -z "$GATE_EXTRA" ] && grep -qE "$GATE_HEAVY" <<<"pytest -q" )'
ok "a here-string is not a heredoc" '[ "$(without_heredocs <<<"grep x <<<y")" = "grep x <<<y" ]'
printf 'GATE_EXTRA=mytool\n' >"$W/conf-extra"
ok "GATE_EXTRA adds your own heavy programs" '( MAC_TIDY_CONF=$W/conf-extra; . "$REPO/lib/core.sh"; grep -qE "$GATE_HEAVY" <<<"mytool --all" && ! grep -qE "$GATE_HEAVY" <<<"mytoolbox" )'
ok "the swap trigger scales with RAM" '( WATCH_SWAP_GB=""; ram_mb() { echo 16384; }; [ "$(watch_swap_mb)" = 6144 ] && ram_mb() { echo 65536; } && [ "$(watch_swap_mb)" = 24576 ] && WATCH_SWAP_GB=4 && [ "$(watch_swap_mb)" = 4096 ] )'

# Gate job counting from a process table: Claude's zsh wrappers never count; a runner under pantsd or another
# runner is part of that job.
cat >"$TMP/ps" <<'EOF'
100 1 /bin/zsh -c source /x/snap.sh && eval 'pytest -n 10' < /dev/null
101 100 /usr/bin/python3 /venv/bin/pytest -n 10
102 101 /usr/bin/python3 -c import sys;exec(eval(sys.stdin.readline()))
110 1 /bin/zsh -c source /x/snap.sh && eval 'cd a && uv run pytest' < /dev/null
111 110 uv run pytest
112 111 /a/.venv/bin/python3 /a/.venv/bin/pytest
200 1 pantsd [/w/r1]
201 200 /cache/pex -I sandbox pytest-runner pytest
300 1 pantsd [/w/r2]
400 1 /bin/zsh -c source /x/snap.sh && eval 'git status' < /dev/null
500 1 cargo test --workspace
501 500 /w/target/debug/deps/app-1234
600 1 /usr/bin/java -cp /w/gradle/wrapper/gradle-wrapper.jar org.gradle.wrapper.GradleWrapperMain build
700 1 cargo run --bin server
710 1 /usr/bin/java -cp /w/gradle/wrapper/gradle-wrapper.jar org.gradle.wrapper.GradleWrapperMain bootRun
EOF
jobs=$(MAC_TIDY_GATE_PS=$TMP/ps bash "$REPO/claude-gate.sh" --jobs 2>/dev/null | awk '{print $1}' | tr '\n' ' ')
ok "gate counts each session's pytest once and a busy pantsd, never wrappers or idle pantsd" '[ "$jobs" = "101 112 200 500 600 " ]'

# Close commands for flagged items.
ok "quit command for an app" '[ "$(quit_cmd "Google Chrome")" = "osascript -e '"'"'quit app \"Google Chrome\"'"'"'" ]'
ok "stop command for a Colima profile" '[ "$(runtime_stop_cmd "Colima (work)")" = "colima stop -p work" ]'
ok "stop command for Docker Desktop quits the app" '[[ $(runtime_stop_cmd "Docker Desktop") == *"quit app \"Docker\""* ]]'
NOW=$(date +%s); printf 'Chrome\t5000\tidle\tquit it\techo closed-1\n' >"$STATE/recommendations.tsv"
ok "close runs nothing without a terminal unless --yes" '[[ $(close_cmd 1 </dev/null) == *"--yes"* ]]'
ok "close --yes runs the chosen command" '[[ $(close_cmd 1 --yes </dev/null) == *"closed Chrome"* ]]'

# Close with Claude: a run's items become a prompt; one click opens one session.
RUNS=$TMP/runs.jsonl
printf '%s\n' '{"ts":"2026-12-31T19:00:00+0500","flagged":[{"name":"Chrome","mb":5000,"state":"idle","hint":"quit it","cmd":"echo q"},{"name":"claude","mb":7000,"state":"idle","hint":"close in terminals","cmd":""}]}' >"$RUNS"
OPENED=0; open_claude() { OPENED=$((OPENED + 1)); cp "$1" "$TMP/prompt.out"; }; export CLAUDE_OPEN_LOCAL=1
NOW=$(date +%s); rm -rf "$STATE/claude-open"
claude_open all "2026-12-31T19:00:00+0500"
ok "Close with Claude puts every item in the prompt, with commands" 'grep -q "command: echo q" "$TMP/prompt.out" && grep -q "claude, 6.8 GB" "$TMP/prompt.out"'
ok "the prompt says sizes include swapped-out memory" 'grep -q "swapped out; ps RSS" "$TMP/prompt.out"'
claude_open all "2026-12-31T19:00:00+0500"
ok "a click delivered twice opens one session" '[ "$OPENED" = 1 ]'
claude_open 0 "2026-12-31T19:00:00+0500"
ok "one item opens a session with just that item" '[ "$OPENED" = 2 ] && grep -q Chrome "$TMP/prompt.out" && ! grep -q "claude," "$TMP/prompt.out"'
printf '%s\n' '{"ts":"2026-12-31T19:05:00+0500","trigger":"daemons","flagged":[]}' >>"$RUNS"
claude_open 0
ok "without a run time, the latest full run is used, not a quiet daemon check" 'grep -q Chrome "$TMP/prompt.out"'
unset -f open_claude; unset CLAUDE_OPEN_LOCAL

# pantsd limit: 2 busy, 1 past the idle rule, 3 recent (12, 8 and 2 min idle); limit 3 leaves room for 1 idle.
unset -f mem_free_pct mem_pressure swap_used_mb
NOW=$(date +%s); DONE=(); KEPT=()
pantsd_busy_now() { return 1; }
P=""; for i in 1 2 3 4 5 6; do mkdir -p "$W/r$i/.pants.d/workdir"; done
logat() { printf '%s [INFO] request completed\n' "$(date -r $((NOW - $2)) +%H:%M:%S)" >"$W/r$1/.pants.d/workdir/pants.log"; }
logat 3 2400; logat 4 480; logat 5 120; logat 6 720
{
  for i in 1 2 3 4 5 6; do printf '10%s\t1\t03:00:00\t2097152\t\tpantsd [%s]\t501\t??\t0\tpantsd\t0\n' "$i" "$W/r$i"; done
  printf '1101\t101\t00:10\t1024\t\t/usr/bin/python3 -m pytest\t501\t??\t0\tpython3\t0\n'
  printf '1102\t102\t00:10\t1024\t\t/usr/bin/python3 -m pytest\t501\t??\t0\tpython3\t0\n'
} >"$TMP/procs"
PANTSD_CAP_MIN_IDLE=5 PANTS_ORPHAN_MAX_H=100
tidy_pants 30 4
stops=$(printf '%s\n' "${DONE[@]+"${DONE[@]}"}" | grep -o 'stop pantsd 10[0-9]' | sort | tr '\n' ' ')
ok "idle rule stops the one idle 40 min; limit 4 stops only the longest idle of the rest (12 min)" '[ "$stops" = "stop pantsd 103 stop pantsd 106 " ]'
ok "busy daemons are never picked" '! printf "%s\n" "${DONE[@]}" | grep -qE "pantsd 10[12]"'
DONE=(); tidy_pants 30 1
stops=$(printf '%s\n' "${DONE[@]+"${DONE[@]}"}" | grep -o 'stop pantsd 10[0-9]' | sort | tr '\n' ' ')
ok "a daemon used in the last 5 min is kept even over the limit" '[ "$stops" = "stop pantsd 103 stop pantsd 104 stop pantsd 106 " ]'

# Emergency: busy daemons go too, newest first, until 2 are left; their children go with them.
for i in 1 2 3 4 5 6; do printf '10%s\t1\t0%s:00:00\t2097152\t\tpantsd [%s]\t501\t??\t0\tpantsd\t0\n' "$i" "$i" "$W/r$i"; done >"$TMP/procs"
printf '1101\t101\t00:10\t1024\t\t/usr/bin/python3 -m pytest\t501\t??\t0\tpython3\t0\n1102\t102\t00:10\t1024\t\t/usr/bin/python3 -m pytest\t501\t??\t0\tpython3\t0\n' >>"$TMP/procs"
DONE=(); tidy_pants 30 4 2
hard=$(printf '%s\n' "${DONE[@]+"${DONE[@]}"}" | grep 'about to stall' | grep -o 'pantsd 10[0-9]' | sort | tr '\n' ' ')
ok "emergency stops recently used idle daemons first, down to 2" '[ "$hard" = "pantsd 104 pantsd 105 " ]'
DONE=(); tidy_pants 30 4 1
hard=$(printf '%s\n' "${DONE[@]+"${DONE[@]}"}" | grep 'about to stall' | grep -o 'pantsd 10[0-9]' | tr '\n' ' ')
ok "then busy ones, newest first, down to 1" '[ "$hard" = "pantsd 104 pantsd 105 pantsd 101 " ]'
DONE=(); tidy_pants 30 4 ""
ok "no busy daemon is stopped outside an emergency" '! printf "%s\n" "${DONE[@]+"${DONE[@]}"}" | grep -q "about to stall"'

# Emergency trigger: critical pressure, or swap past 3/4 of RAM and still rising.
mem_pressure() { echo "$EP"; }; swap_used_mb() { echo "$ES"; }; swap_growth_mb() { echo "$EG"; }; ram_mb() { echo 16384; }
em() { EP=$1 ES=$2 EG=$3; emergency; }
ok "critical pressure is an emergency" 'em 4 2000 0'
ok "13 GB of swap climbing fast under pressure is an emergency" 'em 2 13000 600'
ok "13 GB of swap that is flat is not" '! em 2 13000 0'
ok "13 GB with a small rise is not (swap jitter)" '! em 2 13000 1'
ok "13 GB climbing without pressure is not" '! em 1 13000 600'
ok "9 GB rising is not an emergency (low-memory run handles it)" '! em 2 9000 600'
exit $fail
