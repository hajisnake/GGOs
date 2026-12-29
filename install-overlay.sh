#!/usr/bin/env bash
# GepaGemaOS overlay installer — TEST TOOL ONLY, not the firmware.
#
# The real GepaGemaOS is the flashable image built by
# build/build-image.sh from our own rootfs assembly. This installer
# only copies the GepaGemaOS overlay onto an already-running Linux
# system (any distro) so the core/UI/scripts can be bench-tested
# before the image exists. It is idempotent, deletes nothing,
# changes no passwords and no network settings.
#
# Usage: install-overlay.sh [--dry-run] [--destdir DIR]
#                           [--enable-kiosk] [--enable-vehicle]
set -euo pipefail

ROOT="$(cd "$(dirname "$0")" && pwd)"
DESTDIR=""
DRY_RUN=0
ENABLE_KIOSK=0
ENABLE_VEHICLE=0

while [ $# -gt 0 ]; do
    case "$1" in
        --dry-run) DRY_RUN=1; shift ;;
        --destdir) DESTDIR="$2"; shift 2 ;;
        --enable-kiosk) ENABLE_KIOSK=1; shift ;;
        --enable-vehicle) ENABLE_VEHICLE=1; shift ;;
        -h|--help)
            echo "Usage: install-overlay.sh [--dry-run] [--destdir DIR] [--enable-kiosk] [--enable-vehicle]"
            exit 0 ;;
        *) echo "install-overlay: unknown argument: $1" >&2; exit 2 ;;
    esac
done

run_cmd() {
    if [ "$DRY_RUN" = "1" ]; then
        printf '[DRY]'; printf ' %q' "$@"; printf '\n'
    else
        printf '+'; printf ' %q' "$@"; printf '\n'
        "$@"
    fi
}

if [ "$DRY_RUN" = "0" ] && [ -z "$DESTDIR" ] && [ "$(id -u)" != "0" ]; then
    echo "install-overlay: run as root, or use --dry-run / --destdir" >&2
    exit 1
fi

OPT="$DESTDIR/opt/gepama"
ETC="$DESTDIR/etc/gepama"
UNITS="$DESTDIR/etc/systemd/system"
UDEV="$DESTDIR/etc/udev/rules.d"

run_cmd mkdir -p "$OPT/templates" "$ETC" "$UNITS" "$UDEV" \
    "$DESTDIR/var/lib/gepama" "$DESTDIR/data/config" "$DESTDIR/data/state"

for f in "$ROOT"/gepama/*.py "$ROOT"/scripts/*.sh; do
    run_cmd install -m 0755 "$f" "$OPT/$(basename "$f")"
done
for f in "$ROOT"/config/*; do
    [ -f "$f" ] && run_cmd install -m 0644 "$f" "$OPT/templates/$(basename "$f")"
done
run_cmd install -m 0644 "$ROOT/config/udev/99-gepama-hdmi.rules" "$UDEV/"
run_cmd install -m 0644 "$ROOT/config/udev/99-gepama-mic.rules" "$UDEV/"
for f in "$ROOT"/systemd/*; do
    run_cmd install -m 0644 "$f" "$UNITS/$(basename "$f")"
done
run_cmd install -m 0644 "$ROOT/README.md" "$OPT/README.md"
run_cmd mkdir -p "$OPT/app"
for f in "$ROOT"/app/*; do
    run_cmd install -m 0644 "$f" "$OPT/app/$(basename "$f")"
done

# Config: never overwrite an existing user config.
if [ "$DRY_RUN" = "1" ] || [ ! -e "$ETC/gepama.conf" ]; then
    run_cmd install -m 0600 "$ROOT/config/gepama.conf.example" "$ETC/gepama.conf"
else
    echo "install-overlay: keeping existing $ETC/gepama.conf"
fi

# Service user (system account, no password, no login shell).
if [ "$DRY_RUN" = "0" ] && [ -z "$DESTDIR" ]; then
    if ! id gepama >/dev/null 2>&1; then
        run_cmd useradd --system --home-dir /var/lib/gepama \
            --shell /usr/sbin/nologin gepama
    fi
    for grp in video render input gpio audio bluetooth seat; do
        getent group "$grp" >/dev/null 2>&1 \
            && run_cmd usermod -aG "$grp" gepama || true
    done
    run_cmd chown -R gepama:gepama /var/lib/gepama
fi

if [ "$ENABLE_VEHICLE" = "1" ]; then
    run_cmd touch "$ETC/vehicle-enabled"
    echo "install-overlay: vehicle mode flag set; also set vehicle_enabled=true"
    echo "install-overlay: in $ETC/gepama.conf and keep power_dry_run=true on the bench"
fi

# Enable services only on a real target (not destdir staging).
if [ -z "$DESTDIR" ]; then
    run_cmd systemctl daemon-reload
    run_cmd systemctl enable gepama-core.service
    [ "$ENABLE_KIOSK" = "1" ] && run_cmd systemctl enable gepama-kiosk.service
    [ "$ENABLE_VEHICLE" = "1" ] && run_cmd systemctl enable gepama-power.service
    echo "install-overlay: start with: systemctl start gepama-core"
    echo "install-overlay: web UI: http://<device-ip>:8080/"
else
    echo "install-overlay: staged into $DESTDIR (services not enabled)"
fi
echo "install-overlay: done (overlay test install, not the firmware image)"
