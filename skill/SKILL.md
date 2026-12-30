---
name: mac-tidy
description: Free memory on this Mac now - kill idle Pants daemons and orphaned Pants clients, remove git worktrees whose PR is merged or closed, and restart Colima at its cap when idle. Use when Jaffar asks to run mac tidy, clean up pants/worktrees/colima, free memory, or says the Mac is slow, swapping or out of memory, and when he types /mac-tidy.
---

# mac-tidy

The job is `~/mac-tidy/mac-tidy.sh`. launchd already runs it hourly from 12:00 to 18:00 (`run`) and every 5 minutes as a low-memory guard (`guard`), so only run it on request.

Worker sessions started by the orchestrate skill run only `dry-run`; `run` and `guard --force` can restart Colima, which workers must not do. Any other session runs them when Jaffar asks.

1. Run `~/mac-tidy/mac-tidy.sh dry-run` and show Jaffar the `done:` and `kept:` lines in short.
2. If he asked to clean up (not just to look), run `~/mac-tidy/mac-tidy.sh run`. For memory only (no worktrees), run `~/mac-tidy/mac-tidy.sh guard --force`.
For "how is it doing" or stats, run `~/mac-tidy/mac-tidy.sh stats` (add a number of days, e.g. `stats 30`) and show the output.

3. Report what it freed and what it kept and why, from its output. The full history is in `~/Library/Logs/mac-tidy.log`.

What it never does, so don't work around it: remove a worktree with uncommitted changes, unpushed commits, an open PR or a live process in it; restart Colima while containers run or a `/tmp/*docker*.lock` is held; touch Docker volumes; kill Claude sessions. Settings (caps, thresholds, worktree roots) are in `~/mac-tidy/mac-tidy.conf`.
