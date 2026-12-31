#!/usr/bin/env bash

# Pinned watchlist store.
#
# The status bar shows only the agents you pin, each as a short tag. Pins live
# in the global tmux option @agent-pins, so they last exactly as long as the
# tmux server: pane ids are recycled across restarts, and a persisted pin would
# latch onto an unrelated pane.
#
# One space-separated record per pin, in pin order:
#
#     <tag>:<pane_id>:<last_state>
#
# Order is append-on-pin and never re-sorted — where a tag sits is part of its
# identity, so re-sorting would force a re-read every glance. <last_state> is
# the last state seen while the pane was alive; it decides what happens when
# the pane dies (dropped if it finished, held dim otherwise).
#
# Each pin also has a jump key (its "hint"): the first character of its tag
# that no earlier pin holds, else the first free key of PINS_HINT_POOL. Hints
# are derived from pin order rather than stored, so a pin keeps its key until
# an earlier pin it collided with goes away. With @agent-snipe-key set, the
# key table PINS_SNIPE_TABLE binds every hint to a plain switch-client, rebuilt
# on each store write, so a jump runs no shell at all.

[[ -n "${_PINS_LIB_LOADED:-}" ]] && return 0
_PINS_LIB_LOADED=1

PINS_OPTION="@agent-pins"
PINS_TAG_MAX=5
PINS_HINT_POOL="asdfghjklqwertyuiopzxcvbnm0123456789"
PINS_SNIPE_TABLE="agent-snipe"
PINS_SNIPE_OPTION="@agent-snipe-key"

