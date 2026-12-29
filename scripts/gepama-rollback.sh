#!/usr/bin/env bash
# GepaGemaOS OTA rollback watchdog — original work for GepaGemaOS.
# Fired 60s after boot by gepama-rollback.timer. If this boot was an
# OTA trial (tryboot) and gepama-healthy.target was not reached,
# reboot normally: firmware then returns to config.txt/cmdline.txt,
# i.e. the previous known-good slot. On a normal (non-trial) boot
# it only logs, never reboot-loops a healthy system.
set -u

if [ "${1:-}" = "--simulate" ]; then
    echo "[SIM] if trial boot and not healthy after 60s: systemctl reboot"
    echo "[SIM] normal boot: log only, no reboot loop"
    exit 0
fi

if [ -e /run/gepama/healthy ]; then
    echo "gepama-rollback: healthy, nothing to do"
    exit 0
fi
if grep -q 'gepama.tryboot=1' /proc/cmdline 2>/dev/null \
   || [ -e /data/gepama/ota-trial ]; then
    echo "gepama-rollback: trial slot not healthy in 60s, rebooting to previous slot" >&2
    sync
    systemctl reboot
else
    echo "gepama-rollback: not a trial boot and not healthy; logging only" >&2
fi
