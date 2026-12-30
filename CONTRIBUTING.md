# Contributing to mac-tidy

Thanks for helping. mac-tidy kills processes, deletes worktrees and restarts a VM without anyone watching, so its main rule is to keep things. A change that frees more memory but could lose someone's work will not be merged.

## Ground rules

Every change must keep these guarantees. A PR that loosens one of them needs a clear reason in its description.

- **Worktrees:** never remove one that has any of these:
  - uncommitted or untracked changes
  - an open PR
  - commits that exist nowhere else
  - a live process working in it
  - ignored files that are not build output and differ from the main checkout
- **Pants:** never stop a `pantsd` that has children, a live client, or an open request.
- **Colima:** never restart it while containers run, a `/tmp/*docker*.lock` is held, or Docker and test clients are running. Never touch Docker volumes.
- **Failures:** when a check cannot be made (`gh`, `lsof`, `git` or `docker` fails or times out), skip the action and record why. Never assume it is safe.
- **Visibility:** every action goes through `act`, so `dry-run` shows it and the log records it. Every skip goes into `KEPT` with a reason.

## Code style

- **Shell:** the code must run on macOS's `/bin/bash` 3.2. That means no associative arrays, no `mapfile`, no `${var,,}`. Expand empty arrays as `"${a[@]+"${a[@]}"}"`.
- **Dependencies:** don't add any beyond what the README lists (`jq`, `gh`, `colima`, `docker`, plus what macOS ships). Use `perl` for timeouts; `timeout` is not on macOS.
- **Quoting:** quote every path. Folder names with spaces are normal.
- **Settings:** new ones get a default at the top of `mac-tidy.sh` and a line in `mac-tidy.conf.example` if users are likely to change them.
- **Comments:** keep them short and only where the code can't speak for itself. The reasoning behind a change goes in the PR.

## Testing a change

Run these before opening a PR, and paste what you ran into the PR description:

```sh
bash -n mac-tidy.sh install.sh
shellcheck -s bash mac-tidy.sh install.sh   # if you have it
./mac-tidy.sh dry-run                       # read every "done:" and "kept:" line
./mac-tidy.sh guard --force --dry-run       # memory-only path
./mac-tidy.sh stats
plutil -lint launchd/*.plist                 # if you changed the agents
```

`dry-run` changes nothing, so it is safe to run on your real machine. If your change affects what gets removed or killed, show a `dry-run` before and after. To test a real run, use a throwaway repo and worktrees under a temporary `WORKTREE_ROOTS`, not your own work.

## Opening a pull request

1. Fork the repo, or create a branch if you have access. Never push to `main` directly.
2. Keep each PR to one change, in small commits with plain messages ("Skip worktrees with locked index").
3. In the description, say what changed, why, and how you tested it. Note any effect on the ground rules above.
4. Update the README if behaviour, settings or commands change. Update `skill/SKILL.md` if Claude Code should use it differently.

## Reporting a problem

Open an issue with:

- what happened and what you expected
- the output of `./mac-tidy.sh stats`
- the relevant lines from `~/Library/Logs/mac-tidy.log` and `~/Library/Logs/mac-tidy.launchd.log`
- your macOS version and the output of `colima version`

Remove folder names, branch names or anything private from the log lines before posting.

If mac-tidy removed or killed something it should have kept, say so in the title. Those issues come first.
