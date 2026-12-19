#!/bin/sh
# Reports an agent's state to the damson pane it runs in:
#   damson-agent-report <running|waiting|idle|completed|failed|unknown|clear> [--json]
#
# Installed by Damson (Settings → Agents) as a lifecycle hook for Codex and Antigravity.
# A hook's stdout belongs to the agent — Codex adds it to the model's context, Antigravity
# parses it as JSON — so the report goes to the terminal device, never to stdout.
# `--json` prints the empty JSON object Antigravity expects back. Always exits 0: a status
# badge must never be the reason a turn fails.
state=${1:-unknown}

dev=
if ( : >/dev/tty ) 2>/dev/null; then
    dev=/dev/tty
else
    # No controlling terminal (the agent started the hook in its own session): use the
    # terminal of the nearest ancestor that has one — the agent itself.
    pid=$PPID
    hops=0
    while [ "${pid:-0}" -gt 1 ] && [ "$hops" -lt 8 ]; do
        t=$(ps -o tty= -p "$pid" 2>/dev/null | tr -d ' ')
        case $t in
            '' | '?' | '??') ;;
            *) if [ -w "/dev/$t" ]; then dev=/dev/$t; break; fi ;;
        esac
        pid=$(ps -o ppid= -p "$pid" 2>/dev/null | tr -d ' ')
        hops=$((hops + 1))
    done
fi

if [ -n "$dev" ]; then
    if [ -n "$TMUX" ]; then
        printf '\033Ptmux;\033\033]777;damson;agent;%s\007\033\\' "$state" >"$dev" 2>/dev/null
    else
        printf '\033]777;damson;agent;%s\007' "$state" >"$dev" 2>/dev/null
    fi
fi

if [ "$2" = "--json" ]; then printf '{}\n'; fi
exit 0
