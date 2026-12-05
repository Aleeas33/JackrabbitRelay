#!/usr/bin/env bash
#
# install-guardrails.sh: keep Claude Code away from Jackrabbit Relay's secrets.
#
# Two layers:
#   1. Unix permissions. Relay's Config directory becomes readable only by the
#      user that already owns it (the user Relay runs as). Exchange keys and
#      Identity.cfg live there. This is the real boundary.
#   2. Claude Code managed settings in /etc/claude-code, owned by root. They deny
#      Claude's file tools on the Config directory, block sudo and su, ask before
#      service, cron, kill and push commands, and switch off bypass mode. The
#      Claude user cannot edit this file.
#
# Usage, as root, from this directory:
#   ./install-guardrails.sh --check     report only, change nothing
#   ./install-guardrails.sh             apply
#
# Settings, all optional:
#   RELAY_HOME   Relay install directory    default /home/JackrabbitRelay2
#   CLAUDE_USER  user that runs Claude Code default claude
#   RELAY_OWNER  set to change the owner of Config. Leave unset to keep the
#                current owner, which is what Relay already runs as.

set -euo pipefail

RELAY_HOME="${RELAY_HOME:-/home/JackrabbitRelay2}"
CLAUDE_USER="${CLAUDE_USER:-claude}"
RELAY_OWNER="${RELAY_OWNER:-}"
SETTINGS_DIR=/etc/claude-code
SETTINGS_FILE="$SETTINGS_DIR/managed-settings.json"
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SOURCE_SETTINGS="$HERE/managed-settings.json"
CFG="$RELAY_HOME/Config"
CHECK=0
FAIL=0

[[ "${1:-}" == "--check" ]] && CHECK=1

say()  { printf '%s\n' "$*"; }
ok()   { printf '  ok    %s\n' "$*"; }
bad()  { printf '  FAIL  %s\n' "$*"; FAIL=1; }
stop() { printf 'Stopped: %s\n' "$*" >&2; exit 1; }

[[ "$(id -u)" -eq 0 ]] || stop "run as root"
[[ "$RELAY_HOME" == /* ]] || stop "RELAY_HOME must be an absolute path"
[[ -d "$CFG" ]] || stop "no Relay config directory at $CFG"
id "$CLAUDE_USER" >/dev/null 2>&1 || stop "user $CLAUDE_USER does not exist"
[[ -f "$SOURCE_SETTINGS" ]] || stop "managed-settings.json not found beside this script"

owner="$(stat -c %U "$CFG")"
[[ -n "$RELAY_OWNER" ]] && { id "$RELAY_OWNER" >/dev/null 2>&1 || stop "user $RELAY_OWNER does not exist"; owner="$RELAY_OWNER"; }
[[ "$owner" != "$CLAUDE_USER" ]] || stop "$CFG would be owned by $CLAUDE_USER; set RELAY_OWNER to the user Relay runs as"

# The settings file names Relay's default path. Point it at RELAY_HOME.
settings="$(sed "s#//home/JackrabbitRelay2/#/${RELAY_HOME}/#g" "$SOURCE_SETTINGS")"
if command -v python3 >/dev/null 2>&1; then
  printf '%s' "$settings" | python3 -c 'import json,sys; json.load(sys.stdin)' || stop "managed-settings.json is not valid JSON"
fi

if [[ "$CHECK" -eq 0 ]]; then
  say "Locking $CFG to $owner"
  [[ -n "$RELAY_OWNER" ]] && chown -R "$RELAY_OWNER": "$CFG"
  chmod 700 "$CFG"
  find "$CFG" -type f -exec chmod 600 {} +

  say "Installing $SETTINGS_FILE"
  install -d -m 0755 -o root -g root "$SETTINGS_DIR"
  printf '%s\n' "$settings" > "$SETTINGS_FILE.new"
  chown root:root "$SETTINGS_FILE.new"
  chmod 0644 "$SETTINGS_FILE.new"
  mv -f "$SETTINGS_FILE.new" "$SETTINGS_FILE"
fi

say "Checking"
mode="$(stat -c %a "$CFG")"
[[ "$mode" == 700 ]] && ok "$CFG is mode 700" || bad "$CFG is mode $mode, expected 700"

loose="$(find "$CFG" -type f -perm /077 | head -5)"
[[ -z "$loose" ]] && ok "no config file is readable by group or others" || bad "readable by group or others: $loose"

if runuser -u "$CLAUDE_USER" -- ls "$CFG" >/dev/null 2>&1; then
  bad "$CLAUDE_USER can list $CFG"
else
  ok "$CLAUDE_USER cannot list $CFG"
fi

if [[ -f "$SETTINGS_FILE" ]]; then
  sowner="$(stat -c %U:%a "$SETTINGS_FILE")"
  [[ "$sowner" == root:644 ]] && ok "$SETTINGS_FILE is root-owned, mode 644" || bad "$SETTINGS_FILE is $sowner, expected root:644"
  [[ "$(cat "$SETTINGS_FILE")" == "$settings" ]] && ok "installed settings match this copy" || bad "installed settings differ from this copy"
  if runuser -u "$CLAUDE_USER" -- test -w "$SETTINGS_FILE"; then
    bad "$CLAUDE_USER can write $SETTINGS_FILE"
  else
    ok "$CLAUDE_USER cannot write $SETTINGS_FILE"
  fi
else
  bad "$SETTINGS_FILE is not installed"
fi

for var in ANTHROPIC_API_KEY CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC CLAUDE_CODE_DISABLE_FEATURE_FLAGS; do
  if runuser -l "$CLAUDE_USER" -c "printenv $var" >/dev/null 2>&1; then
    bad "$var is set for $CLAUDE_USER; Remote Control will not work"
  fi
done

if [[ "$FAIL" -eq 0 ]]; then
  say "All checks passed. Restart any running Claude Code session to load the settings."
else
  say "Some checks failed."
  exit 2
fi
