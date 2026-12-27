#!/usr/bin/env bash

# A configured key ending in ";" (e.g. @agent-status-root-key 'M-;') must
# bind. tmux ends a command at any argument with a trailing ";", even a single
# argv word, so an unescaped "bind-key -n 'M-;'" binds "M-" and fails.
#
# Isolation: TMUX/TMUX_PANE are unset, HOME and TMUX_TMPDIR live in a temp
# dir, and every tmux call goes through a wrapper that pins -S to the temp
# socket.

set -euo pipefail

unset TMUX TMUX_PANE

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

REAL_TMUX=$(command -v tmux || true)
if [ -z "$REAL_TMUX" ]; then
    echo "semicolon key real-tmux checks skipped (needs tmux)"
    exit 0
fi

TMP_DIR="$(mktemp -d /tmp/tas-semi.XXXXXX)"
mkdir -p "$TMP_DIR/bin" "$TMP_DIR/home"
cat > "$TMP_DIR/bin/tmux" <<EOF
#!/bin/sh
exec "$REAL_TMUX" -S "$TMP_DIR/s" "\$@"
EOF
chmod +x "$TMP_DIR/bin/tmux"

cleanup() {
    "$TMP_DIR/bin/tmux" kill-server >/dev/null 2>&1 || true
    pkill -f "$TMP_DIR" >/dev/null 2>&1 || true
    rm -rf "$TMP_DIR"
}
trap cleanup EXIT

export PATH="$TMP_DIR/bin:$PATH" HOME="$TMP_DIR/home" TMUX_TMPDIR="$TMP_DIR"

# A config file, as a user writes it: the config parser keeps 'M-;' intact.
cat > "$TMP_DIR/conf" <<'EOF'
set -g @agent-switcher-style popup
set -g @agent-status-root-key 'M-;'
set -g @agent-snipe-key 'M-;'
set -g @agent-wait-key ';'
EOF

tmux -f "$TMP_DIR/conf" new-session -d -s semi 'sleep 60'
bash "$REPO_DIR/tmux-agent-status.tmux" >/dev/null 2>&1 &
plugin_pid=$!

fail() {
    echo "Assertion failed: $1" >&2
    tmux list-keys -T root | grep -F 'M-;' >&2 || true
    exit 1
}

for _ in $(seq 1 50); do
    tmux list-keys -T prefix 2>/dev/null | grep -qE ' -T prefix +\\; +run-shell .*wait-session.sh' && break
    sleep 0.1
done
wait "$plugin_pid" 2>/dev/null || true

# The snipe key is bound after the root key, so it wins the shared "M-;".
tmux list-keys -T root | grep -qE ' -T root +"M-;" +switch-client -T agent-snipe' \
    || fail "a key ending in ';' should bind (root table)"
tmux list-keys -T prefix | grep -qE ' -T prefix +\\; +run-shell .*wait-session.sh' \
    || fail "a bare ';' key should bind (prefix table)"

echo "semicolon key real-tmux checks passed"
