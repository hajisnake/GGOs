#!/usr/bin/env bash
# GepaGemaOS image builder — original work for GepaGemaOS (Gemini + Muse).
#
# Assembles a flashable GepaGemaOS.img from:
#   1. a rootfs directory produced by our Buildroot external tree
#      (build/buildroot) — kernel/systemd/cage/mpv etc. are licensed
#      open-source ingredients, the OS design and code are ours;
#   2. boot firmware files supplied by the builder from licensed
#      sources: kernel8.img, bcm2710-rpi-3-b-plus.dtb, start.elf,
#      fixup.dat, bootcode.bin, overlays/. These are NOT in this
#      repo and are never downloaded by this script;
#   3. the GepaGemaOS overlay (core, scripts, units, configs) rsynced
#      into the rootfs staging area.
# Rootfs is packed as SquashFS zstd level 15, read-only, duplicated
# into A/B slots by genimage (128M boot + 768M A + 768M B + 512M
# data). Target image size class: 150-350MB compressed download,
# boot < 10s on Pi 3 B+ (design targets, not yet hardware-proven).
#
# Usage:
#   build-image.sh --check
#   build-image.sh --dry-run --rootfs DIR --boot-files DIR
#   build-image.sh --rootfs DIR --boot-files DIR --out DIR
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
ROOTFS=""
BOOT_FILES=""
OUT="$ROOT/dist/image"
DRY_RUN=0
CHECK=0

while [ $# -gt 0 ]; do
    case "$1" in
        --rootfs) ROOTFS="$2"; shift 2 ;;
        --boot-files) BOOT_FILES="$2"; shift 2 ;;
        --out) OUT="$2"; shift 2 ;;
        --dry-run) DRY_RUN=1; shift ;;
        --check) CHECK=1; shift ;;
        -h|--help)
            echo "Usage: build-image.sh --check | [--dry-run] --rootfs DIR --boot-files DIR [--out DIR]"
            exit 0 ;;
        *) echo "build-image: unknown argument: $1" >&2; exit 2 ;;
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

check_tools() {
    local missing=0 tool
    for tool in rsync mksquashfs genimage mkfs.ext4; do
        if command -v "$tool" >/dev/null 2>&1; then
            echo "ok: $tool ($(command -v "$tool"))"
        else
            echo "MISSING: $tool (install on build host: rsync squashfs-tools genimage e2fsprogs)"
            missing=1
        fi
    done
    for f in boot/config.txt boot/cmdline.txt boot/cmdline_b.txt \
             build/genimage.cfg gepama/gepama_core.py; do
        if [ -r "$ROOT/$f" ]; then echo "ok: $f"; else
            echo "MISSING: $f"; missing=1
        fi
    done
    return "$missing"
}

if [ "$CHECK" = "1" ]; then
    if check_tools; then
        echo "build-image: all tools and inputs present"
        exit 0
    else
        echo "build-image: missing items above (expected on a non-build host)"
        exit 1
    fi
fi

[ -n "$ROOTFS" ] || { echo "build-image: --rootfs DIR required" >&2; exit 2; }
[ -n "$BOOT_FILES" ] || { echo "build-image: --boot-files DIR required" >&2; exit 2; }
if [ "$DRY_RUN" = "0" ]; then
    check_tools || { echo "build-image: fix missing tools first" >&2; exit 1; }
    [ -d "$ROOTFS" ] || { echo "build-image: rootfs dir not found: $ROOTFS" >&2; exit 1; }
    for f in kernel8.img bcm2710-rpi-3-b-plus.dtb start.elf fixup.dat bootcode.bin; do
        [ -r "$BOOT_FILES/$f" ] || {
            echo "build-image: missing licensed boot file: $BOOT_FILES/$f" >&2
            echo "build-image: supply kernel8.img/dtb/start.elf/fixup.dat/bootcode.bin from licensed sources" >&2
            exit 1
        }
    done
fi

STAGE="$OUT/stage-rootfs"
BOOT_STAGE="$OUT/stage-boot"
run_cmd mkdir -p "$STAGE" "$BOOT_STAGE" "$OUT"

# 1. Rootfs from Buildroot, then rsync our overlay into it.
run_cmd rsync -a --delete "$ROOTFS/" "$STAGE/"
run_cmd mkdir -p "$STAGE/opt/gepama/templates" "$STAGE/etc/gepama" \
    "$STAGE/data" "$STAGE/var/lib/gepama"
