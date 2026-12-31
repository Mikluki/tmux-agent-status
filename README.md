# tmux-agent-status

Sidebar-first AI agent session manager for tmux. It gives each tmux session a persistent status sidebar, keeps a compact summary in the status line, and adds a hierarchical `fzf` target switcher for fast jumps and cleanup across agent sessions, windows, and panes.

Claude Code and Codex CLI are both integrated through hooks, so their states come from agent lifecycle events rather than fragile process polling. Custom agents can still integrate through status files or collector extensions.

[![tmux-agent-status demo screenshot](demo/full.png)](demo/full.mp4)

Demo video: [`demo/full.mp4`](demo/full.mp4)

## Features

- Persistent sidebar in every tmux session
- Hierarchical `fzf` target switcher for quick jumps and close actions
- Hook-based Claude Code and Codex tracking
- Wait mode for triaging work
- Pinned status-line watchlist with finish notifications
- Desktop notification when a chosen agent finishes
- Works across multi-pane sessions, worktrees, and remote tmux sessions

## Supported Agents

| Agent | Integration | Status |
|-------|-------------|--------|
| [Claude Code](https://docs.anthropic.com/en/docs/claude-code) | Hook-based via `hooks/better-hook.sh` | Stable |
| [Codex CLI](https://github.com/openai/codex) | Hook-based via `hooks/codex-hook.sh` | Stable in plugin, hooks still experimental upstream |
| [Devin CLI](https://docs.devin.ai/cli) | Hook-based via `hooks/devin-hook.sh` (local CLI only) | Stable in plugin |
| Custom (Aider, Cline, Copilot CLI, etc.) | Status files or collector extensions | Stable |

All agent sessions can run simultaneously across tmux sessions and panes, each tracked independently.

## Install

With [TPM](https://github.com/tmux-plugins/tpm):

```bash
set -g @plugin 'samleeney/tmux-agent-status'
```

Then press `prefix + I` to install.

On macOS, install a modern Bash before using the sidebar:

```bash
brew install bash
```

The plugin auto-detects Homebrew Bash at `/opt/homebrew/bin/bash` or `/usr/local/bin/bash` when macOS launches scripts with the system Bash 3.2.
If Bash is installed somewhere else, set `TMUX_AGENT_STATUS_BASH` to that path.

By default the plugin:

- Appends the live summary to `status-right`
- Starts the sidebar collector daemon
- Auto-creates a sidebar in existing and new tmux sessions
- Binds the popup switcher, wait, and next-ready actions

## Claude Code Setup

Add hooks to `~/.claude/settings.json`:

```json
{
  "hooks": {
    "SessionStart": [
      {
        "hooks": [
          {
            "type": "command",
            "command": "~/.config/tmux/plugins/tmux-agent-status/hooks/better-hook.sh SessionStart"
          }
        ]
      }
    ],
    "UserPromptSubmit": [
      {
        "hooks": [
          {
            "type": "command",
            "command": "~/.config/tmux/plugins/tmux-agent-status/hooks/better-hook.sh UserPromptSubmit"
          }
        ]
      }
    ],
    "PreToolUse": [
      {
        "hooks": [
          {
            "type": "command",
            "command": "~/.config/tmux/plugins/tmux-agent-status/hooks/better-hook.sh PreToolUse"
          }
        ]
      }
    ],
    "Stop": [
      {
        "hooks": [
          {
            "type": "command",
            "command": "~/.config/tmux/plugins/tmux-agent-status/hooks/better-hook.sh Stop"
          }
        ]
      }
    ],
    "Notification": [
      {
        "hooks": [
          {
            "type": "command",
            "command": "~/.config/tmux/plugins/tmux-agent-status/hooks/better-hook.sh Notification"
          }
        ]
      }
    ]
  }
}
```

Claude Code state is tracked entirely through hooks, so the plugin gets precise working/done transitions directly from the agent. If a turn ends while a background task is still running (e.g. a `run_in_background` Bash command), the `Stop` payload's `background_tasks` array keeps the session marked `working` until a later `Stop` reports the task finished — so backgrounded work doesn't show a premature green checkmark.

The hook also names the agent's window after the session's `/rename` name, in full, replacing whatever the window was called. `/rename` itself runs no hook, so the window follows on your next message; `SessionStart` names it as soon as a renamed session is resumed (without that entry, on the first message instead). A session that was never renamed leaves its window alone. One agent per window is assumed; with several, the last to report wins. Set `@agent-status-window-name` to `off` to keep window names your own.

## Codex CLI Setup

tmux-agent-status supports official [Codex hooks](https://developers.openai.com/codex/hooks).

Enable hooks in `~/.codex/config.toml`:

```toml
[features]
hooks = true
```

For a one-off session, you can also start Codex with `codex --enable hooks`.

To enable Codex tracking globally, add `~/.codex/hooks.json`:

```json
{
  "hooks": {
    "SessionStart": [
      {
        "matcher": "startup|resume",
        "hooks": [
          {
            "type": "command",
            "command": "bash ~/.config/tmux/plugins/tmux-agent-status/hooks/codex-hook.sh SessionStart"
          }
        ]
      }
    ],
    "UserPromptSubmit": [
      {
        "hooks": [
          {
            "type": "command",
            "command": "bash ~/.config/tmux/plugins/tmux-agent-status/hooks/codex-hook.sh UserPromptSubmit"
          }
        ]
      }
    ],
    "PreToolUse": [
      {
        "matcher": "Bash",
        "hooks": [
          {
            "type": "command",
            "command": "bash ~/.config/tmux/plugins/tmux-agent-status/hooks/codex-hook.sh PreToolUse"
          }
        ]
      }
    ],
    "Stop": [
      {
        "hooks": [
          {
            "type": "command",
            "command": "bash ~/.config/tmux/plugins/tmux-agent-status/hooks/codex-hook.sh Stop"
          }
        ]
      }
    ]
  }
}
```

Restart Codex, then run `/hooks` in the CLI and trust the new command hooks if Codex marks them as pending review. Non-managed command hooks must be trusted before Codex will run them.

Codex state is also hook-based. The handler marks the tmux session or pane `working` on `UserPromptSubmit` and `PreToolUse`, resets it to `done` on `Stop`, and seeds resumed sessions on `SessionStart`.

For repo-local tracking while working on this plugin, put the same hook shape in `<repo>/.codex/hooks.json`. Codex loads project-local hooks once the project `.codex/` layer is trusted.

## Devin CLI Setup

This integrates the local [Devin CLI](https://docs.devin.ai/cli) (the `devin` binary that runs in your terminal), not cloud Devin sessions. The Devin CLI uses a [Claude Code-compatible hooks format](https://docs.devin.ai/cli/extensibility/hooks/overview).

Add hooks to `~/.config/devin/config.json`

```json
{
  "hooks": {
    "SessionStart": [
      {
        "hooks": [
          {
            "type": "command",
            "command": "bash ~/.config/tmux/plugins/tmux-agent-status/hooks/devin-hook.sh SessionStart"
          }
        ]
      }
    ],
    "UserPromptSubmit": [
      {
        "hooks": [
          {
            "type": "command",
            "command": "bash ~/.config/tmux/plugins/tmux-agent-status/hooks/devin-hook.sh UserPromptSubmit"
          }
        ]
      }
    ],
    "PreToolUse": [
      {
        "hooks": [
          {
            "type": "command",
            "command": "bash ~/.config/tmux/plugins/tmux-agent-status/hooks/devin-hook.sh PreToolUse"
          }
        ]
      }
    ],
    "PostToolUse": [
      {
        "hooks": [
          {
            "type": "command",
            "command": "bash ~/.config/tmux/plugins/tmux-agent-status/hooks/devin-hook.sh PostToolUse"
          }
        ]
      }
    ],
    "Stop": [
      {
        "hooks": [
          {
            "type": "command",
            "command": "bash ~/.config/tmux/plugins/tmux-agent-status/hooks/devin-hook.sh Stop"
          }
        ]
      }
    ]
  }
}
```

Run `/hooks` in the CLI to confirm the command hooks are loaded, and trust them if Devin marks them as pending review.

Devin state is hook-based. The handler marks the session or pane `working` on `UserPromptSubmit`/`PreToolUse`/`PostToolUse`, resets it to `done` on `Stop`, and seeds resumed sessions on `SessionStart`.

Without hooks, the collector still auto-detects a running `devin` process inside a pane (presence only); hooks are required for live `working`/`done` state.

## Custom Agent Integration

Integrate any AI coding tool with either of these approaches:

1. Write `working`, `done`, or `wait` to `~/.cache/tmux-agent-status/<session>.status`
2. For per-pane state, write to `~/.cache/tmux-agent-status/panes/<session>_<pane>.status`
3. Extend the collector scan in [`scripts/lib/collect.sh`](scripts/lib/collect.sh) if you want automatic process-based tracking

## Usage

Default mode is sidebar-first:

- Every tmux session gets a sidebar pane automatically
- `prefix + S` opens the hierarchical `fzf` target switcher
- `prefix + o` focuses or creates the sidebar in the current window

| Key | Action |
|-----|--------|
| `prefix + S` | Open the hierarchical `fzf` target switcher |
| `prefix + o` | Focus or create the sidebar |
| `prefix + N` | Jump to the next inbox item in inbox order |
| `prefix + W` | Put the current session or pane into timed wait mode |

The status bar is a watchlist: it shows the agents you pinned, each as a
short tag coloured by state, then one counter of every live agent.

```text
bug  rfc✓  perf?   ·6
```

| State | Tag |
|-------|-----|
| working | yellow, bold, bare |
| waiting | cyan, bare |
| ask | magenta, bold, `?` |
| done | green, `✓` |
| pane gone | muted (bright black), bare |

Tags are assigned when you pin (`m` or `ctrl-i` in the switcher's agents view), are
1-5 characters, must be unique, and keep the order you pinned them in — the
bar is never re-sorted, so where a tag sits is part of how you read it.
Nothing on the bar varies with time: no durations and no animation, so a
glance costs nothing when nothing has changed. Age lives in the picker
instead.

The trailing `·N` is the total number of live agents, pinned or not, in any
state (a dead pin is not counted). It is muted normally and takes the ask
colour when an unpinned agent is asking, so an opt-in watchlist cannot quietly
lose an agent that is blocked on you; a pinned one already shows its `?` tag.
A finished agent does not light it: done is the resting state, so with several
agents something is nearly always done.

### Jump chord

Set `@agent-snipe-key` (e.g. `M-j`) to jump straight to a pinned agent with
no popup: press the chord key, then the agent's letter. Each tag underlines
its letter on the bar:

```text
r̲fc  ru̲n✓  b̲ug   ·6
```

A pin's letter is the first character of its tag that no earlier pin has
taken (`rfc` gets `r`, so `run` gets `u`), else the first free key of
`asdfghjkl…`, appended to the tag. Letters follow pin order, so a pin keeps
its letter until an earlier pin it collided with goes away. Every letter is a
plain `switch-client` binding in the `agent-snipe` key table, rebuilt whenever
the pins change, so a jump runs no shell and is as fast as any built-in key.
After the chord key, `Space` jumps to the next ready agent, and any other key
cancels without reaching the pane.

### Previous and next agent

Set `@agent-prev-key` and `@agent-next-key` (e.g. `M-U` and `M-I`) to step
through the pinned agents in status-bar order, across sessions and windows,
wrapping at the ends. From a pane that isn't pinned, next goes to the first
pin and previous to the last. Dead pins are skipped. Like the jump chord,
these are plain tmux bindings that run no shell.

### Pin lifetime and colours

When a pinned pane dies, its pin is dropped if the agent had finished, and
otherwise held in the muted colour until you unpin it. Pins last as long as
the tmux server and are not written to disk: pane ids are recycled across
restarts, and a saved pin would latch onto an unrelated pane.

The colours follow your theme through five options (see
[Configuration](#configuration)). A value can be a plain colour or a tmux
format such as `#{@base0A}`; it is expanded every time the bar is rebuilt, so
a theme switch recolours the bar within about ten seconds. An option that is
unset or expands to nothing uses the default.

A sixth, `@agent-status-color-active`, is off unless set: it tints the
background of the tag whose pane you are focused on, so you can tell which
pinned agent you are in. Each client sees its own focus, the tint follows a
pane switch at once, and no tag moves. Pick a faint shade, such as your
theme's surface colour (`#{@base01}` in a base16 palette).

Inside the popup switcher:

- `Enter` switches to the selected session, window, or pane
- `Ctrl-I` (`Tab`) expands or collapses the selected session or window in tree view, and pins or unpins in agents view
- `Ctrl-R` pins under a tag you type, or renames a pin, in agents view
- `Ctrl-P` shows or hides the preview pane
- `Ctrl-X` closes the selected pane immediately
- `Ctrl-X` on a window immediately closes that window and all child panes
- `Ctrl-X` on a session immediately closes that session and all child windows and panes

In the agents view, `m` / `Ctrl-I` pins an unpinned row straight away under
a derived tag: the first five characters of the Claude session's `/rename`
name (`0037.run` → `0037`), or, for an unnamed session or another agent, the
first three of its window name. When another agent already holds it, the
first free of those plus 2-9 instead (`wor`, `wor2`, `wor3`; `commi`,
`comm2`). On a pinned row it unpins. The picker stays open and the tag column
updates in place.

`M` (normal mode) pins every agent that isn't pinned yet, in list order and
under the same derived tags, including rows a filter hides. Existing pins keep
their tags and places, and pressing it again unpins nothing.

`r` / `Ctrl-R` turns the picker's query line into a `tag ›` prompt prefilled
with the row's tag (or the derived one when unpinned); Enter pins or renames
and the picker stays open. An empty reply or `Esc` changes nothing, and an
invalid tag or one another agent already holds is rejected with a message.

`n` in the agents view turns on a desktop notification for that agent: each
time it goes from working to done (or to asking), you get one notification
whose only text is the Claude session's `/rename` name (the tmux session name
when it was never renamed, or for another agent) and what happened:
`0037.run — done`, or `0037.run — asking`. The row
shows a `•` after its status icon while the flag is on; `n` again turns it
off. Like a pin, the flag lives on the pane and dies with it. It uses
`notify-send` (`osascript` on macOS) and is sent by the collector daemon, so it
works for every agent the plugin tracks.

Inside the sidebar:

- `x` closes and `w` waits on the selected row; the popup picker has no wait key, use `prefix + W`

`prefix + N` follows the same top-to-bottom order as the `INBOX` section. The inbox is ordered by session name, then by tmux window order within each session.

Waiting and closing always apply to the selected scope only:

- selecting a session row affects the whole session
- selecting a window row affects only that window
- selecting a pane row affects only that pane

In multi-window sessions, sidebar and inbox rows labeled with a window name operate on that window, not just the first pane inside it.

## Configuration

```tmux
set -g @agent-status-key "S"
set -g @agent-status-root-key ""            # optional extra no-prefix key for the switcher, e.g. "F9"
set -g @agent-snipe-key ""                  # optional no-prefix jump chord, e.g. "M-j" (see Jump chord)
set -g @agent-prev-key ""                   # optional no-prefix key: previous pinned agent, e.g. "M-U"
set -g @agent-next-key ""                   # optional no-prefix key: next pinned agent, e.g. "M-I"
set -g @agent-sidebar-key "o"
set -g @agent-next-done-key "N"
set -g @agent-wait-key "W"

set -g @agent-switcher-style "both"        # popup | sidebar | both
set -g @agent-status-display-method "popup" # popup | window
set -g @agent-sidebar-width "42"
set -g @agent-status-window-name "on"       # on | off: window follows Claude's /rename

# Switcher view (prefix + S). "tree" is the hierarchical
# session/window/pane list (default). "agents" is a flat list of every
# agent pane sorted by status. Toggle mid-session with ctrl-f.
set -g @agent-switcher-default-mode "tree"  # tree | agents

# Status bar colours. Plain colours or tmux formats (expanded at render time).
set -g @agent-status-color-working "yellow"     # bold
set -g @agent-status-color-ask     "magenta"    # bold; also the lit ·N count
set -g @agent-status-color-done    "green"
set -g @agent-status-color-wait    "cyan"
set -g @agent-status-color-muted   "default"    # ·N count and dead pins
set -g @agent-status-color-active  ""           # bg of the focused agent's tag; off when unset
# e.g. with a base16 theme that exports its palette as user options:
# set -g @agent-status-color-working "#{@base0A}"

# Picker selection colours: a raw fzf --color spec (empty = fzf defaults).
# tmux formats in it are expanded each time the picker opens.
set -g @agent-switcher-colors ""
# e.g. set -g @agent-switcher-colors 'bg+:#{@base02},fg+:#{@base05}:bold,pointer:#{@base0A},gutter:-1'
```

`@agent-switcher-style "both"` is the default. It keeps the persistent sidebar and leaves `prefix + S` as the lightweight popup switcher.

The switcher popup has two views. **Tree** (default) is the hierarchical session/window/pane list; `ctrl-i` expands/collapses. **Agents** is a flat list of every agent pane (any status) sorted by priority — `ask`, `done`, `working`, `wait` — with a tag column, the age of each agent's current state, a live preview pane, and 2-second refresh. The tag column is blank for unpinned agents, so it doubles as the pin indicator. Press `ctrl-f` inside the popup to toggle between views.

The picker is modal. It opens in **normal** mode (prompt `›`): `j`/`k` move, `enter` switches, `m` pins or unpins, `M` pins every agent, `r` renames, `n` toggles finish notifications, `p` toggles the preview, `x` closes, and `q` or `esc` quits; other keys do nothing. `i` or `/` enters **insert** mode (prompt `/`), where typing filters the list; `esc` returns to normal mode and keeps the filter. `ctrl-i`/`tab`, `ctrl-r`, `ctrl-p`/`ctrl-f`, `ctrl-x` and `ctrl-j`/`ctrl-k` work in both modes.

The cursor opens on the pane you opened the picker from; if that pane is not listed, on the first agent in the same window, then the same session, then the top row. After that it follows the same agent as the list refreshes or reorders, and toggling the preview reopens on the row you were on. The selected row is highlighted across its full width; its colours come from `@agent-switcher-colors` (see [Configuration](#configuration)).

The sidebar has the same two views, toggled with `m` from inside the sidebar pane (alongside `w`/`x` for wait/close). In **tree** mode the SESSIONS section lists every session and collapses single-agent sessions to one row; the INBOX section surfaces `done`/`ask` work. In **agents** mode the SESSIONS section is filtered to sessions/worktrees that contain agent panes and every agent pane is expanded; INBOX is suppressed because it would duplicate the same rows.

## Notification Sounds

Play a sound when an agent finishes:

```tmux
set -g @agent-notification-sound "chime"
```

Options: `chime` (default), `bell`, `fanfare`, `frog`, `speech`, `none`.

## Multi-Agent Deploy

Launch parallel AI coding sessions with isolated git worktrees:

```bash
bash ~/.config/tmux/plugins/tmux-agent-status/scripts/deploy-sessions.sh manifest.json
```

Each session gets a `deploy/<name>` branch, and the plugin tracks the spawned sessions automatically.

## SSH Remote Sessions

Monitor AI agents on remote machines:

```bash
./setup-server.sh <session-name> <ssh-host>
```

Works with cloud VMs, GPU boxes, and any SSH-accessible tmux host.

## How It Works

```text
┌──────────────┐    hooks     ┌──────────────────────────┐
│ Claude Code  ├─────────────►│ ~/.cache/tmux-agent-     │
└──────────────┘              │ status/                  │
                              │ <session>.status         │
┌──────────────┐    hooks     │ panes/*.status           │
│ Codex CLI    ├─────────────►│ wait/*.wait              │
└──────────────┘              └─────────────┬────────────┘
┌──────────────┐ status files               │
│ Custom agent ├────────────────────────────┘
└──────────────┘
                                            ▼
                              ┌──────────────────────────┐
                              │ sidebar-collector.sh     │
                              │ writes shared cache and  │
                              │ status summary           │
                              └─────────────┬────────────┘
                                            │
                         ┌──────────────────┼──────────────────┐
                         ▼                  ▼                  ▼
                 ┌──────────────┐   ┌──────────────┐   ┌──────────────┐
                 │ sidebar pane │   │ status line  │   │ fzf switcher │
                 └──────────────┘   └──────────────┘   └──────────────┘
```

- Claude Code support is hook-based
- Codex CLI support is hook-based
- Custom agents can be file-based or process-detected
- The sidebar is the main live view; the `fzf` switcher is the quick jump and close tool

## License

MIT
