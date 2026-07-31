#!/bin/sh
# uConsole backlight idle saver.
# Turns the BACKLIGHT off after inactivity, restores it on activity.
# Touches ONLY the backlight brightness (OCP8178), NEVER the DSI panel / DPMS,
# because the CWU50 panel wedges if it is ever slept/woken. Idle time comes from
# the X screensaver extension (xssidle); brightness is set via the NOPASSWD sudo
# helper /usr/local/bin/set-backlight (reliable regardless of sysfs perms).
BL=/sys/class/backlight/backlight
IDLE=/usr/local/bin/xssidle
SET="sudo -n /usr/local/bin/set-backlight"
TIMEOUT_MS=120000        # 2 min idle -> backlight off
POLL=4                   # seconds between checks
state=on
saved=5

[ -x "$IDLE" ] || exit 0

while :; do
    idle=$("$IDLE" 2>/dev/null) || { sleep "$POLL"; continue; }
    case "$idle" in ''|*[!0-9]*) sleep "$POLL"; continue;; esac

    if [ "$idle" -ge "$TIMEOUT_MS" ] && [ "$state" = on ]; then
        cur=$(cat "$BL/brightness" 2>/dev/null)
        if [ -n "$cur" ] && [ "$cur" -gt 0 ] 2>/dev/null; then saved=$cur; fi
        $SET 0
        state=off
    elif [ "$idle" -lt "$TIMEOUT_MS" ] && [ "$state" = off ]; then
        $SET "$saved"
        state=on
    fi
    sleep "$POLL"
done
