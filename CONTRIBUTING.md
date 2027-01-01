# Contributing to mac-tidy

Thanks for helping. mac-tidy stops processes, quits apps, stops containers, deletes worktrees and restarts a VM without anyone watching, so its main rule is to keep things. A change that frees more memory but could lose someone's work will not be merged.

## Ground rules

Every change must keep these guarantees. A PR that loosens one of them needs a clear reason in its description.

- **Worktrees:** never remove one that has any of these:
  - uncommitted or untracked changes
  - an open PR
  - commits that exist nowhere else
  - a live process working in it
  - ignored files that are not build output and differ from the main checkout
- **Pants:** never stop a `pantsd` that has children, a live client, or an open request, including under the `PANTSD_MAX` limit. The one exception is an emergency (critical memory pressure, or swap past three quarters of RAM and climbing fast under pressure): then `pantsd` beyond `PANTSD_MAX_EMERGENCY` are stopped with what they started, and the notification names the worktrees to rerun. `EMERGENCY_STOP_BUSY=0` turns this off.
- **Processes:** never stop anything with a live parent or a terminal, anything on the protect list, or a launchd job. Only build daemons that restart on demand are stopped by default; other detached processes are flagged.
- **Apps:** never quit an app used in the last `ACTIVE_WINDOW_MIN`, one on `APP_NEVER_QUIT`, or one that is still busy. Quit the way ⌘Q does, never with a signal.
- **Claude Code gate:** it only ever delays or declines a command; it never stops one. Light commands must pass in well under a second, and one heavy job must always be allowed unless memory pressure is critical, so sessions can never all wait on each other.
- **Containers:** never stop a protected one (name list, `mac-tidy.keep=true`, dev containers, restart-always), any while a Docker test lock is held, or any on a daemon not known to be local. Never touch volumes or images.
- **Unknown means in use:** a process, app or container that hasn't been sampled long enough, or whose activity couldn't be read, counts as active. Time asleep never counts as idle.
- **Colima:** never restart it while containers run, a `/tmp/*docker*.lock` is held, or a build, pull or test is running.
- **Failures:** when a check cannot be made (`gh`, `lsof`, `git` or `docker` fails or times out), skip the action and record why. Never assume it is safe.
- **Visibility:** every action goes through `act`, so `dry-run` shows it and the log records it. Every skip goes into `KEPT` with a reason.

## Code style

- **Shell:** the code must run on macOS's `/bin/bash` 3.2. That means no associative arrays, no `mapfile`, no `${var,,}`. Expand empty arrays as `"${a[@]+"${a[@]}"}"`.
- **Dependencies:** don't add any beyond what the README lists (`jq`, `gh`, `colima`, `docker`, plus what macOS ships). Use `perl` for timeouts; `timeout` is not on macOS.
- **Quoting:** quote every path. Folder names with spaces are normal.
- **Settings:** new ones get a default in `lib/core.sh`, a line in `mac-tidy.conf.example` if users are likely to change them, and a place in `config`'s list in `mac-tidy.sh`. Safe defaults for strangers: anything new that stops or quits starts as flag-only.
- **Layout:** `mac-tidy.sh` is the entry point; each area lives in `lib/` (`schedule`, `activity`, `processes`, `containers`, `worktrees`, `report`).
- **Comments:** keep them short and only where the code can't speak for itself. The reasoning behind a change goes in the PR.

## Testing a change

Run these before opening a PR, and paste what you ran into the PR description:

```sh
for f in mac-tidy.sh install.sh claude-gate.sh lib/*.sh tests/*.sh; do bash -n "$f"; done
shellcheck -s bash mac-tidy.sh install.sh claude-gate.sh lib/*.sh   # if you have it
bash tests/schedule_test.sh
bash tests/activity_test.sh
bash tests/safety_test.sh
./mac-tidy.sh dry-run                       # read every "done:", "flagged:" and "kept:" line
./mac-tidy.sh watch --force --dry-run       # low-memory path
./mac-tidy.sh stats; ./mac-tidy.sh config
plutil -lint launchd/*.plist                 # if you changed the agent
```

Logic that picks what to stop gets a fixture case in `tests/activity_test.sh`; anything that could lose work or block sessions (worktrees, containers, locks, the gate queue) gets one in `tests/safety_test.sh`.

`dry-run` changes nothing and works on a copy of mac-tidy's state, so it is safe to run on your real machine. For anything beyond that, point `MAC_TIDY_STATE`, `MAC_TIDY_LOGDIR` and `MAC_TIDY_CONF` at a scratch folder; `MAC_TIDY_NOW` pins the clock. If your change affects what gets removed or killed, show a `dry-run` before and after. To test a real run, use a throwaway repo and worktrees under a temporary `WORKTREE_ROOTS`, not your own work.

## Opening a pull request

1. Fork the repo, or create a branch if you have access. Never push to `main` directly.
2. Keep each PR to one change, in small commits with plain messages ("Skip worktrees with locked index").
3. In the description, say what changed, why, and how you tested it. Note any effect on the ground rules above.
4. Update the README if behaviour, settings or commands change. Update `skill/SKILL.md` if Claude Code should use it differently.

## Reporting a problem

Open an issue with:

- what happened and what you expected
- the output of `./mac-tidy.sh stats` and `./mac-tidy.sh log 3`
- the relevant lines from `~/Library/Logs/mac-tidy/mac-tidy.log` and `~/Library/Logs/mac-tidy/launchd.log`
- your macOS version, and which Docker runtime you use

Remove folder names, branch names or anything private from the log lines before posting.

If mac-tidy removed or killed something it should have kept, say so in the title. Those issues come first.
