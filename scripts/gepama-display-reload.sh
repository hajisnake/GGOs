#!/usr/bin/env bash
# GepaGemaOS HDMI hotplug handler — spec by Gemini, original for GepaGemaOS.
# Triggered by udev rule 99-gepama-hdmi.rules (change/drm/HOTPLUG=1).
# Checks the HDMI connector status; in tv/kiosk mode restarts the
# cage kiosk so resolution/mode changes are picked up. No polling.
set -u

STATUS=""
for f in /sys/class/drm/card*-HDMI-A-1/status /sys/class/drm/*/status; do
    [ -r "$f" ] || continue
    STATUS="$(cat "$f")"
    [ "$STATUS" = "connected" ] && break
done
echo "gepama-display: HDMI status=${STATUS:-unknown}"

MODE="auto"
[ -r /data/gepama/mode ] && MODE="$(tr -d '[:space:]' < /data/gepama/mode)"
if [ -r /run/gepama/health.json ]; then
    detected="$(grep -o '"mode": *"[^"]*"' /run/gepama/health.json | head -n 1 \
        | cut -d'"' -f4)"
    [ -n "$detected" ] && MODE="$detected"
fi
echo "gepama-display: mode=$MODE"

case "$MODE" in
    tv|kiosk)
        if [ "${1:-}" = "--simulate" ]; then
            echo "[SIM] systemctl try-restart gepama-kiosk.service"
        else
            systemctl try-restart gepama-kiosk.service || true
        fi
        ;;
    *)
        echo "gepama-display: mode $MODE does not drive a display, nothing to do"
        ;;
esac
