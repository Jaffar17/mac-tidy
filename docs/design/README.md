# Design docs

Every code change to mac-tidy comes with a short design doc here. It keeps the reasoning in one place, and gets the safety questions answered before anything can stop or remove the wrong thing. The doc is discussed on the PR and linked from the issue.

- Copy [TEMPLATE.md](TEMPLATE.md) to `docs/design/<issue number>-<short-name>.md`, for example `19-gate-priority.md`.
- Keep it short: a page is usually enough, a few lines per heading for a small fix. Plain words over polish.
- Make it the first commit of your PR. For issues labelled `needs design doc`, or anything that adds a setting or changes what gets stopped, quit, removed or blocked, open the PR as a draft with only the doc and add code once it's agreed. Otherwise the doc and the code can come together.
- Not needed for typo fixes, docs-only or test-only changes.
