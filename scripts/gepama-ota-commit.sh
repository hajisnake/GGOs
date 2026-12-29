#!/usr/bin/env bash
# GepaGemaOS OTA commit — original work for GepaGemaOS (Gemini + Muse).
# After a trial slot proves healthy, promote its cmdline to the
# permanent cmdline.txt on the boot partition and clear trial flags.
set -eu

BOOT="${GEPAMA_BOOT_DIR:-/boot}"
SIMULATE=0
[ "${1:-}" = "--simulate" ] && SIMULATE=1

if [ "$SIMULATE" = "1" ]; then
    echo "[SIM] copy trial cmdline to $BOOT/cmdline.txt"
    echo "[SIM] remove /data/gepama/ota-trial, rauc mark-good if present"
    exit 0
fi

if [ ! -e /data/gepama/ota-trial ]; then
    echo "gepama-ota-commit: no trial in progress, nothing to commit"
    exit 0
fi
SLOT="$(tr -d '[:space:]' < /data/gepama/ota-trial)"
case "$SLOT" in
    a) SRC="$BOOT/cmdline_a.txt" ;;
    b) SRC="$BOOT/cmdline_b.txt" ;;
    *) echo "gepama-ota-commit: invalid trial slot: $SLOT" >&2; exit 1 ;;
esac
# Boot partition is FAT and normally mounted read-only in GepaGemaOS;
# remount rw only for this commit, then back to ro.
mount -o remount,rw "$BOOT" 2>/dev/null || true
cp "$SRC" "$BOOT/cmdline.txt"
sync
mount -o remount,ro "$BOOT" 2>/dev/null || true
rm -f /data/gepama/ota-trial /data/gepama/ota-available
if command -v rauc >/dev/null 2>&1; then
    rauc mark-good || true
fi
echo "gepama-ota-commit: slot $SLOT is now permanent"
