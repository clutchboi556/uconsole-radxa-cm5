#!/bin/sh
/usr/bin/uconsole-cpu-tune.sh 2>/dev/null || true
# uConsole AC/battery power profile.
# Triggered by udev on power_supply changes and once at boot by dinit.
#
# REWRITTEN 2026-07-18 after measuring actual draw with uconsole-powermeter.sh
# (see [[uconsole-power-mgmt]] for the full table).  Measured, on battery, idle:
#
#   backlight 0..9 spans 1940 mW  <-- ~35% of total draw, THE dominant lever
#   governor performance->schedutil   -97 mW
#   A76 max-freq 1800 vs 1200 MHz    -40 mW  (inside the ~50 mW noise floor)
#   wifi power_save on vs off        +18 mW  (noise; and it adds latency)
#   A76 cores OFFLINED              +122 mW  (WORSE - never do this)
#
# So this script deliberately does NOT touch the backlight any more.  It used to
# dim one step on battery and stash the "pre-dim" level in a state file, which
# fought the user's own brightness keys: any manual change made on battery was
# clobbered by the stale stored value on the next plug/unplug.  Brightness is now
# owned entirely by xfce4-power-manager, which already implements
# master -> idle-dim -> DPMS-off and restores whatever level the user set.
#
# WiFi power_save is likewise dropped: unmeasurable, and it costs latency.

AC_SYS=/sys/class/power_supply/axp22x-ac/online
# The Cortex-A76 pairs: policy4, plus policy6 once bigcores-guard has started
# the second pair. cpu0-3 are always the A55s.
BIG="/sys/devices/system/cpu/cpufreq/policy[4-7]"
BIG_MAX_AC=2400000
BIG_MAX_BATT=1800000

AC=$(cat "$AC_SYS" 2>/dev/null)
[ -z "$AC" ] && exit 0    # supply vanished (e.g. remove event) -> do nothing

# schedutil on all clusters. Worth ~97 mW vs the "performance" default, which
# otherwise pins both clusters at max clock even when completely idle.
for g in /sys/devices/system/cpu/cpufreq/policy*/scaling_governor; do
    echo schedutil > "$g" 2>/dev/null
done

if [ "$AC" = "0" ]; then
    # ---- ON BATTERY ----
    # The A76 cap saves no measurable idle power, but it is KEPT deliberately as
    # BROWNOUT PROTECTION: an all-core load on battery has been observed to
    # collapse the rail hard enough to drop the keyboard's USB and wedge the AXP
    # over I2C, recoverable only by a warm reboot (see [[uconsole-load-brownout]]).
    # Capping peak big-core draw is cheap insurance against that.
    for p in $BIG; do
        echo "$BIG_MAX_BATT" > "$p/scaling_max_freq" 2>/dev/null
    done
else
    # ---- ON AC ----
    for p in $BIG; do
        echo "$BIG_MAX_AC" > "$p/scaling_max_freq" 2>/dev/null
    done
fi
exit 0
