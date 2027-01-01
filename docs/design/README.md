# Design docs

Every change to how mac-tidy behaves starts with a short design doc here, agreed on its issue before the code is reviewed. It keeps the reasoning in one place, and lets the safety questions be answered before anything can stop or remove the wrong thing.

- Copy [TEMPLATE.md](TEMPLATE.md) to `docs/design/<issue number>-<short-name>.md`, for example `19-gate-priority.md`.
- Keep it short: a page is usually enough. Plain words over polish.
- Open it as a draft PR (or add it to your PR as the first commit) and link it from the issue. Code can follow in the same PR once the doc is agreed.
- Not needed for typo fixes, docs-only changes, or test-only changes.
