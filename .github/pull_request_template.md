## What and why

<!-- What changed, and the problem it solves. Link the issue: "Closes #N". -->

## Design doc

<!-- Link to docs/design/<issue>-<name>.md, or say why none is needed (typo, docs only, tests only). -->

## AI use

<!-- AI tools are welcome; just declare them. Tick one of the first two and fill it in. -->

- [ ] No AI tools were used
- [ ] AI tools were used: <!-- which tools, and for what: design doc, code, tests, docs -->

Required either way:

- [ ] I have read and understand every line of this change, and I can explain it in review

## Safety

<!-- Which ground rules in CONTRIBUTING.md does this touch, if any? What could it stop, quit, remove or block? -->

## Testing

<!-- Paste what you ran and the relevant output. -->

- [ ] `bash -n` on every changed script
- [ ] `bash tests/schedule_test.sh`, `bash tests/activity_test.sh`, `bash tests/safety_test.sh`
- [ ] `./mac-tidy.sh dry-run` before and after, if it changes what gets stopped or removed
- [ ] README, `mac-tidy.conf.example` and `skill/SKILL.md` updated if behaviour, settings or commands changed
- [ ] A line under "Unreleased" in CHANGELOG.md
