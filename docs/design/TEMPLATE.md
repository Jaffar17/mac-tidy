# Title of the change

- **Issue:** #N
- **Author:** @you
- **Status:** proposed | accepted | done | dropped
- **AI use:** none, or which tools and for what (for example "drafted with an AI assistant, reviewed and edited by me")

## Problem

What goes wrong today, for whom, and how you know. Link the issue, logs or `stats` output.

## Proposal

What mac-tidy will do differently. Name the files and functions you expect to change, any new setting (with its default), and what users see (log lines, flags, notifications, commands).

## Safety

Go through the ground rules in [CONTRIBUTING.md](../../CONTRIBUTING.md#ground-rules) and say which ones this touches.

- What could it stop, quit, remove or block that it shouldn't? How is that prevented?
- What happens when a check can't be made (a command fails or times out)? It must skip, not assume.
- Does `dry-run` show it, and does the log say why something was kept?

## Any Mac

mac-tidy must work on any Mac without tuning. Does this need a size or count? Scale it from RAM or CPUs (see `scaled` in `lib/core.sh`) rather than fixing a number.

## Alternatives

Other ways you considered, and why not.

## Testing

Which tests you'll add (`tests/activity_test.sh` for what gets picked, `tests/safety_test.sh` for anything that could lose work or block sessions), and the `dry-run` you'll show before and after.

## Open questions

Anything you'd like the maintainer to decide.
