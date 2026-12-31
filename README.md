# mac-tidy

A memory manager for engineers on a Mac. It frees memory held by things you have stopped using (idle background processes and dev daemons, apps you haven't touched for hours, idle Docker containers on any runtime, finished git worktrees) and tells you about heavy apps you are still using, without getting in your way.

## How it decides

It measures each process's real memory footprint (compressed memory included, which RSS misses) and watches two signals of use:

- **Which app is in front**, sampled every minute, only while you're at the keyboard.
- **CPU used between checks** for every process and container. Nearly zero for a long time means idle.

Then, for each thing using memory:

| What | Done automatically | Never touched |
|---|---|---|
| `pantsd`: idle ones, and the longest idle beyond `PANTSD_MAX` (3) running at once; detached build daemons (`DEV_DAEMONS`: Gradle, Kotlin, `dmypy`, Bazel...) | stopped once idle for `BG_IDLE_MIN` and at least `BG_CLEAN_MIN_MB` | anything with a live parent (an editor's language server, a terminal's dev server); protected programs (`PROTECT_PROCESSES`); launchd jobs and macOS |
| Other detached processes (a `nohup` job, a local server) | flagged with a `kill` command; stopped only with `BG_ORPHAN_ACTION=stop` | as above |
| Apps (opt in: `APP_AUTO_QUIT=1`) | quit like ⌘Q when unused for `APP_QUIT_IDLE_H` hours, idle and large (an app with unsaved work asks first, so nothing is lost) | anything used in the last `ACTIVE_WINDOW_MIN` minutes; `APP_NEVER_QUIT` (browsers, editors, terminals, chat, VMs, database tools...) |
| Heavy apps, VMs and Spotlight | flagged above `FLAG_APP_MB` / `FLAG_PROC_MB` with what to do; in the warning zone (swap past half your RAM, free memory at 30% or less, or swap climbing fast) everything heavy is flagged, apps in use included, with a notification every few minutes for anything new | — |
| Containers (Docker Desktop, Colima, OrbStack, Rancher Desktop, Podman) | flagged when idle (no CPU, network or disk activity) for `CONTAINER_IDLE_MIN`, stopped with `CONTAINER_ACTION=stop`; stale testcontainers removed; Colima kept at its cap and restarted when idle | protected names, `mac-tidy.keep=true`, dev containers, restart policy always; everything while a `/tmp/*docker*.lock` is held or a build, pull or test is running; daemons it can't tell are local (flag only); volumes and images |
| Git worktrees under `WORKTREE_ROOTS` | removed once their PR is merged or closed for `PR_GRACE_H` | uncommitted changes, unpushed commits, open PRs, a live process in them |

## When it runs

launchd wakes it every minute; your settings decide what that minute does:

- **Every minute:** note which app is in front. Takes milliseconds.
- **Every minute:** record swap. In the warning zone, flag what is heavy (at most every `WATCH_EVERY_MIN`).
- **Every `WATCH_EVERY_MIN` (5):** sample CPU and memory. If free memory is at or below `WATCH_FREE_PCT` (20%), or swap is over `WATCH_SWAP_GB` (6 GB) and still growing while macOS reports memory pressure, tidy straight away, at any time of day. (macOS counts swappable memory as free, so free % alone can look fine while the Mac thrashes.)
- **Every `RUN_EVERY_MIN` (60) inside `RUN_WINDOW` (12:00–18:00) on `RUN_DAYS`:** a full run, including worktrees.
- **At `DIGEST_AT` (18:05):** one summary notification for the day.

All of these are settings in `mac-tidy.conf` and take effect on the next minute, with no reinstall. Time the Mac spends asleep never counts as idle time.

Out of the box it only stops what restarts by itself (build daemons, testcontainers) and removes finished worktrees; quitting apps and stopping containers are flagged until you turn them on.

## Seeing what it did

```sh
./mac-tidy.sh stats            # today: freed memory, what was stopped, what needs you, the Mac now
./mac-tidy.sh stats 7          # last 7 days (or 30)
./mac-tidy.sh log 5            # the last 5 runs in detail: done, flagged, kept and why
./mac-tidy.sh report           # HTML dashboard of the last 30 days, opens in your browser
./mac-tidy.sh config           # every setting in effect
```

Every run appends one JSON record (1–2 KB) to `~/Library/Logs/mac-tidy/runs.jsonl`, kept for `HISTORY_DAYS` (90); `stats`, `log`, `report` and the daily digest are built from it. `~/Library/Logs/mac-tidy/mac-tidy.log` has the line-by-line log, capped at 1 MB plus one older copy. All in, mac-tidy never uses more than about 3 MB of disk. You get a notification when a run freed memory or something new needs you, at most once every `FLAG_REPEAT_H` hours per item. **Claude Code gate.** For parallel Claude Code sessions, `install.sh` adds a `PreToolUse` hook (`claude-gate.sh`) to `~/.claude/settings.json`. Before a session runs Docker (`docker run/build/compose up`, `colima start`, nerdctl, podman), Pants checks or tests (`pants test/check/lint`, `pytest`, `go test`, `make ...test`), the hook checks for room. The command goes ahead if memory isn't tight and fewer than `GATE_MAX_JOBS` (2) heavy jobs are running: busy `pantsd`, Docker builds and runs, test runners. Otherwise the command waits in a first-come, first-served queue and goes ahead as soon as there is room, for up to `GATE_WAIT_S` (25 min). If it is still waiting after that, the session is told to run `claude-gate.sh --wait`, which returns as soon as there is room, and then rerun the command, without asking you. Parallel work takes turns instead of running the Mac out of memory, and no session needs a manual retry. One job may always run unless memory pressure is critical. Light commands (`docker ps`, git, ...) are never held. `GATE=0` and a re-run of `install.sh` remove the hook; `GATE_HEAVY` sets what counts as heavy.

**Emergency.** When the Mac is about to stall (macOS reports critical memory pressure, or swap is past three quarters of RAM and climbing fast under pressure), mac-tidy runs at once, at most every 2 minutes, and goes further than usual: it stops `pantsd` beyond `PANTSD_MAX_EMERGENCY` (2) even mid-check, recently used idle ones first and then the newest busy ones, with everything they started. The checks they were running fail and need a rerun; the notification names the worktrees. Set `EMERGENCY_STOP_BUSY=0` to turn emergency runs off.

Notifications come from a small native `mac-tidy` app (`notifier/main.swift`, built with the Xcode command line tools on first use into `~/Library/Application Support/mac-tidy/`). macOS asks once whether it may send notifications; clicking one opens the report. `./mac-tidy.sh config` shows whether notifications are allowed. If they are turned off in System Settings, mac-tidy logs that and still shows each one through Script Editor, until they are turned back on.

In Claude Code, the `/mac-tidy` skill does all of this on request ("why is my Mac slow", "mac tidy stats").

## Install

```sh
git clone https://github.com/Jaffar17/mac-tidy.git ~/mac-tidy
cd ~/mac-tidy
./install.sh             # first run writes mac-tidy.conf from the example: set WORKTREE_ROOTS, then run again
./mac-tidy.sh dry-run    # what a run would do now, changing nothing
```

`install.sh` loads one launchd agent (`local.mac-tidy`) and links `skill/` to `~/.claude/skills/mac-tidy`. `./install.sh uninstall` reverses it, and `./install.sh status` shows what's installed.

Needs macOS with its `/bin/bash` 3.2, `jq` and the Xcode command line tools (`swiftc`, for notifications); `gh` (logged in) for worktrees; `docker` for containers; `colima` only if you use it.

## Contributing

See [CONTRIBUTING.md](CONTRIBUTING.md). The short version: never trade safety for more freed memory, keep it bash 3.2, and show a `dry-run` in every PR. Run `bash tests/schedule_test.sh` and `bash tests/activity_test.sh` before a PR.

## License

MIT, see LICENSE.
