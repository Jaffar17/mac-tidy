# mac-tidy

[![License: MIT](https://img.shields.io/badge/license-MIT-blue.svg)](LICENSE) [![Release](https://img.shields.io/github/v/release/Jaffar17/mac-tidy?include_prereleases)](https://github.com/Jaffar17/mac-tidy/releases) ![Platform: macOS](https://img.shields.io/badge/platform-macOS-lightgrey)

A memory manager for engineers on a Mac, built for agentic engineering: several Claude Code sessions working in parallel, each in its own git worktree, each running its own builds, type checks, tests and containers.

That way of working runs a laptop out of memory fast. Every session starts its own Pants daemon, its own `pytest -n 10`, its own `docker compose up`. A 16 GB Mac can be running 20 GB of build tooling with nobody at the keyboard to notice. macOS reports memory as "free" right up to the point where it freezes, because it counts memory it can swap out as free.

mac-tidy sits underneath your sessions and keeps the Mac working:

- **Sessions take turns.** Before a Claude session starts Docker, Pants checks or tests, mac-tidy checks for room. If there isn't any, the command waits in a queue shared by all sessions and starts on its own when room opens. Nobody has to retry by hand.
- **Leftovers are cleaned up.** Idle Pants daemons, build daemons, idle containers and the worktrees of merged PRs are removed, so finished work stops holding memory.
- **You hear about trouble early.** When memory starts getting tight, you get a notification naming the heaviest things running, well before the Mac stalls.
- **Acting on it is one step.** Everything it recommends comes with the command that closes it: run the ones you pick, copy them, or hand the list to a Claude session to check and close.
- **The Mac doesn't freeze.** If memory is about to run out anyway, mac-tidy stops just enough build work to keep the Mac responsive, and tells you which checks to rerun.

It never touches work in progress unless the Mac is about to stall, and it never quits an app you are using.

**Contents:** [Set up](#set-up) · [Get the most out of it](#get-the-most-out-of-it) · [Everyday use](#everyday-use) · [Update or uninstall](#update-or-uninstall) · How it works: [Claude Code sessions](#working-with-claude-code-sessions), [what it frees](#what-it-frees), [closing what it recommends](#closing-what-it-recommends), [warnings and emergencies](#warnings-and-emergencies), [when it runs](#when-it-runs), [notifications](#notifications)

## Set up

### What you need

- A Mac with macOS's own `/bin/bash`. Any amount of RAM works: mac-tidy reads it from macOS and scales its limits to it.
- `jq`: `brew install jq`.
- The Xcode command line tools, for notifications: `xcode-select --install`.
- Optional:
  - `gh`, logged in (`gh auth login`), for cleaning up worktrees;
  - `docker`, for containers, on any runtime: Docker Desktop, Colima, OrbStack, Rancher Desktop or Podman;
  - Claude Code, for the gate and the `/mac-tidy` skill.

### Where your repos live

macOS doesn't let background jobs read Desktop, Documents or iCloud Drive (`~/Library/Mobile Documents`), and mac-tidy runs in the background. If your repos are in one of those folders, mac-tidy can't see inside them, so it leaves their Pants daemons and worktrees alone, without telling you. Pick one:

- **Keep your repos somewhere else** (recommended), for example `~/code`. Nothing else to do.
- **Give bash Full Disk Access:** System Settings > Privacy & Security > Full Disk Access, click **+**, press ⌘⇧G, type `/bin/bash` and add it. mac-tidy can then read those folders from its next minute. This gives every bash script on the Mac the same access, not just mac-tidy's, so only do it if you're comfortable with that.

### Install in five minutes

1. **Get it and install it:**
   ```sh
   git clone https://github.com/Jaffar17/mac-tidy.git ~/mac-tidy
   cd ~/mac-tidy
   ./install.sh
   ```
   This loads one launchd agent (`local.mac-tidy`, woken every minute) and links the `/mac-tidy` skill into `~/.claude/skills`. If Claude Code is installed, it also asks whether to add the [gate](#the-gate-sessions-wait-for-room). The first run writes your settings to `mac-tidy.conf`.
2. **Allow notifications.** macOS asks the first time mac-tidy notifies; say yes. In System Settings > Notifications > mac-tidy, choose **Alerts** so warnings stay on screen. Check it with `./mac-tidy.sh test-notify`.
3. **See what it would do, changing nothing:**
   ```sh
   ./mac-tidy.sh dry-run
   ```
   It lists what it would stop, what it keeps and why, and what it only flags.
4. **Pick your settings** in `mac-tidy.conf`; the next section has the ones worth changing. Run `./install.sh` again after changing `GATE`; every other setting applies from the next minute.
5. **Check it's running:** `./install.sh status`, then `./mac-tidy.sh stats` later in the day.

Out of the box it is careful. It only stops what restarts by itself: idle build daemons and exited testcontainers. It flags the rest, warns you before memory runs out, and never quits an app or removes a worktree until you turn that on.

## Get the most out of it

Set these in `mac-tidy.conf` to match how you work. `./mac-tidy.sh config` shows every setting and the value in effect.

| If you… | Set | What you get |
|---|---|---|
| run several Claude Code sessions in parallel | `GATE=1`, then `./install.sh` | heavy commands wait their turn instead of all starting at once |
| keep a worktree per branch or per session | `WORKTREE_ROOTS=("$HOME/code")`: the folders that hold your repos ([not in Desktop, Documents or iCloud Drive](#where-your-repos-live) unless you allow it) | worktrees are removed `PR_GRACE_H` (24) hours after their PR is merged or closed; anything with work in it is kept |
| use Docker for tests or local services | `CONTAINER_ACTION=stop` | containers idle for `CONTAINER_IDLE_MIN` (120) minutes are stopped, not just flagged |
| use Colima | `COLIMA_CPU=4` and `COLIMA_MEMORY=6` (GB) | the VM is kept at that size, and restarted when it is idle |
| leave apps open for days | `APP_AUTO_QUIT=1` | apps you haven't used for `APP_QUIT_IDLE_H` (4) hours are quit like ⌘Q; unsaved work makes the app ask first |
| work outside 12:00–18:00 | `RUN_WINDOW="09:00-23:00"`, `RUN_DAYS="Mon-Fri"` | full runs happen in your hours; memory is still watched around the clock |

Keep things it must never touch:
- a process: add its name to `PROTECT_PROCESSES`;
- a container: add its name to `PROTECT_CONTAINERS`, or label it `mac-tidy.keep=true`;
- an app: add it to `APP_NEVER_QUIT`. Browsers, editors, terminals, chat and VPN apps are already there.

Habits that help:
- When the Mac feels slow, run `./mac-tidy.sh close`, or open the report and press **Close all with Claude**. You get what is using memory and the command that closes each item.
- In any Claude session, ask "why is my Mac slow?" or "free some memory". The `/mac-tidy` skill runs it for you.
- Once a week, glance at `./mac-tidy.sh report`: what it freed, and what keeps coming back.

## Everyday use

```sh
./mac-tidy.sh stats            # today: freed memory, what was stopped, what needs you, the Mac now
./mac-tidy.sh stats 7          # last 7 days (or 30)
./mac-tidy.sh close            # what to close now, each with its command; close 1 3 or close all runs them after asking
./mac-tidy.sh report           # HTML dashboard of the last 30 days, opens in your browser
./mac-tidy.sh log 5            # the last 5 runs in detail: done, flagged, kept and why
./mac-tidy.sh run              # a full tidy now
./mac-tidy.sh dry-run          # what a run would do now, changing nothing
./mac-tidy.sh config           # your Mac's RAM and CPUs, and every setting in effect
./mac-tidy.sh version
./claude-gate.sh --jobs        # heavy jobs the gate is counting right now
```

Every run appends one JSON record (1–2 KB) to `~/Library/Logs/mac-tidy/runs.jsonl`, kept for `HISTORY_DAYS` (90). `stats`, `log`, `report` and the daily digest are built from it. `~/Library/Logs/mac-tidy/mac-tidy.log` has the line-by-line log, including the gate's decisions, capped at 1 MB plus one older copy. All in, it stays at a few MB of disk: about 1 MB of history a month on a busy Mac, plus the 2 MB log cap.

## Update or uninstall

```sh
cd ~/mac-tidy && git pull && ./install.sh    # update; your mac-tidy.conf is kept
./install.sh status                          # what is installed
./install.sh uninstall                       # remove the agent, the skill link, the gate and the notifier app
./install.sh uninstall --purge               # ...and the history, logs and settings backup
```

If you say yes to the gate, `install.sh` adds its hook to `~/.claude/settings.json`, leaves your other hooks alone, and keeps the original as `settings.json.mac-tidy.bak`. To change your answer, set `GATE=1` or `GATE=0` in `mac-tidy.conf` and run `./install.sh` again.

Nothing assumes a RAM size. Swap levels, size limits and daemon and job counts are shares of the Mac's RAM, so the same defaults suit 8 GB and 128 GB. The numbers in this README are for 16 GB; `./mac-tidy.sh config` shows yours. Free memory % counts only alongside macOS's own memory pressure, which macOS judges for the machine. Anything you set in `mac-tidy.conf` wins. Tested on an Apple Silicon Mac with 16 GB, on current macOS; tell us in an issue if it misbehaves on yours.

## Working with Claude Code sessions

### The gate: sessions wait for room

The gate is optional. `install.sh` asks whether to add it, and keeps your answer as `GATE=1` or `GATE=0` in `mac-tidy.conf`. It adds a `PreToolUse` hook (`claude-gate.sh`) to `~/.claude/settings.json`. Claude Code runs it before every shell command in every session, including herdr workers and other background sessions.

- **Light commands pass straight away**, in well under a second: `git`, `ls`, `docker ps`, `gh` and the like.
- **Heavy commands check for room:**
  - containers: `docker run`, `build`, `compose up`, `colima start`, nerdctl, podman;
  - builds: Pants, Cargo, Gradle, Maven, Bazel, Buck2, sbt, `swift build`, `dotnet build`, `xcodebuild`, `mix compile`;
  - tests: `pytest`, `go test`, `cargo test`, `make …test`, `yarn`/`pnpm`/`npm test`, `jest`, `vitest`, `rspec`, `rails test`, `rake spec`, `mix test`, `phpunit`, `tox`, `nox`, `ctest`;
  - your own: set `GATE_EXTRA` to a regex of command names, e.g. `GATE_EXTRA='mytool|other-build'`.
- **A heavy command runs straight away** if memory isn't tight and fewer than `GATE_MAX_JOBS` heavy jobs are running (one per 8 GB of RAM, at most a quarter of the CPUs: 2 on a 16 GB Mac). A job is a busy `pantsd`, a Docker build or run, a build (Cargo, Gradle, Maven, Bazel…) or a test runner. One running longer than `GATE_JOB_MAX_MIN` (60), such as a dev server or a `docker compose up` in a terminal, or a test watcher, stops counting, so it can't hold the queue. Each session's tests count once, however many workers they start.
- **Otherwise it waits** in a first-come, first-served queue across all sessions, and starts as soon as there is room. The session shows the command as running a hook while it waits.
- **After `GATE_WAIT_S` (25 min)** the session is told to keep waiting on its own: it runs `claude-gate.sh --wait`, which returns as soon as there is room, then reruns its command. It doesn't stop to ask you.
- **Sessions never deadlock.** One heavy job may always run unless memory pressure is critical.

`claude-gate.sh --jobs` lists the heavy jobs the gate is counting right now. `mac-tidy.sh log` shows each time it held a session and for how long.

### What this looks like in practice

Five sessions each finish a change and start `pants test` within a minute of each other:
- the first two start straight away;
- the other three wait in the queue, in the order they asked;
- as each test run finishes, the next session's command starts by itself.

All five finish, the Mac stays responsive, and you never touch a session.

### The `/mac-tidy` skill

`install.sh` links `skill/` into `~/.claude/skills/mac-tidy`, so any Claude session can run mac-tidy for you. Ask it "why is my Mac slow", "free some memory" or "mac tidy stats".

## What it frees

It measures each process's real memory footprint (compressed memory included, which RSS misses) and watches two signals of use:

- **Which app is in front**, sampled every minute, only while you are at the keyboard.
- **CPU used between checks** for every process and container. Nearly zero for a long time means idle.

| What | Done automatically | Never touched |
|---|---|---|
| `pantsd` | idle ones stopped after `PANTSD_IDLE_MIN`; the longest idle beyond `PANTSD_MAX` running at once (one per 5 GB of RAM: 3 on 16 GB) | any daemon with a check running, a client attached or a request open (except in an emergency, below) |
| Detached build daemons (`DEV_DAEMONS`: Gradle, Kotlin, `dmypy`, Bazel…) | stopped once idle for `DAEMON_IDLE_MIN` and using at least `BG_CLEAN_MIN_MB`; at most `DAEMON_MAX` of each kind | anything with a live parent (an editor's language server, a terminal's dev server); `PROTECT_PROCESSES`; launchd jobs and macOS |
| Other detached processes (a `nohup` job, a local server) | flagged with a `kill` command; stopped only with `BG_ORPHAN_ACTION=stop` | as above |
| Apps (opt in: `APP_AUTO_QUIT=1`) | quit like ⌘Q when unused for `APP_QUIT_IDLE_H` hours, idle and large; an app with unsaved work asks first | anything used in the last `ACTIVE_WINDOW_MIN` minutes; `APP_NEVER_QUIT` (browsers, editors, terminals, chat, VMs, database tools…) |
| Containers (Docker Desktop, Colima, OrbStack, Rancher Desktop, Podman) | flagged when idle (no CPU, network or disk activity) for `CONTAINER_IDLE_MIN`, stopped with `CONTAINER_ACTION=stop`; testcontainers exited a day ago removed (reusable ones and protected ones never); Colima kept at its cap and restarted when idle | protected names, `mac-tidy.keep=true`, dev containers, restart policy always; everything while a `/tmp/*docker*.lock` is held or a build, pull or test is running; volumes and images |
| Git worktrees under `WORKTREE_ROOTS` (off until you set it) | removed once their PR has been merged or closed for `PR_GRACE_H` | uncommitted changes and untracked files, unpushed commits (kept whenever that can't be checked), open PRs, a process working in them, use after the PR closed |
| Heavy apps, VMs and Spotlight | flagged with what to do | nothing is stopped |

Out of the box it only stops what restarts by itself (idle build daemons, exited testcontainers). Removing worktrees, quitting apps and stopping containers are off or only flagged until you turn them on.

Known limits:
- A worktree counts as in use when a process works inside it (a terminal, a build), or when it is open in a running VS Code, Cursor, Windsurf, VSCodium or JetBrains IDE, read from their saved window state. Other editors (Zed, Sublime Text, Xcode) count only through such a process.
- mac-tidy can't read Desktop, Documents or iCloud Drive unless you allow it, so Pants daemons and worktrees there are left alone: see [where your repos live](#where-your-repos-live).

## Closing what it recommends

Some things mac-tidy will not close on its own: apps you are using, busy build daemons, VMs. It recommends them instead, each with the exact command that closes it.

```sh
./mac-tidy.sh close            # fresh list: what to close, how much memory each holds, and its command
./mac-tidy.sh close 1 3        # run those (asks first); close all runs every one
./mac-tidy.sh close --claude   # open a Claude Code session that checks each one and closes what is safe
./mac-tidy.sh close --copy     # copy the list and commands, ready to paste into any Claude session
```

Items with no safe command, such as Claude sessions open in your terminals or Spotlight indexing, are listed separately with what to do.

The numbered list is kept for 10 minutes, so the numbers you pick are the ones you saw. Without a terminal, running commands needs `--yes`. `stats` ends with the same recommendations from the last run.

In the HTML report (a notification click opens it), every recommendation has a **Close with Claude** button, and there is a **Close all with Claude** button above them. Each opens a Claude Code session in your terminal with the recommendation as its first message. The message asks Claude to check that each item is safe to close (no running build or test you need, no unsaved work, no session you are using) and to ask you about anything it is unsure of. `CLAUDE_TERMINAL` picks the terminal:
- `auto` (the default): a new Herdr tab named "mac-tidy: close" in your current space, else iTerm, else Terminal;
- or `herdr`, `iterm`, `terminal`, or `none` (copy the prompt to the clipboard instead).

The session starts in `CLAUDE_CWD` (your home folder). The buttons are `mac-tidy://` links handled by the mac-tidy app. A link carries only the run time and the item number, and the prompt is built from mac-tidy's own records, so no other web page can feed Claude a prompt this way. The report also has a Copy button beside each command and "Copy all commands".

## Warnings and emergencies

**Warning zone.** It starts when any of these is true:
- swap is past half your RAM and still rising under memory pressure;
- swap is climbing fast;
- free memory is at `FLAG_ACTIVE_FREE_PCT` (30%) or less while macOS reports memory pressure.

In the zone, everything heavy is flagged, apps you are using included, with a notification naming the three heaviest. A flag repeats when things get worse, when an item grows by a quarter, or after `FLAG_REPEAT_H` hours. A low-memory run that can free nothing still tells you so.

**Low-memory run.** It cleans up straight away, at any time of day, when either is true:
- free memory is at or below `WATCH_FREE_PCT` (20%) while macOS reports memory pressure;
- swap is over `WATCH_SWAP_GB` (3/8 of your RAM: 6 GB on a 16 GB Mac) and growing while macOS reports memory pressure.

In a load test on a 16 GB Mac, free memory stayed at 33% while 5.6 GB more was held: macOS swapped instead. The swap trigger is the one that fired, about a minute after swap passed 6 GB.

**Emergency.** The Mac is about to stall when either is true:
- macOS reports critical memory pressure;
- swap is past three quarters of RAM and climbing fast under pressure.

Then mac-tidy runs at once, at most every 2 minutes, and stops `pantsd` beyond `PANTSD_MAX_EMERGENCY` (2 on 16 GB), even mid-check. It stops recently used idle daemons first, then the newest busy ones, together with everything they started. The notification names the worktrees whose checks need a rerun. Set `EMERGENCY_STOP_BUSY=0` to turn emergency runs off.

## When it runs

launchd wakes it every minute; your settings decide what that minute does:

- **Every minute:** note which app is in front and record swap; let the gate and the warning zone see the latest numbers.
- **Every `WATCH_EVERY_MIN` (5):** sample CPU and memory; start a low-memory run or a warning if needed.
- **Every `DAEMON_CHECK_EVERY_MIN` (5):** check dev daemons, so the ones parallel sessions start don't pile up between full runs. For `pantsd`: stop one unused `PANTSD_IDLE_MIN` (30) minutes, and keep at most `PANTSD_MAX` (3 on 16 GB). For the other daemons in `DEV_DAEMONS` (Gradle, Kotlin, Bazel, nx, `dmypy`…): stop one idle `DAEMON_IDLE_MIN` (30) minutes, and keep at most `DAEMON_MAX` (3 on 16 GB) of each kind. The limits stop the longest idle first and never one used in the last `PANTSD_CAP_MIN_IDLE` / `DAEMON_CAP_MIN_IDLE` (5) minutes. This is quiet: it is recorded only when it stopped something, and sends no notification. `0` turns it off, leaving these rules to the full runs.
- **Every `RUN_EVERY_MIN` (60) inside `RUN_WINDOW` (12:00–18:00) on `RUN_DAYS`:** a full run, worktrees included.
- **At `DIGEST_AT` (18:05):** one summary notification for the day.

All of these are settings in `mac-tidy.conf` and take effect on the next minute, without a reinstall. Time the Mac spends asleep never counts as idle time.

## Notifications

Notifications come from a small native `mac-tidy` app (`notifier/main.swift`), built with the Xcode command line tools on first use into `~/Library/Application Support/mac-tidy/`. macOS asks once whether it may send them. In System Settings > Notifications > mac-tidy, choose Alerts so they stay on screen until dismissed. Clicking one opens the report.

```sh
./mac-tidy.sh config        # includes whether notifications are allowed, and how they show
./mac-tidy.sh test-notify   # send one now
```

If notifications are turned off, mac-tidy logs that and still shows each one through Script Editor until they are turned back on.

## Contributing

Contributions are welcome. Known gaps are [open issues](https://github.com/Jaffar17/mac-tidy/issues), labelled by priority; `good first issue` ones are a good start. Comment on one to pick it up.

See [CONTRIBUTING.md](CONTRIBUTING.md). The short version:

- Never trade safety for more freed memory.
- Every code change comes with a short [design doc](docs/design/).
- AI tools are welcome (mac-tidy was built with them); declare what you used in the PR, and own the outcome and impact of your change.
- Keep it bash 3.2, run `bash tests/schedule_test.sh`, `bash tests/activity_test.sh` and `bash tests/safety_test.sh`, and show a `dry-run` before and after if it changes what gets stopped or removed.

Please follow the [code of conduct](CODE_OF_CONDUCT.md), and report security problems privately ([SECURITY.md](SECURITY.md)). Changes are listed in [CHANGELOG.md](CHANGELOG.md).

## Maintainer

mac-tidy was created and is maintained by Jaffar Abbas ([@Jaffar17](https://github.com/Jaffar17)), who owns the project, reviews and merges changes, and decides its direction.

## License

MIT, see [LICENSE](LICENSE).
