#!/usr/bin/env bash
# GepaGemaOS post-build: install our overlay into Buildroot target.
set -euo pipefail
TARGET_DIR="${1:?target dir required}"
EXT="${BR2_EXTERNAL_GEPAMA_PATH:?}"
ROOT="$(cd "$EXT/../.." && pwd)"
rm -rf "$TARGET_DIR/usr/share/doc" "$TARGET_DIR/usr/share/man" "$TARGET_DIR/var/cache" 2>/dev/null || true
mkdir -p "$TARGET_DIR/data" "$TARGET_DIR/boot" "$TARGET_DIR/opt/gepama/templates" \
  "$TARGET_DIR/opt/gepama/assets" "$TARGET_DIR/etc/gepama/desktop" \
  "$TARGET_DIR/var/lib/gepama" "$TARGET_DIR/etc/systemd/system" \
  "$TARGET_DIR/etc/udev/rules.d" "$TARGET_DIR/etc/systemd/journald.conf.d" \
  "$TARGET_DIR/etc/sysctl.d" "$TARGET_DIR/usr/share/themes/gepama"
rsync -a "$ROOT/gepama/" "$TARGET_DIR/opt/gepama/"
rsync -a "$ROOT/scripts/" "$TARGET_DIR/opt/gepama/"
rsync -a "$ROOT/config/" "$TARGET_DIR/opt/gepama/templates/"
rsync -a "$ROOT/app/" "$TARGET_DIR/opt/gepama/app/"
rsync -a "$ROOT/assets/" "$TARGET_DIR/opt/gepama/assets/"
rsync -a "$ROOT/systemd/" "$TARGET_DIR/etc/systemd/system/"
rsync -a "$ROOT/config/udev/" "$TARGET_DIR/etc/udev/rules.d/"
rsync -a "$ROOT/config/desktop/" "$TARGET_DIR/etc/gepama/desktop/"
cp -a "$ROOT/config/desktop/labwc/theme/themerc" "$TARGET_DIR/usr/share/themes/gepama/themerc" 2>/dev/null || true
cp "$ROOT/config/fstab.gepama" "$TARGET_DIR/etc/fstab"
cp "$ROOT/config/zram-generator.conf" "$TARGET_DIR/etc/systemd/zram-generator.conf"
cp "$ROOT/config/journald.conf.d/gepama.conf" "$TARGET_DIR/etc/systemd/journald.conf.d/gepama.conf"
cp "$ROOT/config/sysctl-gepama.conf" "$TARGET_DIR/etc/sysctl.d/99-gepama.conf"
chmod 755 "$TARGET_DIR"/opt/gepama/*.sh "$TARGET_DIR"/opt/gepama/*.py 2>/dev/null || true
# Enable units (mode-gated ones degrade gracefully / ConditionPath).
mkdir -p "$TARGET_DIR/etc/systemd/system/multi-user.target.wants" \
         "$TARGET_DIR/etc/systemd/system/sysinit.target.wants" \
         "$TARGET_DIR/etc/systemd/system/timers.target.wants" \
         "$TARGET_DIR/etc/systemd/system/local-fs.target.wants"
for u in gepama-core gepama-net gepama-power gepama-firstboot gepama-expand-data gepama-healthy gepama-ble gepama-mem; do
  ln -sf "/etc/systemd/system/$u.service" "$TARGET_DIR/etc/systemd/system/multi-user.target.wants/$u.service"
done
ln -sf /etc/systemd/system/gepama-firewall.service "$TARGET_DIR/etc/systemd/system/sysinit.target.wants/gepama-firewall.service"
ln -sf /etc/systemd/system/gepama-splash.service "$TARGET_DIR/etc/systemd/system/sysinit.target.wants/gepama-splash.service"
ln -sf /etc/systemd/system/gepama-mem.timer "$TARGET_DIR/etc/systemd/system/timers.target.wants/gepama-mem.timer"
ln -sf /etc/systemd/system/gepama-rollback.timer "$TARGET_DIR/etc/systemd/system/timers.target.wants/gepama-rollback.timer"
for m in data.mount etc-gepama.mount var-lib-gepama.mount; do
  ln -sf "/etc/systemd/system/$m" "$TARGET_DIR/etc/systemd/system/local-fs.target.wants/$m"
done
# hostname + os-release credit
printf 'GepaGemaOS\n' > "$TARGET_DIR/etc/hostname"
cat > "$TARGET_DIR/etc/os-release" <<'EOF'
NAME="GepaGemaOS"
ID=gepama
VERSION="0.1"
PRETTY_NAME="GepaGemaOS 0.1 (by deden)"
EOF
mkdir -p "$TARGET_DIR/etc/sudoers.d" "$TARGET_DIR/etc/default" "$TARGET_DIR/etc/systemd/system/tailscaled.service.d"
cp "$ROOT/config/sudoers.d/gepa" "$TARGET_DIR/etc/sudoers.d/gepa"; chmod 440 "$TARGET_DIR/etc/sudoers.d/gepa"
cp "$ROOT/config/dropbear-gepama.conf" "$TARGET_DIR/etc/default/dropbear" 2>/dev/null || true
cp "$ROOT/systemd/tailscaled.service.d-gepama.conf" "$TARGET_DIR/etc/systemd/system/tailscaled.service.d/gepama.conf"
for u in dropbear chrony; do
  for d in usr/lib/systemd/system lib/systemd/system etc/systemd/system; do
    [ -e "$TARGET_DIR/$d/$u.service" ] && ln -sf "/$d/$u.service" "$TARGET_DIR/etc/systemd/system/multi-user.target.wants/$u.service" && break
  done
done
echo "GepaGemaOS post-build: overlay installed"
