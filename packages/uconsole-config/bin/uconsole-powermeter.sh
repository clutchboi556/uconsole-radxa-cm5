#!/bin/bash
# uconsole-powermeter.sh -- measure real power draw per tuning lever.
#
# The AXP221 reports battery voltage and current, so draw can be measured
# directly instead of guessed:  P(mW) = (voltage_now/1e6) * (|current_now|/1e6) * 1000
#
# MUST be run on BATTERY.  On AC, current_now is the CHARGE current, which says
# nothing about consumption (and is positive rather than negative).
#
# Every lever it touches is saved up-front and restored by an EXIT trap, so a
# Ctrl-C or an SSH drop cannot strand the machine in a test configuration.

set -u

BAT=/sys/class/power_supply/axp20x-battery
AC=/sys/class/power_supply/axp22x-ac
BL=/sys/class/backlight/backlight
P0=/sys/devices/system/cpu/cpufreq/policy0    # 4x A55
P4=/sys/devices/system/cpu/cpufreq/policy4    # 2x A76

SETTLE=${SETTLE:-5}       # seconds to discard after changing a lever
DURATION=${DURATION:-20}  # seconds of sampling per data point
INTERVAL=1

die() { echo "ERROR: $*" >&2; exit 1; }

[ -r "$BAT/current_now" ] || die "no battery current sensor at $BAT"
[ "$(cat $AC/online 2>/dev/null)" = "0" ] || die "ON AC POWER -- unplug the charger. On AC, current_now is charge current, not consumption."

# ---------- save state for restore ----------
ORIG_BL=$(cat $BL/brightness 2>/dev/null)
ORIG_GOV0=$(cat $P0/scaling_governor 2>/dev/null)
ORIG_GOV4=$(cat $P4/scaling_governor 2>/dev/null)
ORIG_MAX0=$(cat $P0/scaling_max_freq 2>/dev/null)
ORIG_MAX4=$(cat $P4/scaling_max_freq 2>/dev/null)
ORIG_A76_ONLINE=$(cat /sys/devices/system/cpu/cpu4/online 2>/dev/null)
ORIG_PS=$(iw dev wlan0 get power_save 2>/dev/null | grep -o "on\|off" | head -1)

restore() {
	echo
	echo "--- restoring original state ---"
	[ -n "${ORIG_BL:-}" ]   && echo "$ORIG_BL"   > $BL/brightness 2>/dev/null
	[ -n "${ORIG_GOV0:-}" ] && echo "$ORIG_GOV0" > $P0/scaling_governor 2>/dev/null
	[ -n "${ORIG_GOV4:-}" ] && echo "$ORIG_GOV4" > $P4/scaling_governor 2>/dev/null
	[ -n "${ORIG_MAX0:-}" ] && echo "$ORIG_MAX0" > $P0/scaling_max_freq 2>/dev/null
	[ -n "${ORIG_MAX4:-}" ] && echo "$ORIG_MAX4" > $P4/scaling_max_freq 2>/dev/null
	for c in 4 5; do echo 1 > /sys/devices/system/cpu/cpu$c/online 2>/dev/null; done
	[ "${ORIG_PS:-}" = "on" ] && iw dev wlan0 set power_save on 2>/dev/null
	[ "${ORIG_PS:-}" = "off" ] && iw dev wlan0 set power_save off 2>/dev/null
	echo "restored: backlight=$ORIG_BL gov=$ORIG_GOV0/$ORIG_GOV4 max4=$ORIG_MAX4 a76_online=1 wifi_ps=${ORIG_PS:-?}"
}
trap restore EXIT INT TERM