run_cmd rsync -a "$ROOT/gepama/" "$STAGE/opt/gepama/"
run_cmd rsync -a "$ROOT/scripts/" "$STAGE/opt/gepama/"
run_cmd rsync -a "$ROOT/config/" "$STAGE/opt/gepama/templates/"
run_cmd rsync -a "$ROOT/systemd/" "$STAGE/etc/systemd/system/"
run_cmd rsync -a "$ROOT/config/udev/" "$STAGE/etc/udev/rules.d/"
run_cmd cp "$ROOT/config/gepama.conf.example" "$STAGE/etc/gepama/gepama.conf"
run_cmd cp "$ROOT/config/fstab.gepama" "$STAGE/etc/fstab"
run_cmd cp "$ROOT/config/zram-generator.conf" \
    "$STAGE/etc/systemd/zram-generator.conf"
run_cmd mkdir -p "$STAGE/etc/systemd/journald.conf.d" \
    "$STAGE/etc/ssh/sshd_config.d" "$STAGE/etc/sysctl.d"
run_cmd cp "$ROOT/config/journald.conf.d/gepama.conf" \
    "$STAGE/etc/systemd/journald.conf.d/gepama.conf"
run_cmd cp "$ROOT/config/sshd-gepama.conf" \
    "$STAGE/etc/ssh/sshd_config.d/gepama.conf"
run_cmd cp "$ROOT/config/sysctl-gepama.conf" \
    "$STAGE/etc/sysctl.d/99-gepama.conf"
# Enable core services in the image (vehicle/voice/ble stay
# condition-gated off until explicitly enabled).
for unit in gepama-core gepama-kiosk gepama-net gepama-power \
            gepama-healthcheck gepama-firstboot gepama-expand-data; do
    run_cmd mkdir -p "$STAGE/etc/systemd/system/multi-user.target.wants"
    run_cmd ln -sf "/etc/systemd/system/$unit.service" \
        "$STAGE/etc/systemd/system/multi-user.target.wants/$unit.service"
done
run_cmd mkdir -p "$STAGE/etc/systemd/system/timers.target.wants"
run_cmd ln -sf /etc/systemd/system/gepama-rollback.timer \
    "$STAGE/etc/systemd/system/timers.target.wants/gepama-rollback.timer"
run_cmd ln -sf /etc/systemd/system/gepama-mem.timer \
    "$STAGE/etc/systemd/system/timers.target.wants/gepama-mem.timer"
run_cmd rsync -a "$ROOT/app/" "$STAGE/opt/gepama/app/"

# 2. Boot partition: our config/cmdlines + licensed firmware files.
run_cmd cp "$ROOT/boot/config.txt" "$BOOT_STAGE/config.txt"
run_cmd cp "$ROOT/boot/cmdline.txt" "$BOOT_STAGE/cmdline.txt"
run_cmd cp "$ROOT/boot/cmdline.txt" "$BOOT_STAGE/cmdline_a.txt"
run_cmd cp "$ROOT/boot/cmdline_b.txt" "$BOOT_STAGE/cmdline_b.txt"
if [ "$DRY_RUN" = "1" ]; then
    echo "[DRY] generate $BOOT_STAGE/tryboot.txt (config.txt + cmdline=cmdline_b.txt)"
else
    { cat "$ROOT/boot/config.txt"; echo "cmdline=cmdline_b.txt"; } \
        > "$BOOT_STAGE/tryboot.txt"
fi
for f in kernel8.img bcm2710-rpi-3-b-plus.dtb start.elf fixup.dat bootcode.bin; do
    run_cmd cp "$BOOT_FILES/$f" "$BOOT_STAGE/$f"
done
run_cmd rsync -a "$BOOT_FILES/overlays/" "$BOOT_STAGE/overlays/"

# 3. SquashFS zstd-15 read-only root, then genimage A/B assembly.
run_cmd mksquashfs "$STAGE" "$OUT/rootfs.squashfs" \
    -comp zstd -Xcompression-level 15 -noappend -all-root
run_cmd cp "$BOOT_STAGE"/* "$OUT/"
run_cmd genimage --config "$ROOT/build/genimage.cfg" \
    --inputpath "$OUT" --outputpath "$OUT"

if [ "$DRY_RUN" = "0" ]; then
    ls -lh "$OUT/GepaGemaOS.img"
    sha256sum "$OUT/GepaGemaOS.img"
else
    echo "build-image: dry-run plan complete, nothing written by commands above"
fi
