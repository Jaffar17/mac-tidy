# Changelog

Notable changes to mac-tidy. The format follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and versions follow [Semantic Versioning](https://semver.org/) (while below 1.0, a minor version may change behaviour).

## Unreleased

### Added
- Contributor files: code of conduct, security policy, issue and pull request templates, design-doc template in `docs/design/`, and an AI-use policy in CONTRIBUTING.md.

### Changed
- README set-up: a "Where your repos live" step explains that background jobs can't read Desktop, Documents or iCloud Drive, with the two ways around it.

## 0.1.0 - 2027-01-01

First public beta.

### Added
- The Claude Code gate (optional): heavy commands wait in one queue shared by all sessions, and start on their own when there is room.
- Cleanup of idle Pants and build daemons, idle containers, stale testcontainers and the worktrees of merged PRs. Anything with work in it is kept.
- Warnings that name the heaviest things running, well before the Mac freezes, and an emergency mode that stops build work when it is about to.
- Recommendations with the command that closes each one, `mac-tidy.sh close`, and "Close with Claude" in the report.
- Limits that scale with the Mac's RAM and CPUs, shown in `mac-tidy.sh config`.

Tested on a 16 GB Apple Silicon Mac on current macOS; 8 GB and larger Macs were checked only in simulation.
