#!/usr/bin/env bash
# The jump chord: each pin's hint key (first free character of its tag, else
# the first free pool key), the switch-client table rebuilt on every store
# write, and the underlined hint on the status bar.
set -euo pipefail

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TMP_DIR="$(mktemp -d)"
trap 'rm -rf "$TMP_DIR"' EXIT

FAKE_BIN="$TMP_DIR/bin"
mkdir -p "$FAKE_BIN"

# Options live one per file; any other command is appended to the call log.
cat > "$FAKE_BIN/tmux" <<'TMUX_EOF'
#!/usr/bin/env bash
set -euo pipefail
dir="${TMUX_FAKE_DIR:?}"
case "${1:-}" in
    show-option)
        f="$dir/opt${3:-}"
        [ -f "$f" ] && cat "$f"
        ;;
    set-option)
        if [ "${2:-}" = "-gu" ]; then
            rm -f "$dir/opt${3:-}"
        else
            printf '%s\n' "${4:-}" > "$dir/opt${3:-}"
        fi
        ;;
    display-message)
        printf 'yellow|magenta|green|cyan|default|%s\n' "$(cat "$dir/opt@agent-snipe-key" 2>/dev/null || true)"
        ;;
    *)
        printf '%s\n' "$*" >> "$dir/calls"
        ;;
esac
exit 0
TMUX_EOF
chmod +x "$FAKE_BIN/tmux"

export PATH="$FAKE_BIN:$PATH"
export TMUX_FAKE_DIR="$TMP_DIR"

# shellcheck source=../scripts/lib/status-summary.sh
source "$REPO_DIR/scripts/lib/status-summary.sh"

assert_eq() {
    if [ "$1" != "$2" ]; then
        echo "Assertion failed: $3" >&2
        echo "Expected: $1" >&2
        echo "Actual:   $2" >&2
        exit 1
    fi
}

hint_for() {
    pin_pick_hint "$1" "$2"
    printf '%s' "$PIN_HINT"
}

# The bindings the last store write produced, as "key=pane".
bound() {
    tail -n 1 "$TMP_DIR/calls" | tr ';' '\n' \
        | sed -n 's/^ *bind-key -T agent-snipe \([^ ]*\) switch-client -t \([^ ]*\) *$/\1=\2/p' \
        | paste -sd ' ' -
}

# ── Hint choice ────────────────────────────────────────────────────
assert_eq "b" "$(hint_for "bug" "")" "a free first letter should be the hint"
assert_eq "f" "$(hint_for "rfc" "r")" "a taken first letter should fall to the next letter"
assert_eq "a" "$(hint_for "API" "")" "hints should be lowercase"
assert_eq "2" "$(hint_for "wor2" "wor")" "digits in the tag are usable hints"
assert_eq "a" "$(hint_for "ab" "b")" "a tag with every letter taken but one should take that one"
assert_eq "s" "$(hint_for "ab" "ab")" "a tag with every letter taken should take the first free pool key"
assert_eq "" "$(hint_for "x" "$PINS_HINT_POOL")" "no free key should leave the hint empty"

# ── Disabled: no table ─────────────────────────────────────────────
pin_set "%1" "bug"
[ ! -s "$TMP_DIR/calls" ] || { echo "Assertion failed: no table should be built while the chord is off" >&2; exit 1; }
pins_write < /dev/null

# ── Enabled: table follows the store ───────────────────────────────
printf 'M-j\n' > "$TMP_DIR/opt@agent-snipe-key"

pin_set "%1" "rfc"
pin_set "%2" "run"
pin_set "%3" "bug"
assert_eq "r=%1 u=%2 b=%3" "$(bound)" "colliding first letters should resolve in pin order"
grep -q "unbind-key -q -T agent-snipe z" "$TMP_DIR/calls" \
    || { echo "Assertion failed: a rebuild should clear stale keys first" >&2; exit 1; }

pin_remove "%3"
assert_eq "r=%1 u=%2" "$(bound)" "an unpinned agent's key should go"

pin_remove "%1"
assert_eq "r=%2" "$(bound)" "a pin displaced by a collision should get its first letter back"

pins_write < /dev/null
assert_eq "" "$(bound)" "an empty store should leave no jump keys"

# ── Status bar ─────────────────────────────────────────────────────
tab=$'\t'
pin_set "%1" "rfc"
pin_set "%2" "run"
pin_set "%3" "ab"
pin_set "%4" "ba"
pin_set "%5" "ab2"
assert_eq \
"#[fg=yellow]#[underscore]r#[nounderscore]fc#[default]  #[fg=green]r#[underscore]u#[nounderscore]n✓#[default]  #[fg=yellow]#[underscore]a#[nounderscore]b#[default]  #[fg=yellow]#[underscore]b#[nounderscore]a#[default]  #[fg=yellow]ab#[underscore]2#[nounderscore]#[default]   #[fg=default]·5#[default]" \
    "$(render_status_summary "%1${tab}working" "%2${tab}done" "%3${tab}working" "%4${tab}working" "%5${tab}working")" \
    "each tag should underline its jump key"

pin_set "%6" "cab"
pin_set "%7" "bc"
pins_write <<< "ab${tab}%3${tab}working
ba${tab}%4${tab}working
ab2${tab}%5${tab}working
cab${tab}%6${tab}working
bc${tab}%7${tab}working"
assert_eq "a=%3 b=%4 2=%5 c=%6 s=%7" "$(bound)" "a tag with no free letter should take a pool key"
case "$(render_status_summary "%3${tab}working" "%4${tab}working" "%5${tab}working" "%6${tab}working" "%7${tab}working")" in
    *"bc#[underscore]s#[nounderscore]"*) ;;
    *) echo "Assertion failed: a pool key should be appended to the tag" >&2; exit 1 ;;
esac

rm -f "$TMP_DIR/opt@agent-snipe-key"
case "$(render_status_summary "%3${tab}working")" in
    *underscore*) echo "Assertion failed: no underline while the chord is off" >&2; exit 1 ;;
esac

echo "snipe hint checks passed"
