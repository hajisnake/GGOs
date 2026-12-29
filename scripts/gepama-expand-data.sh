#!/usr/bin/env bash
# GepaGemaOS first-boot data partition expansion — original work.
# GEPAMA_DATA ships small (512MB) in the image and grows to fill the
# card on first boot. Idempotent via marker file on /data itself.
set -u

DATA_MOUNT="${GEPAMA_DATA_MOUNT:-/data}"
MARKER="$DATA_MOUNT/.expanded"

if [ "${1:-}" = "--simulate" ]; then
    echo "[SIM] sgdisk -e <disk> && growpart <disk> 4 && resize2fs <data-partition>"
    exit 0
fi
if [ -e "$MARKER" ]; then
    echo "gepama-expand: already expanded"
    exit 0
fi
DEV="$(findmnt -no SOURCE "$DATA_MOUNT" 2>/dev/null || true)"
if [ -z "$DEV" ]; then
    echo "gepama-expand: cannot find data device, skipping" >&2
    exit 0
fi
# /dev/mmcblk0p4 -> disk /dev/mmcblk0, partition 4
DISK="$(printf '%s' "$DEV" | sed 's/p[0-9]*$//')"
PART="$(printf '%s' "$DEV" | grep -o '[0-9]*$')"
# GPT: relocate backup header to end of card before growing.
if command -v sgdisk >/dev/null 2>&1; then sgdisk -e "$DISK" || true; fi
if command -v growpart >/dev/null 2>&1; then
    growpart "$DISK" "$PART" || true
else
    echo "gepama-expand: growpart not installed, skipping partition grow" >&2
fi
if command -v resize2fs >/dev/null 2>&1; then
    resize2fs "$DEV" || true
fi
touch "$MARKER" 2>/dev/null || true
echo "gepama-expand: data partition expansion attempted for $DEV"
