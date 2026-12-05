# Claude Code guardrails for Jackrabbit Relay

Lets you run Claude Code on a Relay server without giving it the exchange keys or the Relay Identity.

## What it does

**Unix permissions (the real boundary).** `Config/` becomes mode 700 and every file in it mode 600, still owned by the user Relay runs as. The Claude user can't list or read it, by any route.

**Claude Code managed settings.** `/etc/claude-code/managed-settings.json`, owned by root, so the Claude user can't edit its own limits. Managed settings take precedence over user and project settings, and a deny there can't be allowed anywhere else.

| Rule | Effect |
|---|---|
| `Read` and `Edit` on `Config/**` | denied |
| `sudo`, `su` | denied |
| `systemctl`, `crontab`, `kill`, `pkill`, `git push` | asks first |
| bypass permissions mode | switched off |

The permission rules match Claude's own tools and the commands it usually writes. They aren't a security boundary on their own: a script Claude writes could still open a file. That is why the Unix permissions come first.

## Before you start

- Claude Code installed from Anthropic's signed apt repository, under its own user with no sudo rights. The default user name is `claude`.
- Relay installed. The default location is `/home/JackrabbitRelay2`.

## Install

As root, from this directory:

```bash
./install-guardrails.sh --check   # report only, changes nothing
./install-guardrails.sh           # apply
```

For a different install location or user names:

```bash
RELAY_HOME=/opt/relay CLAUDE_USER=agent ./install-guardrails.sh
```

`RELAY_OWNER` changes who owns `Config/`. Leave it unset to keep the current owner, which should be the user Relay runs as. The script refuses to make the Claude user the owner.

The script exits `0` when every check passes and `2` when one fails. Restart any running Claude Code session afterwards.

## Not covered

- **Logs, Data and Ledger** stay as they are. Check what Relay writes to its logs before giving Claude access to them.
- **Root tasks.** Claude asks, and you run the command yourself as root.
- **Remote Control** must not have `ANTHROPIC_API_KEY`, `CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC` or `CLAUDE_CODE_DISABLE_FEATURE_FLAGS` set for the Claude user. The check reports them.

## Resuming a Claude session

Claude Code lists sessions by the folder you start it in. Start it from the Claude user's home, not `/home` or another folder, or earlier sessions won't show up in the list.

A shortcut for the Claude user's `~/.bashrc`:

```bash
# Resume a Claude Code session from this user's home (sessions are listed per start folder)
alias cr='cd ~ && claude --resume'
```

Switch to the Claude user with `sudo -iu claude`, then run `cr`. The setup gives the Claude user no password, so `su - claude` only works from root. The name `cc` is avoided because it is the C compiler.

## Undo

```bash
rm /etc/claude-code/managed-settings.json
```

The `Config/` permissions can stay as they are. Relay only needs its own user to read them.
