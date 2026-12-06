#!/bin/sh
/usr/bin/uconsole-cpu-tune.sh 2>/dev/null || true
# uConsole AC/battery power profile.
# Triggered by udev on power_supply changes and at boot by uconsole-power-follow.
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

#
# POWER PROFILE (2026-11-20). The profile picked in the Omarchy power panel
# (power-profiles-daemon) is read here and wins over AC detection. "AC online"
# only means USB-C power is present -- a power bank looks exactly like the wall
# charger -- so the user picks Power saver to make a bank last.
# power-profiles-daemon has no driver for this SoC (it runs its "placeholder"
# driver, which only stores the name), so this script is what makes the
# profile do anything. uconsole-power-follow re-runs it when the profile changes.
#
#   power-saver  every cluster capped at SAVER_MAX, AC or not
#   balanced     the AC/battery behaviour below (2.4 GHz on AC, 1.8 on battery)
#   performance  not offered: the placeholder driver only lists the two above

AC_SYS=/sys/class/power_supply/axp22x-ac/online
# The Cortex-A76 pairs: policy4, plus policy6 once bigcores-guard has started
# the second pair. cpu0-3 are always the A55s.
BIG="/sys/devices/system/cpu/cpufreq/policy[4-7]"
LITTLE=/sys/devices/system/cpu/cpufreq/policy0
BIG_MAX_AC=2400000
BIG_MAX_BATT=1800000
SAVER_MAX=1416000

PROFILE=$(timeout 2 busctl get-property net.hadess.PowerProfiles /net/hadess/PowerProfiles \
    net.hadess.PowerProfiles ActiveProfile 2>/dev/null | sed -n 's/^s "\(.*\)"$/\1/p')
[ -n "$PROFILE" ] || PROFILE=balanced   # daemon not up yet (early boot / udev coldplug)

AC=$(cat "$AC_SYS" 2>/dev/null)
[ -z "$AC" ] && exit 0    # supply vanished (e.g. remove event) -> do nothing

# schedutil on all clusters. Worth ~97 mW vs the "performance" default, which
# otherwise pins both clusters at max clock even when completely idle.
for g in /sys/devices/system/cpu/cpufreq/policy*/scaling_governor; do
    echo schedutil > "$g" 2>/dev/null
done

if [ "$PROFILE" = "power-saver" ]; then
    # ---- POWER SAVER (any supply) ----
    echo "$SAVER_MAX" > "$LITTLE/scaling_max_freq" 2>/dev/null
    for p in $BIG; do
        echo "$SAVER_MAX" > "$p/scaling_max_freq" 2>/dev/null
    done
    exit 0
fi

# Balanced: the little cores always run uncapped (undo a previous power-saver).
cat "$LITTLE/cpuinfo_max_freq" > "$LITTLE/scaling_max_freq" 2>/dev/null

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
