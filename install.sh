#!/bin/bash
# Installs mac-tidy on this Mac.
#   ./install.sh            load the launchd agents and link the Claude Code skill (safe to re-run)
#   ./install.sh uninstall  unload the agent, unlink the skill, remove the gate and the notifier app (--purge: history and logs too)
#   ./install.sh status     show what is installed
set -euo pipefail

REPO=$(cd "$(dirname "$0")" && pwd)
AGENTS=$HOME/Library/LaunchAgents
SKILL=$HOME/.claude/skills/mac-tidy
DOMAIN=gui/$(id -u)
RETIRED="local.mac-tidy-guard"
CLAUDE_SETTINGS=$HOME/.claude/settings.json

# The Claude Code gate: a PreToolUse hook on Bash. Any earlier mac-tidy gate entry is replaced, nothing else touched.
claude_gate() { # claude_gate add|remove
  [ -f "$CLAUDE_SETTINGS" ] || { [ "$1" = add ] && echo '{}' >"$CLAUDE_SETTINGS" || return 0; }
  [ "$1" = remove ] && ! grep -q 'claude-gate.sh' "$CLAUDE_SETTINGS" && return 0
  local hook="bash \"$REPO/claude-gate.sh\"" tmp; tmp=$(mktemp)
  jq --arg cmd "$hook" --arg mode "$1" '
    .hooks.PreToolUse = ([(.hooks.PreToolUse // [])[] | .hooks |= map(select((.command // "") | contains("claude-gate.sh") | not)) | select(.hooks | length > 0)]
      + (if $mode == "add" then [{matcher: "Bash", hooks: [{type: "command", command: $cmd, timeout: 1800}]}] else [] end))
    | if (.hooks.PreToolUse | length) == 0 then del(.hooks.PreToolUse) else . end' "$CLAUDE_SETTINGS" >"$tmp" &&
    { [ -e "$CLAUDE_SETTINGS.mac-tidy.bak" ] || cp -p "$CLAUDE_SETTINGS" "$CLAUDE_SETTINGS.mac-tidy.bak"; } &&
    cat "$tmp" >"$CLAUDE_SETTINGS" && rm -f "$tmp" || { rm -f "$tmp"; echo "error: could not update $CLAUDE_SETTINGS" >&2; return 1; }
  [ "$1" = add ] && echo "Claude Code gate on (sessions wait for memory before containers, builds and tests)" || echo "Claude Code gate off"
}

install() {
  command -v jq >/dev/null || { echo "error: mac-tidy needs jq (brew install jq)" >&2; exit 1; }
  [ -f "$REPO/mac-tidy.conf" ] || { cp "$REPO/mac-tidy.conf.example" "$REPO/mac-tidy.conf"; echo "wrote mac-tidy.conf from the example; review it, and set WORKTREE_ROOTS to clean up worktrees"; }
  mkdir -p "$AGENTS" "$(dirname "$SKILL")" "$HOME/Library/Logs/mac-tidy"
  local tpl label dst body
  # Agents from earlier versions.
  for label in $RETIRED; do
    launchctl bootout "$DOMAIN/$label" 2>/dev/null && echo "unloaded old $label"
    rm -f "$AGENTS/$label.plist"
  done
  launchctl bootout "$DOMAIN/local.mac-tidy" 2>/dev/null || true
  # The first version's logs, now that nothing writes to them.
  local old new
  for old in mac-tidy.log mac-tidy.launchd.log; do
    new="$HOME/Library/Logs/mac-tidy/${old#mac-tidy.}"; [ "$old" = mac-tidy.log ] && new="$HOME/Library/Logs/mac-tidy/mac-tidy.log"
    [ -f "$HOME/Library/Logs/$old" ] || continue
    { cat "$HOME/Library/Logs/$old"; cat "$new" 2>/dev/null; } >"$new.tmp" && mv "$new.tmp" "$new" && rm -f "$HOME/Library/Logs/$old"
  done
  for tpl in "$REPO"/launchd/*.plist; do
    label=$(basename "$tpl" .plist); dst=$AGENTS/$label.plist
    body=$(sed "s|@REPO@|$REPO|g; s|@HOME@|$HOME|g" "$tpl")
    if [ "$body" != "$(cat "$dst" 2>/dev/null)" ]; then
      printf '%s\n' "$body" >"$dst"
      launchctl bootout "$DOMAIN/$label" 2>/dev/null || true
      echo "wrote ${dst#"$HOME"/}"
    fi
    launchctl print "$DOMAIN/$label" >/dev/null 2>&1 && continue
    { launchctl bootstrap "$DOMAIN" "$dst" 2>/dev/null || { sleep 1; launchctl bootstrap "$DOMAIN" "$dst"; }; } &&
      echo "loaded $label" || echo "could not load $label; run ./install.sh again" >&2
  done
  if [ "$(readlink "$SKILL" 2>/dev/null)" != "$REPO/skill" ]; then
    [ -e "$SKILL" ] || [ -L "$SKILL" ] && { echo "error: $SKILL exists and is not this repo's skill; move it first" >&2; exit 1; }
    ln -s "$REPO/skill" "$SKILL"; echo "linked ${SKILL#"$HOME"/}"
  fi
  # The gate edits ~/.claude/settings.json, so it is opt-in: ask once and keep the answer in mac-tidy.conf.
  local conf=${MAC_TIDY_CONF:-$REPO/mac-tidy.conf} ans=""
  if ! grep -qE '^GATE=' "$conf" 2>/dev/null && grep -q 'claude-gate.sh' "$HOME/.claude/settings.json" 2>/dev/null; then
    echo "GATE=1" >>"$conf"; echo "kept the Claude Code gate you already had (GATE=1 in mac-tidy.conf)"
  elif ! grep -qE '^GATE=' "$conf" 2>/dev/null && command -v claude >/dev/null && [ -t 0 ]; then
    printf '%s\n%s [y/N] ' "Add the Claude Code gate? Before heavy commands (Docker, builds, tests), your Claude Code sessions wait until there is memory." \
      "It adds a hook to ~/.claude/settings.json (backed up first)."
    read -r ans || ans=""
    case $ans in [yY]*) echo "GATE=1" >>"$conf" ;; *) echo "GATE=0" >>"$conf" ;; esac
  fi
  local gate; gate=$(set +eu; . "$REPO/lib/core.sh" >/dev/null 2>&1; echo "${GATE:-0}")
  if [ "$gate" = 0 ]; then claude_gate remove; else claude_gate add; fi
  [ "$(git -C "$REPO" rev-parse --git-common-dir 2>/dev/null)" = "$(git -C "$REPO" rev-parse --git-dir 2>/dev/null)" ] ||
    echo "note: installed from a git worktree ($REPO); re-run install.sh from the main checkout once it is merged"
}

uninstall() {
  local tpl label
  for tpl in "$REPO"/launchd/*.plist; do
    label=$(basename "$tpl" .plist)
    launchctl bootout "$DOMAIN/$label" 2>/dev/null && echo "unloaded $label" || true
    rm -f "$AGENTS/$label.plist"
  done
  [ "$(readlink "$SKILL" 2>/dev/null)" = "$REPO/skill" ] && rm "$SKILL" && echo "unlinked ${SKILL#"$HOME"/}"
  claude_gate remove
  # The notifier app also handles mac-tidy:// links; unregister it so they go nowhere.
  local app="$HOME/Library/Application Support/mac-tidy"
  if [ -d "$app/mac-tidy.app" ]; then
    /System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -u "$app/mac-tidy.app" 2>/dev/null || true
    rm -rf "$app"; echo "removed the mac-tidy notifier app"
  fi
  if [ "${1:-}" = --purge ]; then
    rm -rf "${MAC_TIDY_STATE:-$HOME/.local/state/mac-tidy}" "${MAC_TIDY_LOGDIR:-$HOME/Library/Logs/mac-tidy}" "$CLAUDE_SETTINGS.mac-tidy.bak"
    echo "removed mac-tidy's state, logs and the settings backup"
  else
    echo "kept history and logs (~/.local/state/mac-tidy, ~/Library/Logs/mac-tidy); uninstall --purge removes them"
  fi
  return 0
}

status() {
  local tpl label
  for tpl in "$REPO"/launchd/*.plist; do
    label=$(basename "$tpl" .plist)
    launchctl print "$DOMAIN/$label" >/dev/null 2>&1 && echo "loaded      $label" || echo "not loaded  $label"
  done
  [ "$(readlink "$SKILL" 2>/dev/null)" = "$REPO/skill" ] && echo "linked      skill" || echo "not linked  skill"
  [ -f "$REPO/mac-tidy.conf" ] && echo "config      mac-tidy.conf" || echo "config      missing (defaults)"
}

case "${1:-install}" in
  install) install ;;
  uninstall) uninstall "${2:-}" ;;
  status) status ;;
  *) sed -n '2,5p' "$0" | sed 's/^# \{0,1\}//'; exit 1 ;;
esac
