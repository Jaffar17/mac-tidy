# Security policy

mac-tidy runs in the background on your Mac, stops processes, quits apps, removes worktrees and containers, edits `~/.claude/settings.json` when you turn on the gate, and answers `mac-tidy://` links. A flaw in any of that matters, so please report it privately.

## Supported versions

| Version | Supported |
|---|---|
| 0.1.x (latest) | yes |
| older | no, update first |

## Reporting a vulnerability

Use GitHub's private reporting: the repo's **Security** tab, then **Report a vulnerability** ([direct link](https://github.com/Jaffar17/mac-tidy/security/advisories/new)). Please don't open a public issue.

Include what you found, how to reproduce it, the macOS version and the mac-tidy version (`./mac-tidy.sh version`). You'll usually get a reply within a week. Once a fix is out, the advisory is published with credit to you, unless you'd rather not be named.

## What counts

For example:

- a web page, file or other program making mac-tidy run a command, or open a Claude Code session with text it chose (the `mac-tidy://` links are meant to need the report's token);
- mac-tidy removing, stopping or killing something outside its rules in a way someone else can trigger;
- the gate hook being used to run, change or block commands in a way it shouldn't;
- secrets, tokens or private paths leaking into logs, the report or notifications beyond what the README describes.

mac-tidy removing something it should have kept, with nobody else involved, is a normal bug: open an issue and start the title with **[kept wrong]** (see [CONTRIBUTING.md](CONTRIBUTING.md#reporting-a-problem)).