# ---------- measurement ----------
# Prints: mean_mW min_mW max_mW stddev_mW n
sample() {
	local n=$1 out=""
	for _ in $(seq 1 "$n"); do
		local v i
		v=$(cat $BAT/voltage_now 2>/dev/null)
		i=$(cat $BAT/current_now 2>/dev/null)
		[ -n "$v" ] && [ -n "$i" ] && out+="$v $i"$'\n'
		sleep $INTERVAL
	done
	printf '%s' "$out" | awk '
		{ i = $2 < 0 ? -$2 : $2; mw = ($1/1e6) * (i/1e6) * 1000; s+=mw; ss+=mw*mw; n++;
		  if (n==1 || mw<min) min=mw; if (n==1 || mw>max) max=mw }
		END { if (n==0) { print "0 0 0 0 0"; exit }
		      m=s/n; sd=(n>1)? sqrt((ss/n)-(m*m)) : 0
		      printf "%.0f %.0f %.0f %.0f %d\n", m, min, max, sd, n }'
}

measure() {
	local label="$1"
	printf "  %-34s " "$label"
	sleep "$SETTLE"
	read -r mean min max sd n < <(sample "$DURATION")
	printf "%6s mW   (min %s / max %s, sd %s, n=%s)\n" "$mean" "$min" "$max" "$sd" "$n"
	RESULTS+=("$mean|$label")
}

RESULTS=()

echo "=============================================="
echo " uConsole power measurement"
echo " settle=${SETTLE}s  sample=${DURATION}s  battery=$(cat $BAT/capacity)%"
echo "=============================================="
echo
echo "NOTE: SSH/WiFi traffic adds a roughly constant offset; compare"
echo "      values against each other, not against an absolute ideal."
echo

echo "[1] BASELINE (current settings, idle)"
measure "as-configured"
echo

echo "[2] BACKLIGHT sweep (governor/cores untouched)"
for b in 0 2 4 6 9; do
	echo "$b" > $BL/brightness 2>/dev/null
	measure "backlight=$b"
done
echo "$ORIG_BL" > $BL/brightness 2>/dev/null
echo

echo "[3] A76 BIG CORES online vs offline"
for c in 4 5; do echo 1 > /sys/devices/system/cpu/cpu$c/online 2>/dev/null; done
measure "A76 online (2 cores)"
for c in 4 5; do echo 0 > /sys/devices/system/cpu/cpu$c/online 2>/dev/null; done
measure "A76 OFFLINE (parked)"
for c in 4 5; do echo 1 > /sys/devices/system/cpu/cpu$c/online 2>/dev/null; done
echo

echo "[4] A76 max-freq cap (schedutil)"
echo schedutil > $P4/scaling_governor 2>/dev/null
echo "$ORIG_MAX4" > $P4/scaling_max_freq 2>/dev/null
measure "A76 max=$(( ORIG_MAX4/1000 ))MHz (current)"
MINF4=$(cat $P4/cpuinfo_min_freq 2>/dev/null)
echo "$MINF4" > $P4/scaling_max_freq 2>/dev/null
measure "A76 max=$(( MINF4/1000 ))MHz (floor)"
echo "$ORIG_MAX4" > $P4/scaling_max_freq 2>/dev/null
echo

echo "[5] GOVERNOR (idle behaviour)"
for g in powersave schedutil performance; do
	if grep -qw "$g" $P0/scaling_available_governors 2>/dev/null; then
		echo "$g" > $P0/scaling_governor 2>/dev/null
		echo "$g" > $P4/scaling_governor 2>/dev/null
		measure "governor=$g"
	fi
done
echo "$ORIG_GOV0" > $P0/scaling_governor 2>/dev/null
echo "$ORIG_GOV4" > $P4/scaling_governor 2>/dev/null
echo

echo "[6] WiFi power_save"
if command -v iw >/dev/null 2>&1; then
	iw dev wlan0 set power_save off 2>/dev/null; measure "wifi power_save=off"
	iw dev wlan0 set power_save on  2>/dev/null; measure "wifi power_save=on"
fi
echo

echo "=============================================="
echo " SUMMARY (sorted, lowest draw first)"
echo "=============================================="
printf '%s\n' "${RESULTS[@]}" | sort -t'|' -k1 -n | awk -F'|' '{ printf "  %6s mW   %s\n", $1, $2 }'
BASE=$(printf '%s\n' "${RESULTS[@]}" | grep 'as-configured' | cut -d'|' -f1)
echo
echo "  baseline (as-configured) = ${BASE} mW"
echo "  battery now = $(cat $BAT/capacity)%"
