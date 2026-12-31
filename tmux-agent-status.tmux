#!/usr/bin/env bash

CURRENT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

# Default key bindings
default_switcher_key="S"
default_next_done_key="N"
default_wait_key="W"

# Get user configuration or use defaults.
switcher_key=$(tmux show-option -gqv "@agent-status-key")
next_done_key=$(tmux show-option -gqv "@agent-next-done-key")
wait_key=$(tmux show-option -gqv "@agent-wait-key")
# Optional extra no-prefix (root table) key for the fzf switcher, e.g. "F9".
root_key=$(tmux show-option -gqv "@agent-status-root-key")

[ -z "$switcher_key" ] && switcher_key="$default_switcher_key"
[ -z "$next_done_key" ] && next_done_key="$default_next_done_key"
[ -z "$wait_key" ] && wait_key="$default_wait_key"

# tmux ends a command at any argument with a trailing ";", even one passed
# as a single argv word, so "bind-key -n 'M-;'" would bind "M-" and fail.
# Escape it so keys like "M-;" can be configured as written.
tmux_key() {
    local key="$1"
    if [[ "$key" == *';' && "$key" != *'\;' ]]; then
        key="${key%;}\\;"
    fi
    printf '%s' "$key"
}
switcher_key=$(tmux_key "$switcher_key")
next_done_key=$(tmux_key "$next_done_key")
wait_key=$(tmux_key "$wait_key")
root_key=$(tmux_key "$root_key")

# Default switcher view: "tree" (hierarchical session/window/pane, default)
# or "agents" (flat list of every agent pane). Toggle mid-session with ctrl-f.
switcher_default_mode=$(tmux show-option -gqv "@agent-switcher-default-mode")
case "$switcher_default_mode" in
    tree|agents) ;;
    *) switcher_default_mode="tree" ;;
esac

# Switcher style: "popup" (fzf only), "sidebar" (sidebar only), or "both" (default)
switcher_style=$(tmux show-option -gqv "@agent-switcher-style")
[ -z "$switcher_style" ] && switcher_style="both"

# Display method: "popup" (default, requires tmux 3.2+) or "window" (fallback)
display_method=$(tmux show-option -gqv "@agent-status-display-method")
[ -z "$display_method" ] && display_method="popup"

# Sidebar key (used in "both" mode; in "sidebar" mode the main switcher key is used)
sidebar_key=$(tmux show-option -gqv "@agent-sidebar-key")
[ -z "$sidebar_key" ] && sidebar_key="o"
sidebar_key=$(tmux_key "$sidebar_key")

# Helper to bind the fzf switcher using the configured display method.
# Passes the default mode through via TMUX_AGENT_SWITCHER_MODE so the
# script can pick the right initial view without an extra CLI flag.
bind_fzf_switcher() {
    local key="$1"
    local launch
    case "$display_method" in
        "window")
            printf -v launch 'env TMUX_AGENT_SWITCHER_MODE=%q %q' \
                "$switcher_default_mode" "$CURRENT_DIR/scripts/hook-based-switcher.sh"
            tmux bind-key "$key" new-window -n "agent-status" "$launch"
            [ -n "$root_key" ] && tmux bind-key -n "$root_key" new-window -n "agent-status" "$launch"
            ;;
        "popup"|*)
            # Popup geometry varies by mode + preview state, so the popup
            # loop wrapper owns the display-popup invocation and relaunches
            # with new dimensions when the inner script requests it.
            # run-shell expands #{pane_id} as the pane the key was pressed
            # in, which is where the picker's cursor starts.
            printf -v launch 'env TMUX_AGENT_SWITCHER_ORIGIN=#{pane_id} TMUX_AGENT_SWITCHER_MODE=%q %q' \
                "$switcher_default_mode" "$CURRENT_DIR/scripts/switcher-popup-loop.sh"
            tmux bind-key "$key" run-shell -b "$launch"
            [ -n "$root_key" ] && tmux bind-key -n "$root_key" run-shell -b "$launch"
            ;;
    esac
}

case "$switcher_style" in
    popup)
        bind_fzf_switcher "$switcher_key"
        ;;
    sidebar)
        tmux bind-key "$switcher_key" run-shell "$CURRENT_DIR/scripts/sidebar-toggle.sh"
        ;;
    both|*)
        bind_fzf_switcher "$switcher_key"
        tmux bind-key "$sidebar_key" run-shell "$CURRENT_DIR/scripts/sidebar-toggle.sh"
        ;;
esac

# Set up keybinding to switch to next done project
tmux bind-key "$next_done_key" run-shell "$CURRENT_DIR/scripts/next-done-project.sh"

# Set up keybinding to put session in wait mode
tmux bind-key "$wait_key" run-shell "$CURRENT_DIR/scripts/wait-session.sh"

# Optional jump chord (root table, e.g. "M-j"): the key, then a pinned agent's
# hint letter (underlined on the status bar), switches straight to it with no
# popup. The letters are rebuilt as plain switch-client bindings whenever the
# pins change; Any swallows a stray key so it never reaches the pane.
snipe_key=$(tmux_key "$(tmux show-option -gqv "@agent-snipe-key")")
if [ -n "$snipe_key" ]; then
    tmux bind-key -n "$snipe_key" switch-client -T agent-snipe
    tmux bind-key -T agent-snipe Any refresh-client -S
    tmux bind-key -T agent-snipe Space run-shell "$CURRENT_DIR/scripts/next-done-project.sh"
    "$CURRENT_DIR/scripts/pin-target.sh" --bind-keys