# pin_pick_hint <tag> <taken> — sets PIN_HINT to the jump key for a tag, given
# the keys already taken by earlier pins (a string of characters). Empty when
# every key is taken.
pin_pick_hint() {
    local tag="${1,,}" taken="$2" c i
    PIN_HINT=""
    for (( i = 0; i < ${#tag}; i++ )); do
        c="${tag:i:1}"
        [[ "$c" == [a-z0-9] ]] || continue
        if [[ "$taken" != *"$c"* ]]; then
            PIN_HINT="$c"
            return 0
        fi
    done
    for (( i = 0; i < ${#PINS_HINT_POOL}; i++ )); do
        c="${PINS_HINT_POOL:i:1}"
        if [[ "$taken" != *"$c"* ]]; then
            PIN_HINT="$c"
            return 0
        fi
    done
}

# pins_bind_snipe [tag<TAB>pane ...] — rebuild the jump table from the given
# pins, in pin order, in one tmux call. A no-op unless the chord is enabled.
pins_bind_snipe() {
    [ -n "$(tmux show-option -gqv "$PINS_SNIPE_OPTION" 2>/dev/null)" ] || return 0

    local args=() line tag pane taken="" i
    for (( i = 0; i < ${#PINS_HINT_POOL}; i++ )); do
        args+=(unbind-key -q -T "$PINS_SNIPE_TABLE" "${PINS_HINT_POOL:i:1}" ";")
    done
    for line in "$@"; do
        tag="${line%%$'\t'*}"
        pane="${line#*$'\t'}"
        pin_pick_hint "$tag" "$taken"
        [ -n "$PIN_HINT" ] || continue
        taken+="$PIN_HINT"
        args+=(bind-key -T "$PINS_SNIPE_TABLE" "$PIN_HINT" switch-client -t "$pane" ";")
    done
    unset 'args[${#args[@]}-1]'
    tmux "${args[@]}" >/dev/null 2>&1 || true
}

# pins_store_cycle <pane_id ...> — store where the previous/next keys go, given
# the live pinned panes in pin order. Each option is a tmux format that maps
# the current pane to its neighbour, wrapping at the ends; from any other pane,
# next is the first pin and previous the last. The key bindings expand it
# inside tmux, so a jump runs no shell. No panes clears all three options.
PINS_CYCLE_OPTION="@agent-cycle-panes"
pins_store_cycle() {
    local n=$# i pane list="|" next="" prev=""
    local panes=("$@")

    if (( n == 0 )); then
        tmux set-option -gu "$PINS_CYCLE_OPTION" ";" \
            set-option -gu @agent-cycle-next ";" \
            set-option -gu @agent-cycle-prev >/dev/null 2>&1 || true
        return 0
    fi

    # One flat conditional per pin: tmux limits how deep formats may nest.
    for (( i = 0; i < n; i++ )); do
        pane="${panes[i]}"
        list+="$pane|"
        next+="#{?#{==:#{pane_id},$pane},${panes[(i + 1) % n]},}"
        prev+="#{?#{==:#{pane_id},$pane},${panes[(i + n - 1) % n]},}"
    done
    local pinned="#{m:*|#{pane_id}|*,$list}"
    tmux set-option -g "$PINS_CYCLE_OPTION" "$*" ";" \
        set-option -g @agent-cycle-next "#{?$pinned,$next,${panes[0]}}" ";" \
        set-option -g @agent-cycle-prev "#{?$pinned,$prev,${panes[n - 1]}}" >/dev/null 2>&1 || true
}

# One "tag<TAB>pane_id<TAB>last_state" line per pin, in pin order.
pins_read() {
    local raw record rest
    raw=$(tmux show-option -gqv "$PINS_OPTION" 2>/dev/null || echo "")
    for record in $raw; do
        [[ "$record" == *:*:* ]] || continue
        rest="${record#*:}"
        printf '%s\t%s\t%s\n' "${record%%:*}" "${rest%%:*}" "${rest#*:}"
    done
}

# Replace the store with the "tag<TAB>pane_id<TAB>last_state" lines on stdin.
pins_write() {
    local records=() targets=() tag pane state
    while IFS=$'\t' read -r tag pane state; do
        [ -n "$tag" ] && [ -n "$pane" ] || continue
        records+=("${tag}:${pane}:${state}")
        targets+=("${tag}"$'\t'"${pane}")
    done

    if (( ${#records[@]} == 0 )); then
        tmux set-option -gu "$PINS_OPTION" >/dev/null 2>&1 || true
    else
        tmux set-option -gq "$PINS_OPTION" "${records[*]}" >/dev/null 2>&1 || true
    fi
    pins_bind_snipe "${targets[@]}"
}

# Rebuild the jump table from the current store (plugin load).
pins_bind_snipe_current() {
    local targets=() tag pane state
    while IFS=$'\t' read -r tag pane state; do
        [ -n "$tag" ] && targets+=("${tag}"$'\t'"${pane}")
    done < <(pins_read)
    pins_bind_snipe "${targets[@]}"
}

# Tag currently pinned to a pane, if any.
pin_tag_for() {
    local wanted="$1" tag pane state
    while IFS=$'\t' read -r tag pane state; do
        if [ "$pane" = "$wanted" ]; then
            printf '%s\n' "$tag"
            return 0
        fi
    done < <(pins_read)
    return 1
}

# Tags are 1-5 characters with no whitespace and no ":" (the record separator).
pin_tag_valid() {
    local tag="$1"
    [ -n "$tag" ] || return 1
    (( ${#tag} <= PINS_TAG_MAX )) || return 1
    [[ "$tag" != *[[:space:]:]* ]]
}

# Strip trailing dots, so "0037.run" cut short reads "0037", not "0037.".
_pin_trim_dots() {
    local s="$1"
    while [[ "$s" == *. ]]; do
        s="${s%.}"
    done
    printf '%s\n' "$s"
}

# pin_derive_tag <agent_name> <window_name> <session_name> <pane_id>
# Tag to prefill the pin prompt with for an unpinned row: the agent session's
# own name (Claude's /rename) trimmed to five characters, else the window name
# trimmed to three, falling back to the session name. If another pane already
# holds that, the first free of base2..base9 instead (the base cut to four
# characters so the variant still fits), so Enter on the prefill pins even when
# several agents share a name. If all are taken, the bare base, and pin_set's
# rejection reports it.
pin_derive_tag() {
    local agent_name="$1"
    local window_name="$2"
    local session_name="$3"
    local pane_id="${4:-}"
    local base stem
    local -A held=()
    local tag pane state n

    base="${agent_name//[[:space:]:]/}"
    base=$(_pin_trim_dots "${base:0:PINS_TAG_MAX}")

    if [ -z "$base" ]; then
        base="$window_name"
        [ -n "$base" ] || base="$session_name"
        base="${base//[[:space:]:]/}"
        base="${base:0:3}"
    fi

    if [ -n "$base" ]; then
        while IFS=$'\t' read -r tag pane state; do
            [ -n "$tag" ] && [ "$pane" != "$pane_id" ] && held[$tag]=1
        done < <(pins_read)

        if [ -n "${held[$base]:-}" ]; then
            stem=$(_pin_trim_dots "${base:0:PINS_TAG_MAX-1}")
            for n in 2 3 4 5 6 7 8 9; do
                if [ -z "${held[$stem$n]:-}" ]; then
                    printf '%s\n' "$stem$n"
                    return 0
                fi
            done
        fi
    fi
    printf '%s\n' "$base"
}

# pin_set <pane_id> <tag> — pin, or rename an existing pin. Fails if another
# pane already holds the tag.
pin_set() {
    local pane_id="$1"
    local tag="$2"
    local records=() replaced=0
    local rtag rpane rstate

    while IFS=$'\t' read -r rtag rpane rstate; do
        [ -n "$rtag" ] || continue
        if [ "$rtag" = "$tag" ] && [ "$rpane" != "$pane_id" ]; then
            return 1
        fi
        if [ "$rpane" = "$pane_id" ]; then
            records+=("${tag}"$'\t'"${rpane}"$'\t'"${rstate}")
            replaced=1
        else
            records+=("${rtag}"$'\t'"${rpane}"$'\t'"${rstate}")
        fi
    done < <(pins_read)

    (( replaced )) || records+=("${tag}"$'\t'"${pane_id}"$'\t')

    printf '%s\n' "${records[@]}" | pins_write
}

pin_remove() {
    local pane_id="$1"
    local records=() rtag rpane rstate

    while IFS=$'\t' read -r rtag rpane rstate; do
        [ -n "$rtag" ] || continue
        [ "$rpane" = "$pane_id" ] && continue
        records+=("${rtag}"$'\t'"${rpane}"$'\t'"${rstate}")
    done < <(pins_read)

    if (( ${#records[@]} == 0 )); then
        printf '' | pins_write
    else
        printf '%s\n' "${records[@]}" | pins_write
    fi
}

# Resolve the watchlist against the agents that currently exist.
#
# Reads "pane_id<TAB>state" lines on stdin — every tracked agent, in any order.
# Writes "<overflow>:<alert>" as the first line, then one "tag:state:hint:pane" spec
# per visible pin, in pin order. State is the live state, or "dead" for a pinned
# pane that is gone but was not finished. Prunes and refreshes the store as a
# side effect, so a pin that finished and vanished disappears on its own.
pins_render_specs() {
    local -A live_state=()
    local -A pinned=()
    local pane state tag last taken=""
    local specs=() records=()
    local dirty=0 overflow=0 alert=0

    while IFS=$'\t' read -r pane state; do
        [ -n "$pane" ] || continue
        live_state[$pane]="$state"
    done

    while IFS=$'\t' read -r tag pane last; do
        [ -n "$tag" ] || continue
        pinned[$pane]=1
        state="${live_state[$pane]:-}"
        if [ -z "$state" ] && [ "$last" = "done" ]; then
            # Finished and gone: the pin has served its purpose.
            dirty=1
            continue
        fi
        # Hints follow the surviving pins, matching the rebuilt jump table.
        pin_pick_hint "$tag" "$taken"
        taken+="$PIN_HINT"
        if [ -n "$state" ]; then
            [ "$state" != "$last" ] && dirty=1
            specs+=("${tag}:${state}:${PIN_HINT}:${pane}")
            records+=("${tag}"$'\t'"${pane}"$'\t'"${state}")
        else
            specs+=("${tag}:dead:${PIN_HINT}:${pane}")
            records+=("${tag}"$'\t'"${pane}"$'\t'"${last}")
        fi
    done < <(pins_read)

    for pane in "${!live_state[@]}"; do
        [ -n "${pinned[$pane]:-}" ] && continue
        overflow=$((overflow + 1))
        case "${live_state[$pane]}" in
            ask) alert=1 ;;
        esac
    done

    if (( dirty )); then
        if (( ${#records[@]} == 0 )); then
            printf '' | pins_write
        else
            printf '%s\n' "${records[@]}" | pins_write
        fi
    fi

    printf '%s:%s\n' "$overflow" "$alert"
    (( ${#specs[@]} )) && printf '%s\n' "${specs[@]}"
    return 0
}
