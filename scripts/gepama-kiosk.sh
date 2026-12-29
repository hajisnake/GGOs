#!/usr/bin/env bash
# GepaGemaOS kiosk launcher — original work for GepaGemaOS (Gemini + Muse).
# cage (wlroots) + lightweight browser when available; degrades
# gracefully (exit 0) on headless boots or missing components so
# systemd does not restart-loop.
set -u

CONFIG="${GEPAMA_CONFIG:-/etc/gepama/gepama.conf}"
KIOSK_URL="http://127.0.0.1:8080/"
if [ -r "$CONFIG" ]; then
    value="$(grep -E '^[[:space:]]*kiosk_url[[:space:]]*=' "$CONFIG" \
        | tail -n 1 | cut -d= -f2- | sed 's/^[[:space:]]*//;s/[[:space:]]*$//')"
    [ -n "$value" ] && KIOSK_URL="$value"
fi
[ -n "${1:-}" ] && KIOSK_URL="$1"

# No HDMI -> nothing to show, stay headless.
hdmi_connected=0
for status in /sys/class/drm/*/status; do
    [ -r "$status" ] || continue
    [ "$(cat "$status")" = "connected" ] && hdmi_connected=1
done
if [ "$hdmi_connected" = "0" ] && [ -d /sys/class/drm ]; then
    echo "gepama-kiosk: no HDMI display connected, exiting (headless)"
    exit 0
fi

export XDG_RUNTIME_DIR="${XDG_RUNTIME_DIR:-/run/gepama-kiosk}"
mkdir -p "$XDG_RUNTIME_DIR" 2>/dev/null || true
chmod 700 "$XDG_RUNTIME_DIR" 2>/dev/null || true

BROWSER=""
for cand in cog netsurf epiphany; do
    if command -v "$cand" >/dev/null 2>&1; then BROWSER="$cand"; break; fi
done

if [ -z "$BROWSER" ]; then
    echo "gepama-kiosk: no browser found (chromium/firefox-esr/epiphany/cog), exiting"
    exit 0
fi

case "$BROWSER" in
    cog)
        # cog is itself a wlroots kiosk browser, no cage needed.
        echo "gepama-kiosk: starting cog $KIOSK_URL"
        exec cog "$KIOSK_URL"
        ;;
    netsurf|epiphany)
        if ! command -v cage >/dev/null 2>&1; then
            echo "gepama-kiosk: cage not found, cannot start $BROWSER, exiting"
            exit 0
        fi
        echo "gepama-kiosk: starting cage + $BROWSER $KIOSK_URL"
        case "$BROWSER" in
            *)
                exec cage -- "$BROWSER" "$KIOSK_URL"
                ;;
        esac
        ;;
esac
