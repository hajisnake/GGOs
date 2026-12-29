#!/usr/bin/env bash
# GepaGemaOS first-boot provisioning — original (Gemini spec, Muse impl).
# Idempotent. Marker /data/config/.gepama-firstboot-done. Atomic writes
# (.tmp -> mv). Tether password NEVER printed to log/state JSON.
# Never touches read-only A/B slots.
set -eu
SIMULATE=0; [ "${1:-}" = "--simulate" ] && SIMULATE=1
DATA="${GEPAMA_DATA_DIR:-/data}"
CFG_DIR="${GEPAMA_CFG_DIR:-$DATA/config}"
BOOT_DIR="${GEPAMA_BOOT_DIR:-/boot}"
if [ "$SIMULATE" = "1" ]; then
  [ -n "${GEPAMA_DATA_DIR:-}" ] || DATA="/tmp/gepama-firstboot-sim/data"
  [ -n "${GEPAMA_CFG_DIR:-}" ] || CFG_DIR="$DATA/config"
  [ -n "${GEPAMA_BOOT_DIR:-}" ] || BOOT_DIR="/tmp/gepama-firstboot-sim/boot"
fi
MARKER="$CFG_DIR/.gepama-firstboot-done"
mkdir -p "$CFG_DIR" "$DATA/state" "$BOOT_DIR" 2>/dev/null || true
[ -e "$MARKER" ] && { echo "gepama-firstboot: already provisioned"; exit 0; }
atomic_write() { # $1=dest $2=mode ; stdin content
  local dest="$1" mode="${2:-644}" tmp="$1.tmp.$$"
  cat > "$tmp"; chmod "$mode" "$tmp"; mv "$tmp" "$dest"
}
rand_alnum() { tr -dc 'A-Za-z0-9' < /dev/urandom | head -c "$1"; echo; }
# --- expand data partition p4 (GPT header first) ---
if [ "$SIMULATE" = "1" ]; then
  echo "[SIM] sgdisk -e <disk> && sync && partprobe && e2fsck -f <p4> && resize2fs <p4> && e2fsck -f <p4>"
else
  DEV="$(findmnt -no SOURCE "$DATA" 2>/dev/null || true)"
  if [ -n "$DEV" ]; then
    DISK="$(printf '%s' "$DEV" | sed 's/p[0-9]*$//')"
    command -v sgdisk >/dev/null 2>&1 && sgdisk -e "$DISK" || true
    command -v partprobe >/dev/null 2>&1 && partprobe "$DISK" || true
    command -v growpart >/dev/null 2>&1 && growpart "$DISK" 4 || true
    sync
    command -v e2fsck >/dev/null 2>&1 && e2fsck -f -y "$DEV" || true
    command -v resize2fs >/dev/null 2>&1 && resize2fs "$DEV" || true
    command -v e2fsck >/dev/null 2>&1 && e2fsck -f -y "$DEV" || true
  fi
fi
# --- hostname from serial last 4 ---
SERIAL="${GEPAMA_SIM_SERIAL:-}"
[ -n "$SERIAL" ] || SERIAL="$(awk '/^Serial/{print $3}' /proc/cpuinfo 2>/dev/null || true)"
TAIL="$(printf '%s' "$SERIAL" | tr -cd 'A-Za-z0-9' | awk '{print substr($0,length($0)-3)}' | tr 'a-f' 'A-F')"
[ "${#TAIL}" = "4" ] || TAIL="0000"
HOST="GepaGemaOS-$TAIL"
printf '%s\n' "$HOST" | atomic_write "$CFG_DIR/hostname" 644
if [ "$SIMULATE" = "0" ]; then hostname "$HOST" 2>/dev/null || true; fi
# --- hosts + Bluetooth alias (user-visible name) ---
printf '127.0.1.1 %s\n' "$HOST" >> "$CFG_DIR/hosts" 2>/dev/null || true
printf '[General]\nName=%s\n' "$HOST" | atomic_write "$CFG_DIR/bluetooth-main.conf" 644
# --- gepama.conf with unique secrets, only if absent ---
CONF="$CFG_DIR/gepama.conf"
if [ ! -r "$CONF" ]; then
  for cand in /opt/gepama/templates/gepama.conf.example "$(dirname "$0")/../config/gepama.conf.example"; do
    [ -r "$cand" ] && { cp "$cand" "$CONF.tmp.$$"; mv "$CONF.tmp.$$" "$CONF"; break; }
  done
  touch "$CONF"
