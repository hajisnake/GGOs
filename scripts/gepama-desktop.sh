#!/usr/bin/env bash
# GepaGemaOS desktop: labwc (Wayland KMS/DRM) + sfwbar, original
# XP-inspired theme in /etc/gepama/desktop. Optional mode only;
# zero RAM in other modes. No Microsoft assets.
set -u
export HOME="${HOME:-/var/lib/gepama}"
export XDG_RUNTIME_DIR="${XDG_RUNTIME_DIR:-/run/gepama-desktop}"
export XDG_CONFIG_HOME="${XDG_CONFIG_HOME:-/etc/gepama/desktop}"
mkdir -p "$XDG_RUNTIME_DIR" 2>/dev/null || true; chmod 700 "$XDG_RUNTIME_DIR" 2>/dev/null || true
hdmi=0; for s in /sys/class/drm/*/status; do [ -r "$s" ] && [ "$(cat "$s")" = connected ] && hdmi=1; done
if [ "$hdmi" = 0 ] && [ -d /sys/class/drm ]; then echo "gepama-desktop: no HDMI, exiting"; exit 0; fi
command -v labwc >/dev/null 2>&1 || { echo "gepama-desktop: labwc missing, exiting"; exit 0; }
exec labwc -C /etc/gepama/desktop/labwc