fi

# Optional previous/next keys (root table, e.g. "M-U" and "M-I"): step through
# the live pinned agents in status-bar order. The targets are formats the
# status render keeps up to date (pins_store_cycle), so no shell runs here.
bind_cycle_key() {
    local key target="$2"
    key=$(tmux_key "$1")
    [ -n "$key" ] || return 0
    tmux bind-key -n "$key" if-shell -F "#{$target}" \
        "run-shell -C \"switch-client -t '#{E:$target}'\"" \
        'display-message "No pinned agents"'
}
bind_cycle_key "$(tmux show-option -gqv "@agent-prev-key")" "@agent-cycle-prev"
bind_cycle_key "$(tmux show-option -gqv "@agent-next-key")" "@agent-cycle-next"

# Detect iTerm2 Control Mode (tmux -CC) and skip status polling / daemons
# to avoid interfering with the control protocol. Keybindings above are fine.
control_mode=$(tmux display-message -p '#{client_control_mode}' 2>/dev/null)
if [ "$control_mode" = "1" ]; then
    exit 0
fi

# Set up tmux status line integration
tmux set-option -g status-interval 1

# Check if our status is already in the status-right
current_status_right=$(tmux show-option -gqv status-right)
if ! echo "$current_status_right" | grep -q "status-line.sh"; then
    tmux set-option -ag status-right " #($CURRENT_DIR/scripts/status-line.sh)"
fi

# Set up daemon monitor to ensure smart-monitor is always running
# Start daemon monitor on session created
tmux set-hook -ga session-created "run-shell '$CURRENT_DIR/scripts/daemon-monitor.sh'"

# Sidebars are event-driven: wake them when tmux client focus changes so they
# can refresh ACTIVE markers without polling in the pane process.
tmux set-hook -ga client-attached "run-shell -b '$CURRENT_DIR/scripts/sidebar-signal.sh refresh'"
tmux set-hook -ga client-session-changed "run-shell -b '$CURRENT_DIR/scripts/sidebar-signal.sh refresh'"
tmux set-hook -ga after-select-pane "run-shell -b '$CURRENT_DIR/scripts/sidebar-signal.sh refresh'"
tmux set-hook -ga after-select-window "run-shell -b '$CURRENT_DIR/scripts/sidebar-signal.sh refresh'"
tmux set-hook -ga after-switch-client "run-shell -b '$CURRENT_DIR/scripts/sidebar-signal.sh refresh'"
tmux set-hook -ga session-window-changed "run-shell -b '$CURRENT_DIR/scripts/sidebar-signal.sh refresh'"
tmux set-hook -ga window-pane-changed "run-shell -b '$CURRENT_DIR/scripts/sidebar-signal.sh refresh'"

# Nudge the collector when tmux structure or names change so cache rebuilds stay
# event-driven instead of waiting for a fallback poll.
tmux set-hook -ga session-created "run-shell -b '$CURRENT_DIR/scripts/sidebar-signal.sh collect'"
tmux set-hook -ga pane-exited "run-shell -b '$CURRENT_DIR/scripts/sidebar-signal.sh collect'"
tmux set-hook -ga window-layout-changed "run-shell -b '$CURRENT_DIR/scripts/sidebar-signal.sh collect'"
tmux set-hook -ga after-new-window "run-shell -b '$CURRENT_DIR/scripts/sidebar-signal.sh collect'"
tmux set-hook -ga after-kill-window "run-shell -b '$CURRENT_DIR/scripts/sidebar-signal.sh collect'"
tmux set-hook -ga after-rename-window "run-shell -b '$CURRENT_DIR/scripts/sidebar-signal.sh collect'"

# LOCAL PATCH (not upstream): gate sidebar auto-creation on @agent-switcher-style.
# Upstream only consults the style option when binding keys, so "popup" mode still
# split a sidebar pane into every existing and new session. Skip that in popup mode.
if [ "$switcher_style" != "popup" ]; then
    # Auto-create sidebar in new sessions (small delay so the session is ready)
    tmux set-hook -ga session-created "run-shell -b 'sleep 0.5 && $CURRENT_DIR/scripts/sidebar-toggle.sh'"
fi

# Start sidebar data collector daemon (one per tmux server)
"$CURRENT_DIR/scripts/sidebar-collector.sh" &

# Also start it now if tmux is already running
if tmux list-sessions >/dev/null 2>&1; then
    "$CURRENT_DIR/scripts/daemon-monitor.sh" >/dev/null 2>&1

    if [ "$switcher_style" != "popup" ]; then
        # Create sidebar in all existing sessions that don't have one
        for sess in $(tmux list-sessions -F '#{session_name}' 2>/dev/null); do
            has_sidebar=$(tmux list-panes -t "$sess" -F '#{pane_title}' 2>/dev/null | grep -c "agent-sidebar")
            if [ "$has_sidebar" -eq 0 ]; then
                tmux run-shell -t "$sess" -b "$CURRENT_DIR/scripts/sidebar-toggle.sh" 2>/dev/null
            fi
        done
    fi
fi
