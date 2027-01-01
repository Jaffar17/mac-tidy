---
name: mac-tidy
description: Memory manager for this Mac. Shows what is using memory and frees it - idle background processes and dev daemons (pantsd, Gradle...), apps not used for hours, idle Docker containers on any runtime (Docker Desktop, Colima, OrbStack, Rancher, Podman), finished git worktrees - and flags heavy apps you are using. Use when the user asks to run mac tidy, free memory, clean up processes/containers/worktrees, asks why the Mac is slow, swapping or out of memory, or asks for mac-tidy stats, logs or its report, and when they type /mac-tidy.
---

# mac-tidy

The script is `mac-tidy.sh` in the repo this skill links into:

```sh
MT="$(dirname "$(readlink ~/.claude/skills/mac-tidy)")/mac-tidy.sh"
```

launchd already runs it on its schedule (`"$MT" config` shows it), so only act on request.

| The user wants | Run |
|---|---|
| to see what would be freed | `"$MT" dry-run` and summarise the `done:`, `flagged:` and `kept:` lines |
| to free memory now | `"$MT" run`, or `"$MT" watch --force` for memory only (no worktrees) |
| stats or "is it working" | `"$MT" stats` (today), `"$MT" stats 7`, `"$MT" stats 30` |
| what happened in recent runs | `"$MT" log 5` |
| a visual report | `"$MT" report` (opens an HTML dashboard in the browser) |
| to change when it runs or its limits | edit `mac-tidy.conf` beside the script; `"$MT" config` shows the values in effect |

Report what it freed, what it flagged with the suggested command, and what it kept and why. For flagged items, offer to run the suggested command only if the user asks; never close their apps or sessions yourself.

Worker sessions started by an orchestrator run only `dry-run`, `stats` and `log`: `run` and `watch` can stop containers and restart Colima.

What it never does, so don't work around it: stop anything used in the last `ACTIVE_WINDOW_MIN` minutes, anything started in a terminal, protected programs or containers, or any container while a `/tmp/*docker*.lock` is held; remove a worktree with uncommitted changes, unpushed commits, an open PR or a live process in it; touch Docker volumes or images.

## When the gate holds a command

mac-tidy's Claude Code gate (`claude-gate.sh`, a `PreToolUse` hook) makes heavy commands (containers, builds, tests) wait in a queue shared by all sessions until the Mac has room. If a command comes back with "mac-tidy: this needs memory the Mac does not have yet", do not stop or ask the user and do not work around it:

```sh
bash "$(dirname "$(readlink ~/.claude/skills/mac-tidy)")/claude-gate.sh" --wait   # returns as soon as there is room
```

Run it with the Bash tool's longest timeout (600000 ms): it can wait up to 9 minutes, longer than the default 2. Then rerun the same command; repeat if it says there is still no room. `claude-gate.sh --jobs` lists the jobs it is waiting on.

## Recommendations to close

`$MT close` lists what is worth closing now, each with the command that closes it. When the user asks you to free memory or close things, show them this list. Run items with `$MT close <n>... --yes` only for ones the user agreed to, or ones you checked are safe: not a running build or test they need, not unsaved work, not a session they are using.