fi
set_kv() { # key value file
  if grep -qE "^[[:space:]]*$1[[:space:]]*=" "$3"; then
    sed "s|^[[:space:]]*$1[[:space:]]*=.*|$1=$2|" "$3" | atomic_write "$3" 600
  else
    { cat "$3"; printf '%s=%s\n' "$1" "$2"; } | atomic_write "$3" 600
  fi
}
if ! grep -qE '^[[:space:]]*ap_password[[:space:]]*=[^[:space:]]' "$CONF"; then
  set_kv ap_password "$(rand_alnum 12)" "$CONF"
fi
if ! grep -qE '^[[:space:]]*ble_pin[[:space:]]*=[^[:space:]]' "$CONF"; then
  set_kv ble_pin "$(tr -dc '0-9' < /dev/urandom | head -c 6)" "$CONF"
fi
set_kv ap_ssid "$HOST" "$CONF"
chmod 600 "$CONF"
# --- hostapd.conf only if absent ---
if [ ! -r "$CFG_DIR/hostapd.conf" ]; then
  PW="$(grep -E '^[[:space:]]*ap_password[[:space:]]*=' "$CONF" | tail -1 | cut -d= -f2-)"
  printf 'interface=wlan0\ndriver=nl80211\nssid=%s\ncountry_code=ID\nhw_mode=g\nchannel=6\nieee80211n=1\nwmm_enabled=1\nmax_num_sta=10\nauth_algs=1\nwpa=2\nwpa_key_mgmt=WPA-PSK\nrsn_pairwise=CCMP\nwpa_passphrase=%s\n' "$HOST" "$PW" | atomic_write "$CFG_DIR/hostapd.conf" 600
  unset PW
fi
# --- dropbear host key only if absent ---
KEY="$CFG_DIR/dropbear_ed25519_host_key"
if [ ! -r "$KEY" ]; then
  if [ "$SIMULATE" = "1" ]; then echo "[SIM] dropbearkey -t ed25519 -f $KEY";
  elif command -v dropbearkey >/dev/null 2>&1; then dropbearkey -t ed25519 -f "$KEY.tmp.$$" >/dev/null 2>&1 && chmod 600 "$KEY.tmp.$$" && mv "$KEY.tmp.$$" "$KEY" || true; fi
fi
# --- initial mode from /boot/gepama-mode.txt ---
MODE="tv"
if [ -r "$BOOT_DIR/gepama-mode.txt" ]; then
  M="$(tr -d '[:space:]' < "$BOOT_DIR/gepama-mode.txt")"
  case "$M" in tv|vehicle|kiosk|headless|desktop) MODE="$M";; *) MODE="tv";; esac
fi
mkdir -p "$DATA/gepama" 2>/dev/null || true
printf '%s\n' "$MODE" | atomic_write "$DATA/gepama/mode" 644
printf '%s\n' "$MODE" | atomic_write "$CFG_DIR/mode" 644
# --- SSH/VNC default password (hash supplied at image assembly,
# never in repo/log; user gepa, root SSH disabled) ---
if [ -r "$BOOT_DIR/gepa-password.hash" ]; then
  HASH="$(cat "$BOOT_DIR/gepa-password.hash")"
  if [ "$SIMULATE" = "1" ]; then echo "[SIM] chpasswd -e gepa (hash from boot, not logged)";
  else printf 'gepa:%s\n' "$HASH" | chpasswd -e 2>/dev/null || true; fi
  unset HASH
fi
if [ ! -r "$CFG_DIR/wayvnc.conf" ] && [ -r "$BOOT_DIR/wayvnc-password.txt" ]; then
  { echo "enable_auth=true"; echo "username=gepa"; printf 'password=%s\n' "$(cat "$BOOT_DIR/wayvnc-password.txt")"; } | atomic_write "$CFG_DIR/wayvnc.conf" 600
fi
printf 'default_password_in_use=%s\n' "$([ -r "$BOOT_DIR/gepa-password.hash" ] && echo true || echo false)" | atomic_write "$CFG_DIR/remote-access.conf" 644
# --- marker + sync ---
printf 'hostname=%s mode=%s\n' "$HOST" "$MODE" | atomic_write "$MARKER" 600
sync
echo "gepama-firstboot: provisioned $HOST mode=$MODE (secrets in $CONF, not logged)"
