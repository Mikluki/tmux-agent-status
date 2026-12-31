#!/usr/bin/env bash

[[ -n "${_STATUS_SUMMARY_LOADED:-}" ]] && return 0
_STATUS_SUMMARY_LOADED=1

_STATUS_SUMMARY_LIB_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=pins.sh
source "$_STATUS_SUMMARY_LIB_DIR/pins.sh"

# The status bar is a watchlist plus a census: it shows the agents you pinned,
# each as its tag, coloured by state, then the total number of live agents. Nothing on the bar varies with time —
# no durations and no animation — so a glance costs nothing when nothing has
# changed. Age lives in the picker instead.
#
#     bug  rfc✓  perf   ·6
#
# The trailing "·N" counts every live agent, pinned or not, in any state. It
# is drawn in the muted colour and takes the ask colour when an UNPINNED agent
# is asking: the insurance against an opt-in watchlist quietly losing an agent
# that is blocked on you (a pinned one already shows its own "?" tag). Done
# never lights it: it is the resting state, so with many agents something is
# always done and the counter would be lit all the time. Dead pins are not
# live agents and do not count.

# Colours are themeable through @agent-status-color-{working,ask,done,wait,
# muted}. A value may be a tmux format (e.g. '#{@base0A}'), so it is expanded
# with #{E:} on every render: a theme switch recolours the bar on the next
# rebuild, and the collector forces one at least every ~10 seconds. An option
# that is unset or expands to nothing falls back to the default below.
STATUS_COLOR_DEFAULT_WORKING="yellow"
STATUS_COLOR_DEFAULT_ASK="magenta"
STATUS_COLOR_DEFAULT_DONE="green"
STATUS_COLOR_DEFAULT_WAIT="cyan"
STATUS_COLOR_DEFAULT_MUTED="default"

STATUS_COLOR_WORKING="$STATUS_COLOR_DEFAULT_WORKING"
STATUS_COLOR_ASK="$STATUS_COLOR_DEFAULT_ASK"
STATUS_COLOR_DONE="$STATUS_COLOR_DEFAULT_DONE"
STATUS_COLOR_WAIT="$STATUS_COLOR_DEFAULT_WAIT"
STATUS_COLOR_MUTED="$STATUS_COLOR_DEFAULT_MUTED"
# Set when the jump chord (@agent-snipe-key) is on: each tag then underlines
# the key that jumps to it.
STATUS_SNIPE_KEY=""
# Background tint for the tag of the agent whose pane the viewing client has
# focused (@agent-status-color-active). Off when unset: no default suits every
# theme.
STATUS_COLOR_ACTIVE=""
# Set when a previous/next key is on, with the panes the cycle was last built
# from (see pins_store_cycle).
STATUS_CYCLE_KEYS=""
STATUS_CYCLE_PANES=""

# One tmux round-trip for all colours, the chord key and the cycle state.
load_status_colors() {
    local raw="" working="" ask="" done="" wait="" muted="" snipe="" active="" cycle_keys="" cycle_panes=""
    raw=$(tmux display-message -p \
        '#{E:@agent-status-color-working}|#{E:@agent-status-color-ask}|#{E:@agent-status-color-done}|#{E:@agent-status-color-wait}|#{E:@agent-status-color-muted}|#{@agent-snipe-key}|#{E:@agent-status-color-active}|#{@agent-prev-key}#{@agent-next-key}|#{@agent-cycle-panes}' \
        2>/dev/null || true)
    IFS='|' read -r working ask done wait muted snipe active cycle_keys cycle_panes <<< "$raw"
    STATUS_SNIPE_KEY="$snipe"
    STATUS_COLOR_ACTIVE="$active"
    STATUS_CYCLE_KEYS="$cycle_keys"
    STATUS_CYCLE_PANES="$cycle_panes"

    STATUS_COLOR_WORKING="${working:-$STATUS_COLOR_DEFAULT_WORKING}"
    STATUS_COLOR_ASK="${ask:-$STATUS_COLOR_DEFAULT_ASK}"
    STATUS_COLOR_DONE="${done:-$STATUS_COLOR_DEFAULT_DONE}"
    STATUS_COLOR_WAIT="${wait:-$STATUS_COLOR_DEFAULT_WAIT}"
    STATUS_COLOR_MUTED="${muted:-$STATUS_COLOR_DEFAULT_MUTED}"
}

