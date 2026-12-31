#!/usr/bin/env bash

# @agent-prev-key / @agent-next-key step through the live pinned agents in
# status-bar order. Real keys are pressed in a real attached client.
#
# Isolation: TMUX/TMUX_PANE are unset, HOME and TMUX_TMPDIR live in a temp
# dir, and every tmux call goes through a wrapper that pins -S to the temp
# socket.

set -euo pipefail

unset TMUX TMUX_PANE

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

REAL_TMUX=$(command -v tmux || true)
if [ -z "$REAL_TMUX" ] || ! command -v script >/dev/null 2>&1; then
    echo "cycle pin checks skipped (needs tmux and script)"
    exit 0
fi

TMP_DIR="$(mktemp -d /tmp/tas-cycle.XXXXXX)"
CLIENT_PID=""
mkdir -p "$TMP_DIR/bin" "$TMP_DIR/home"
cat > "$TMP_DIR/bin/tmux" <<WRAP
#!/bin/sh
exec "$REAL_TMUX" -S "$TMP_DIR/s" "\$@"
WRAP
chmod +x "$TMP_DIR/bin/tmux"

cleanup() {
    [ -n "$CLIENT_PID" ] && kill "$CLIENT_PID" 2>/dev/null || true
    "$TMP_DIR/bin/tmux" kill-server >/dev/null 2>&1 || true
    rm -rf "$TMP_DIR"
}
trap cleanup EXIT
trap 'exit 1' INT TERM

export PATH="$TMP_DIR/bin:$PATH" HOME="$TMP_DIR/home" TMUX_TMPDIR="$TMP_DIR"

current() {
    tmux list-clients -F '#{pane_id}' | head -n 1
}

fail() {
    echo "Assertion failed: $1 (on $(current), next='$(tmux show-option -gqv @agent-cycle-next)')" >&2
    exit 1
}

# press <U|I> <expected pane> <message>
press() {
    local i
    printf '\033%s' "$1" >&3
    for i in $(seq 1 30); do
        [ "$(current)" = "$2" ] && return 0
        sleep 0.1
    done
    fail "$3: expected $2"
}

cat > "$TMP_DIR/conf" <<'CONF'
set -g @agent-switcher-style popup
set -g @agent-prev-key 'M-U'
set -g @agent-next-key 'M-I'
CONF

# Three agents over two sessions, two of them split in one window, and a
# plain pane that is not pinned.
tmux -f "$TMP_DIR/conf" new-session -d -s one -x 80 -y 24 'sleep 300'
PLAIN=$(tmux display-message -p -t one '#{pane_id}')
A=$(tmux new-window -d -t one -P -F '#{pane_id}' 'sleep 300')
B=$(tmux split-window -d -t "$A" -P -F '#{pane_id}' 'sleep 300')
C=$(tmux new-session -d -s two -P -F '#{pane_id}' 'sleep 300')

# Load the real plugin file next to stub scripts, so it binds the keys but
# starts no daemons: a live collector would find no agents in these panes and
# render every pin as dead.
mkdir -p "$TMP_DIR/plugin/scripts"
cp "$REPO_DIR/tmux-agent-status.tmux" "$TMP_DIR/plugin/"
for script in "$REPO_DIR"/scripts/*.sh; do
    printf '#!/bin/sh\nexit 0\n' > "$TMP_DIR/plugin/scripts/${script##*/}"
done
chmod +x "$TMP_DIR"/plugin/scripts/*.sh
bash "$TMP_DIR/plugin/tmux-agent-status.tmux" >/dev/null 2>&1 || true
keys=$(tmux list-keys -T root)
grep -qE ' M-U +if-shell -F' <<< "$keys" || fail "the previous key should be bound as a plain tmux command"
grep -qE ' M-I +if-shell -F' <<< "$keys" || fail "the next key should be bound as a plain tmux command"
grep -E ' M-[UI] ' <<< "$keys" | grep -q "$TMP_DIR/plugin" && fail "the keys should run no script"

# shellcheck source=../scripts/lib/status-summary.sh
source "$REPO_DIR/scripts/lib/status-summary.sh"
tab=$'\t'
render() {
    render_status_summary "$@" >/dev/null
}

mkfifo "$TMP_DIR/in"
env TERM=xterm-256color script -qfc "tmux attach -t one" /dev/null < "$TMP_DIR/in" >/dev/null 2>&1 &
CLIENT_PID=$!
exec 3>"$TMP_DIR/in"
for _ in $(seq 1 50); do [ -n "$(current)" ] && break; sleep 0.1; done
tmux select-window -t "$PLAIN"
[ "$(current)" = "$PLAIN" ] || fail "the client should start on the plain pane"

# No pins: the key says so and stays put.
printf '\033I' >&3
sleep 0.4
[ "$(current)" = "$PLAIN" ] || fail "with no pins the key should not move"

# Pin order, not pane order.
printf 'c\t%s\tworking\na\t%s\tworking\nb\t%s\tworking\n' "$C" "$A" "$B" | pins_write
render "$A${tab}working" "$B${tab}working" "$C${tab}working"
press I "$C" "next from an unpinned pane should go to the first pin"
press I "$A" "next should cross sessions"
press I "$B" "next should reach a split in the same window"
press I "$C" "next should wrap to the first pin"
press U "$B" "previous should wrap to the last pin"
press U "$A" "previous should step back"
tmux switch-client -c "$(tmux list-clients -F '#{client_name}')" -t "$PLAIN"
press U "$B" "previous from an unpinned pane should go to the last pin"

# A pin whose agent is gone is skipped, though the bar still holds it.
render "$B${tab}working" "$C${tab}working"
press U "$C" "a dead pin should be skipped going back"
press U "$B" "a dead pin should be skipped when wrapping"

# An unchanged render writes nothing.
tmux set-option -g @agent-cycle-next marker
render "$B${tab}done" "$C${tab}ask"
[ "$(tmux show-option -gqv @agent-cycle-next)" = marker ] || fail "a state change alone should not rebuild the cycle"

# Many pins: past any nesting limit of tmux formats.
many=()
for i in $(seq 1000 1150); do many+=("%$i"); done
pins_store_cycle "$B" "${many[@]}" "$C"
press U "$C" "a long pin list should still wrap back"
press I "$B" "a long pin list should still wrap forward"

pins_write < /dev/null
render "$A${tab}working"
[ -z "$(tmux show-option -gqv @agent-cycle-next)$(tmux show-option -gqv @agent-cycle-prev)" ] \
    || fail "unpinning everything should clear the cycle"

exec 3>&-
echo "cycle pin checks passed"
