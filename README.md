# mac-tidy

Keeps a Mac from running out of memory. It stops idle Pants daemons, removes git worktrees whose PR is done, and keeps the Colima VM capped and fresh.

## When it runs

| Trigger | What |
|---|---|
| `local.mac-tidy` (launchd) | full `run` on the hour, 12:00 to 18:00 |
| `local.mac-tidy-guard` (launchd) | every 5 min; acts only when free memory (`kern.memorystatus_level`) is 20% or below, or pressure is critical; memory steps only, 15 min cooldown |
| `/mac-tidy` in Claude Code | any session runs `dry-run`, `run` or `guard --force` on request |

## What it does

- **Pants:** stops `pantsd` idle for 30+ min (10 when memory is low), or whose worktree is gone. Also stops orphaned Pants clients older than 2 h, which hold `~/.cache/pants/lmdb_store` and hang new runs. A daemon with child processes, a live client or an open request is left alone.
- **Worktrees** under `WORKTREE_ROOTS`: removes those whose PR (`gh pr list --author @me`) has been merged or closed for 24 h or more, and detached checkouts idle 2+ days. Deletes the branch only when its PR merged. Keeps any worktree that has:
  - uncommitted changes
  - an open PR
  - commits that never landed (patch-id checked, so rebase merges count as landed)
  - a live process working in it
  - ignored files that aren't build output and differ from the main checkout

  Removes nothing in a repo where `gh` or `lsof` fails.
- **Colima:** capped at `COLIMA_CPU` / `COLIMA_MEMORY`. Restarts only when idle (no containers, no `/tmp/*docker*.lock`, no Docker or test clients running) and when one of these holds:
  - the cap differs
  - less than 25% of the VM's memory is free
  - it has been up more than 24 h
  - Docker has stayed silent across two checks

  Removes stale testcontainers and never touches volumes. Otherwise drops the VM's page cache.

## Install

```sh
git clone https://github.com/Jaffar17/mac-tidy.git ~/mac-tidy
cd ~/mac-tidy
./install.sh            # writes mac-tidy.conf from the example on first run; edit it, then run again
./install.sh status
./mac-tidy.sh dry-run   # see what a run would do
```

`install.sh` renders `launchd/*.plist` into `~/Library/LaunchAgents`, loads them, and links `skill/` to `~/.claude/skills/mac-tidy`. `./install.sh uninstall` reverses it.

`./mac-tidy.sh stats [days]` sums up what it did (default: last 7 days) and shows the Mac's state now: free memory, pantsd, worktrees, Colima, whether the agents are loaded. Log: `~/Library/Logs/mac-tidy.log`. A macOS notification appears whenever a run freed something.

Needs: macOS `/bin/bash` 3.2, `jq`, `gh` (logged in), `colima` and `docker` for the Colima step.

## Contributing

See [CONTRIBUTING.md](CONTRIBUTING.md). The short version: never trade safety for more freed memory, keep it bash 3.2, and show a `dry-run` in every PR.