# Per-state tmux style prefix. Muted covers dead pins and the overflow count.
agent_status_style() {
    case "$1" in
        working) echo "#[fg=$STATUS_COLOR_WORKING]" ;;
        ask)     echo "#[fg=$STATUS_COLOR_ASK,bold]" ;;
        wait)    echo "#[fg=$STATUS_COLOR_WAIT]" ;;
        dead)    echo "#[fg=$STATUS_COLOR_MUTED]" ;;
        *)       echo "#[fg=$STATUS_COLOR_DONE]" ;;
    esac
}

# Per-state mark appended to the tag. Working and waiting agents stay bare so
# the two states that need you stand out without reading colour.
agent_status_mark() {
    case "$1" in
        ask)  echo "?" ;;
        done) echo "✓" ;;
        *)    echo "" ;;
    esac
}

# agent_status_tag <tag> <hint> — the tag with its jump key underlined: the
# first character that matches it, or the key appended when the tag has none.
agent_status_tag() {
    local tag="$1" hint="$2" lower i
    if [ -z "$hint" ] || [ -z "$STATUS_SNIPE_KEY" ]; then
        printf '%s' "$tag"
        return 0
    fi
    lower="${tag,,}"
    for (( i = 0; i < ${#lower}; i++ )); do
        if [ "${lower:i:1}" = "$hint" ]; then
            printf '%s#[underscore]%s#[nounderscore]%s' "${tag:0:i}" "${tag:i:1}" "${tag:i+1}"
            return 0
        fi
    done
    printf '%s#[underscore]%s#[nounderscore]' "$tag" "$hint"
}

# render_status_summary [pane_id<TAB>state ...]
# One tag per pinned agent, in pin order, plus the total live-agent count.
render_status_summary() {
    load_status_colors

    local resolved=()
    mapfile -t resolved < <(printf '%s\n' "$@" | pins_render_specs)

    # pins_render_specs reports the unpinned overflow; only its ask alert is
    # used here. The counter itself is the total of live agents given to us.
    local overflow=0 alert=0
    IFS=':' read -r overflow alert <<< "${resolved[0]:-0:0}"
    local total=0 agent
    for agent in "$@"; do
        [ -n "${agent%%$'\t'*}" ] && total=$((total + 1))
    done

    # Two spaces between tags; a wider gap before the overflow count so the
    # watchlist and the counter read as two separate things.
    local out="" spec tag state hint pane active_style
    local cycle=()
    local i=1
    while (( i < ${#resolved[@]} )); do
        spec="${resolved[$i]}"
        i=$((i + 1))
        [ -n "$spec" ] || continue
        IFS=':' read -r tag state hint pane <<< "$spec"
        [ "$state" = "dead" ] || cycle+=("$pane")
        [ -n "$out" ] && out+="  "
        # tmux expands #() output on every draw, per client, so the tint
        # follows that client's focused pane at once, with no re-render.
        active_style=""
        if [ -n "$STATUS_COLOR_ACTIVE" ] && [ -n "$pane" ]; then
            active_style="#{?#{==:#{pane_id},${pane}},#[bg=${STATUS_COLOR_ACTIVE}],}"
        fi
        out+="${active_style}$(agent_status_style "$state")$(agent_status_tag "$tag" "$hint")$(agent_status_mark "$state")#[default]"
    done

    if (( total > 0 )); then
        local overflow_style="#[fg=$STATUS_COLOR_MUTED]"
        (( alert )) && overflow_style="#[fg=$STATUS_COLOR_ASK]"
        [ -n "$out" ] && out+="   "
        out+="${overflow_style}·${total}#[default]"
    fi

    # Keep the previous/next keys on the live pins, only when they changed.
    if [ -n "$STATUS_CYCLE_KEYS" ] && [ "${cycle[*]}" != "$STATUS_CYCLE_PANES" ]; then
        pins_store_cycle "${cycle[@]}"
    fi

    printf '%s\n' "$out"
}

# write_status_summary_cache <working> <waiting> <done> <total> [pane_id<TAB>state ...]
# The counts feed the counts file (used for done-notification diffing); the
# agents feed the rendered cache. The cache is a single pre-rendered line —
# nothing on the bar depends on the clock, so there is nothing to pick between.
write_status_summary_cache() {
    local working="$1"
    local waiting="$2"
    local done="$3"
    local total_agents="$4"
    shift 4

    printf '%s\n' "$working:$waiting:$done:$total_agents" > "${STATUS_LINE_COUNTS_FILE}.tmp"
    mv -f "${STATUS_LINE_COUNTS_FILE}.tmp" "$STATUS_LINE_COUNTS_FILE"
    render_status_summary "$@" > "${STATUS_LINE_CACHE_FILE}.tmp"
    mv -f "${STATUS_LINE_CACHE_FILE}.tmp" "$STATUS_LINE_CACHE_FILE"
}
