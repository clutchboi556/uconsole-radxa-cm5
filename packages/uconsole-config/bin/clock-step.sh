#!/bin/sh
# No-RTC clock: step from 1970 at boot. ntpd -g (daemon) can SIGSEGV if it starts
# before DNS is ready, so retry the one-shot ntpd -gq until it lands.
for i in 1 2 3 4 5 6 7 8 9 10; do
    if /usr/bin/ntpd -gq -u ntp:ntp >/dev/null 2>&1; then
        logger -t clock-step "clock set on attempt $i" 2>/dev/null
        exit 0
    fi
    sleep 3
done
exit 0
