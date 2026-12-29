#!/usr/bin/env bash
# GepaGemaOS per-mode service profiles — spec by Gemini, original work.
# Starts/stops gpsd and bluetoothd per mode without reboot.
# Bluetooth lives on mini-UART (ttyS0, OBD/A2DP); GPS on PL011
# (ttyAMA0, GPIO14/15). See boot/config.txt for the trade-off.
set -u

MODE="${1:-}"
SIMULATE=0
[ "${2:-}" = "--simulate" ] && SIMULATE=1
[ "${1:-}" = "--simulate" ] && { SIMULATE=1; MODE="${2:-}"; }

run_cmd() {
    if [ "$SIMULATE" = "1" ]; then
        printf '[SIM]'; printf ' %q' "$@"; printf '\n'
    else
        "$@" || true
    fi
}

case "$MODE" in
    vehicle)
        # GPS + Bluetooth OBD/audio both wanted in the vehicle.
        run_cmd systemctl start gpsd.service
        run_cmd systemctl start bluetooth.service
        ;;
    tv|kiosk|desktop)
        # Bluetooth audio/remote yes, GPS no.
        run_cmd systemctl stop gpsd.service
        run_cmd systemctl start bluetooth.service
        ;;
    headless)
        # Server: neither, save RAM/power. BLE control can re-enable
        # bluetooth via gepama-ble.service dependency when configured.
        run_cmd systemctl stop gpsd.service
        run_cmd systemctl stop bluetooth.service
        ;;
    recovery)
        run_cmd systemctl stop gpsd.service
        run_cmd systemctl start bluetooth.service
        ;;
    *)
        echo "Usage: gepama-profile.sh tv|vehicle|kiosk|desktop|headless|recovery [--simulate]" >&2
        exit 2
        ;;
esac
echo "gepama-profile: applied profile for mode=$MODE"
