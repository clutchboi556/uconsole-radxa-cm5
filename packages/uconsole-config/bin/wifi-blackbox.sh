#!/bin/bash
# wifi-blackbox -- passive recorder for wlan0 association/scan failures.
# Writes everything to one file so a post-incident read needs no correlation.
# STRICTLY PASSIVE: nmcli monitor + iw event are netlink listeners, and the
# sampler uses --rescan no, so nothing here ever asks the radio to do anything.

DEV=wlan0
LOG=/var/log/wifi-blackbox.log
NMLOG=/var/log/dinit/NetworkManager.log
MAXBYTES=$((10 * 1024 * 1024))
KEEPLINES=4000
SAMPLE=15

# No RTC on this box: the clock is bogus until ntpd lands, so every line also
# carries monotonic uptime. That is what lets you pin a reboot in the timeline.
stamp() { printf '%s u%.0f' "$(date '+%F %T')" "$(cut -d' ' -f1 /proc/uptime)"; }

say() { printf '%s %-5s %s\n' "$(stamp)" "$1" "$2" >>"$LOG"; }

# Prefix an arbitrary stream. stdbuf keeps it line-live instead of block-buffered.
tag() {
    local t=$1
    while IFS= read -r line; do
        [ -n "$line" ] || continue
        printf '%s %-5s %s\n' "$(stamp)" "$t" "$line" >>"$LOG"
    done
}

trim() {
    local f=$1 sz
    sz=$(stat -c %s "$f" 2>/dev/null) || return 0
    [ "${sz:-0}" -gt "$MAXBYTES" ] || return 0
    # Rewrite in place rather than unlink -- dinit and our own tag() hold this
    # file open in append mode, so truncate+refill keeps their fds valid.
    tail -n "$KEEPLINES" "$f" >"$f.trim" 2>/dev/null && cat "$f.trim" >"$f"
    rm -f "$f.trim"
    printf '%s %-5s %s\n' "$(stamp)" "TRIM" "trimmed $f to last $KEEPLINES lines" >>"$LOG"
}

# --- supervised passive listeners -------------------------------------------
# Both die when NetworkManager or the interface goes away; respawn them.

nm_stream() {
    while :; do
        stdbuf -oL nmcli monitor 2>&1 | tag NM
        say SUPV "nmcli monitor exited -- respawning in 5s"
        sleep 5
    done
}

iw_stream() {
    while :; do
        stdbuf -oL iw event -t 2>&1 | tag IW
        say SUPV "iw event exited -- respawning in 5s"
        sleep 5
    done
}

# --- periodic state sample ---------------------------------------------------
# The point of this is the trap state: which profiles may autoconnect, whether
# the DEVICE itself is blocked, and how many BSSes are actually in NM's cache.

last=""
sample() {
    local link freq sig bssid nmstate nmconn devauto profiles bsscount rfk

    if link=$(iw dev "$DEV" link 2>/dev/null) && [ "${link:0:9}" != "Not conne" ]; then
        bssid=$(awk '/^Connected to/{print $3}' <<<"$link")
        freq=$(awk '/freq:/{print $2}' <<<"$link")
        sig=$(awk '/signal:/{print $2}' <<<"$link")
    else
        bssid=- ; freq=- ; sig=-
    fi

    nmstate=$(nmcli -t -g GENERAL.STATE dev show "$DEV" 2>/dev/null)
    nmconn=$(nmcli -t -g GENERAL.CONNECTION dev show "$DEV" 2>/dev/null)
    devauto=$(nmcli -t -g GENERAL.AUTOCONNECT dev show "$DEV" 2>/dev/null)

    # The normal and -pinned profiles carry the same SSID; which one may autoconnect is the
    # single most load-bearing fact in every incident so far.
    profiles=$(nmcli -t -f TYPE,NAME,AUTOCONNECT,AUTOCONNECT-PRIORITY con show 2>/dev/null \
               | awk -F: '$1 == "802-11-wireless" {printf "%s=%s/%s ", $2, $3, $4}')

    # --rescan no reads NM's cache only. This is literally what the tray shows,
    # so "AP list emptied and never refilled" shows up here as bss=0.
    bsscount=$(nmcli -t -f BSSID dev wifi list --rescan no 2>/dev/null | grep -c .)

    rfk=$(rfkill list wlan 2>/dev/null | awk -F': ' '/Soft/{s=$2} /Hard/{h=$2} END{print "soft="s",hard="h}')

    local now="state=$nmstate conn=$nmconn devauto=$devauto ${profiles}bss=$bsscount $rfk bssid=$bssid freq=$freq sig=$sig"

    # Log every change immediately; log an unchanged line only once a minute so
    # a quiet week does not bury the interesting minute.
    if [ "$now" != "$last" ]; then
        say STATE "$now"
        last=$now
    elif [ $((SECONDS % 60)) -lt "$SAMPLE" ]; then
        say .     "$now"
    fi
}

say BOOT "wifi-blackbox started (dev=$DEV pid=$$)"
nm_stream & iw_stream &
# Clear the trap first: 'kill 0' signals us too, and re-entering the handler
# recursed until bash segfaulted on every stop (crash-notify, 2026-09-15..20).
trap 'trap - EXIT INT TERM; kill 0' EXIT INT TERM

while :; do
    sample
    trim "$LOG"
    [ -f "$NMLOG" ] && trim "$NMLOG"
    sleep "$SAMPLE"
done
