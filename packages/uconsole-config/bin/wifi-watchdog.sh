#!/bin/bash
# wifi-watchdog -- reset the MT7961 when it goes mute.
#
# The signature, caught by wifi-blackbox on 2026-09-20: NM keeps activating
# `home`, each attempt fails in ~20 s, and the radio emits NOTHING -- no scan,
# no authenticate, no associate -- for 15 minutes. A healthy radio that is
# merely out of range still scans (NM scans every 10-120 s while disconnected),
# so "not connected AND no radio activity" separates a wedged chip from bad RF.
#
# Resets (via wifi-reset) only when ALL of these hold:
#   - wlan0 has been unconnected for NEED seconds (or has vanished)
#   - Wi-Fi is enabled in NM, not rfkilled, and the device may autoconnect --
#     a deliberate "off" or "disconnect" is left alone
#   - the repeater is down (uc-repeater owns the radio while it is up)
#   - no scan/auth/assoc event from the kernel for NEED seconds
#   - a scan we trigger ourselves produces no scan event within PROBE_WAIT
# NEED is MUTE_SECS normally, FAST_SECS just after Wi-Fi is switched on -- so
# the bar switch does a real reset when the chip is what's broken.
# At most MAX_RESETS per hour; after that it stops and says "reboot".

# Overridable so the trip logic can be exercised against a fake device and a
# no-op reset without ever touching the real radio.
DEV=${WDOG_DEV:-wlan0}
LOG=${WDOG_LOG:-/var/log/wifi-watchdog.log}
RUN=${WDOG_RUN:-/run/wifi-watchdog}
RESET=${WDOG_RESET:-/usr/local/bin/wifi-reset}
MUTE_SECS=${WDOG_MUTE:-180}
FAST_SECS=${WDOG_FAST:-30}
PROBE_WAIT=20
TICK=5
MAX_RESETS=3
MAXBYTES=$((1024 * 1024))

stamp() { printf '%s u%.0f' "$(date '+%F %T')" "$(cut -d' ' -f1 /proc/uptime)"; }
say() { printf '%s WDOG  %s\n' "$(stamp)" "$*" >>"$LOG"; }
up() { cut -d. -f1 /proc/uptime; }

notify() {
	[ -S /run/user/1000/bus ] || return 0
	sudo -u "#1000" env DBUS_SESSION_BUS_ADDRESS=unix:path=/run/user/1000/bus \
		notify-send -u critical -a Wi-Fi -i network-wireless-offline "$1" "$2" \
		>/dev/null 2>&1 || :
}

# Every kernel sign of life from the radio stamps $RUN/last-radio (monotonic).
radio_listener() {
	while :; do
		stdbuf -oL iw event 2>/dev/null | while IFS= read -r line; do
			case $line in
			*scan*|*auth*|*assoc*|*connected*|*"new station"*) up >"$RUN/last-radio" ;;
			esac
		done
		sleep 2
	done
}

last_radio() { cat "$RUN/last-radio" 2>/dev/null || echo 0; }

# Ask the chip to scan and see whether it answers. A refusal (EBUSY) is fine if
# a scan really is running -- that scan still finishes within ~8 s and stamps
# last-radio. A wedged chip produces no event either way.
probe() {
	local before t
	before=$(last_radio)
	iw dev "$DEV" scan trigger >/dev/null 2>&1
	for ((t = 0; t < PROBE_WAIT; t++)); do
		sleep 1
		[ "$(last_radio)" != "$before" ] && return 0
	done
	return 1
}

eligible() {
	[ "$(nmcli -t -f WIFI general 2>/dev/null)" = enabled ] || return 1
	rfkill list wlan 2>/dev/null | grep -q 'blocked: yes' && return 1
	/usr/local/bin/uc-repeater state 2>/dev/null | grep -qx up && return 1
	# `dev disconnect` clears this -- a user who disconnected meant it.
	# A missing wlan0 is exactly what we are here to fix, so it passes.
	[ -e "/sys/class/net/$DEV" ] || return 0
	[ "$(nmcli -g GENERAL.AUTOCONNECT dev show "$DEV" 2>/dev/null)" = yes ]
}

connected() { nmcli -g GENERAL.STATE dev show "$DEV" 2>/dev/null | grep -q '^100 '; }

mkdir -p "$RUN"
up >"$RUN/last-radio"
if [ "$(stat -c %s "$LOG" 2>/dev/null || echo 0)" -gt "$MAXBYTES" ]; then
	tail -n 2000 "$LOG" >"$LOG.trim" && cat "$LOG.trim" >"$LOG"; rm -f "$LOG.trim"
fi
say "started (pid=$$ mute=${MUTE_SECS}s fast=${FAST_SECS}s max=$MAX_RESETS/h)"
radio_listener &
# Clear the trap first: 'kill 0' signals us too, and re-entering the handler
# recurses until bash segfaults (wifi-blackbox has done this on every stop).
trap 'trap - EXIT INT TERM; kill 0' EXIT INT TERM

bad_since="" need=$MUTE_SECS was_off=0 gave_up=0 resets=()

while sleep "$TICK"; do
	now=$(up)

	if connected; then
		[ -n "$bad_since" ] && say "connected again after $((now - bad_since))s"
		bad_since="" need=$MUTE_SECS gave_up=0
		continue
	fi

	if ! eligible; then
		[ "$(nmcli -t -f WIFI general 2>/dev/null)" = enabled ] || was_off=1
		bad_since="" need=$MUTE_SECS
		continue
	fi

	if [ "$was_off" = 1 ]; then
		was_off=0 bad_since=$now need=$FAST_SECS
		say "Wi-Fi switched on -- expecting radio activity within ${FAST_SECS}s"
	fi
	[ -n "$bad_since" ] || { bad_since=$now; say "not connected -- watching"; }

	quiet=$((now - $(last_radio)))
	[ $((now - bad_since)) -ge "$need" ] && [ "$quiet" -ge "$need" ] || continue
	[ "$gave_up" = 1 ] && continue

	say "radio silent ${quiet}s while unconnected -- probing with our own scan"
	if probe; then
		say "probe answered -- radio alive, not resetting (bad RF, not a wedge)"
		need=$MUTE_SECS
		continue
	fi

	recent=()
	for t in "${resets[@]}"; do [ $((now - t)) -lt 3600 ] && recent+=("$t"); done
	resets=("${recent[@]}")
	if [ "${#resets[@]}" -ge "$MAX_RESETS" ]; then
		say "GIVING UP -- $MAX_RESETS resets in the last hour did not help; reboot needed"
		notify "Wi-Fi is wedged" "$MAX_RESETS automatic resets failed -- reboot to recover"
		gave_up=1
		continue
	fi

	say "probe unanswered -- chip is mute; resetting (#$((${#resets[@]} + 1)) this hour)"
	resets+=("$now")
	WIFI_RESET_BY=wifi-watchdog "$RESET"
	say "wifi-reset exited $?"
	up >"$RUN/last-radio"
	bad_since=$(up) need=$MUTE_SECS
done
