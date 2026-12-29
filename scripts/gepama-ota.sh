#!/usr/bin/env bash
# GepaGemaOS OTA A/B — original (Gemini spec, Muse impl).
# check|apply|commit|status [--simulate]
# Verify sha256 + openssl signature BEFORE touching any partition.
# dd only to passive slot; tryboot reboot; commit after healthy.
set -eu
CMD="${1:-status}"; SIMULATE=0
[ "${2:-}" = "--simulate" ] && SIMULATE=1
[ "${1:-}" = "--simulate" ] && { CMD=status; SIMULATE=1; }
DATA="${GEPAMA_DATA_DIR:-/data}"; CFG="${GEPAMA_CFG_DIR:-/data/config}"
RUN="${GEPAMA_RUN_DIR:-/run/gepama}"; BOOT="${GEPAMA_BOOT_DIR:-/boot}"
OTA_DIR="$DATA/ota"; CONF="$CFG/ota.conf"; STATE="$RUN/ota.json"
PUBKEY="${GEPAMA_OTA_PUBKEY:-/etc/gepama/ota-pub.pem}"
VERSION_FILE="${GEPAMA_VERSION_FILE:-/etc/gepama/version}"
if [ "$SIMULATE" = "1" ]; then
  [ -n "${GEPAMA_DATA_DIR:-}" ] || DATA="/tmp/gepama-ota-sim/data"
  [ -n "${GEPAMA_CFG_DIR:-}" ] || CFG="$DATA/config"
  [ -n "${GEPAMA_RUN_DIR:-}" ] || RUN="/tmp/gepama-ota-sim/run"
  [ -n "${GEPAMA_BOOT_DIR:-}" ] || BOOT="/tmp/gepama-ota-sim/boot"
  OTA_DIR="$DATA/ota"; CONF="$CFG/ota.conf"; STATE="$RUN/ota.json"
fi
mkdir -p "$OTA_DIR" "$CFG" "$RUN" "$BOOT" 2>/dev/null || true
cfg_get() { [ -r "$CONF" ] && grep -E "^[[:space:]]*$1[[:space:]]*=" "$CONF" | tail -1 | cut -d= -f2- | tr -d '[:space:]' || true; }
MANIFEST_URL="$(cfg_get manifest_url)"
[ "$SIMULATE" = "1" ] && [ -z "$MANIFEST_URL" ] && MANIFEST_URL="https://example.invalid/manifest.txt"
VERSION="$(cat "$VERSION_FILE" 2>/dev/null || echo 0.1.0)"
active_slot() {
  local c="${GEPAMA_SIM_CMDLINE:-}"
  [ -n "$c" ] || c="$(cat /proc/cmdline 2>/dev/null || true)"
  case "$c" in *GEPAMA_SYS_B*) echo B;; *) echo A;; esac
}
ACTIVE="$(active_slot)"; [ "$ACTIVE" = "A" ] && PASSIVE="B" || PASSIVE="A"
write_state() {
  printf '{"version":"%s","active_slot":"%s","passive_slot":"%s","status":"%s","ts":%s}\n' \
    "$VERSION" "$ACTIVE" "$PASSIVE" "$1" "$(date +%s)" > "$STATE.tmp" && mv "$STATE.tmp" "$STATE"
  cat "$STATE"
}
fetch_manifest() {
  case "$MANIFEST_URL" in https://*) ;; *) echo "gepama-ota: manifest_url must be https" >&2; return 1;; esac
  if [ "$SIMULATE" = "1" ]; then
    printf 'version=%s\nbundle_url=https://example.invalid/gepama.squashfs\n' "${GEPAMA_SIM_OTA_VERSION:-$VERSION}" > "$OTA_DIR/manifest.txt.tmp"
  else
    curl -fsSL --max-time 30 "$MANIFEST_URL" -o "$OTA_DIR/manifest.txt.tmp"
  fi
  mv "$OTA_DIR/manifest.txt.tmp" "$OTA_DIR/manifest.txt"
}
manifest_get() { grep -E "^$1=" "$OTA_DIR/manifest.txt" | tail -1 | cut -d= -f2-; }
case "$CMD" in
  status) write_state idle ;;
  check)
    [ -n "$MANIFEST_URL" ] || { echo "gepama-ota: no manifest_url in $CONF"; write_state unconfigured; exit 0; }
    fetch_manifest
    REMOTE="$(manifest_get version)"
    if [ "$REMOTE" != "$VERSION" ] && [ -n "$REMOTE" ]; then write_state "update-available:$REMOTE"; else write_state up-to-date; fi
    ;;
  apply)
    [ "$PASSIVE" != "$ACTIVE" ] || { echo "gepama-ota: passive==active, refusing" >&2; exit 1; }
    [ -n "$MANIFEST_URL" ] || { echo "gepama-ota: no manifest_url" >&2; exit 1; }
    fetch_manifest
    BUNDLE_URL="$(manifest_get bundle_url)"; SIG_URL="$(manifest_get sig_url)"; SHA_URL="$(manifest_get sha256_url)"
    case "$BUNDLE_URL" in https://*) ;; *) echo "gepama-ota: bundle_url must be https" >&2; exit 1;; esac
    if [ "$SIMULATE" = "1" ]; then
      echo "[SIM] download bundle+sig+sha256 to $OTA_DIR/*.tmp (max 768MB)"
      echo "[SIM] sha256sum -c + openssl dgst -sha256 -verify $PUBKEY BEFORE partition write"
      echo "[SIM] dd bundle -> /dev/disk/by-partlabel/GEPAMA_SYS_$PASSIVE bs=4M conv=fsync"
      echo "[SIM] tryboot.txt -> cmdline slot $PASSIVE; sync; reboot \"0 tryboot\" (not executed)"
      write_state simulate-apply-ok; exit 0
    fi
    curl -fsSL --max-filesize 805306368 "$BUNDLE_URL" -o "$OTA_DIR/bundle.squashfs.tmp"
    curl -fsSL "$SIG_URL" -o "$OTA_DIR/bundle.sig.tmp"
    curl -fsSL "$SHA_URL" -o "$OTA_DIR/bundle.sha256.tmp"
    SIZE="$(stat -c %s "$OTA_DIR/bundle.squashfs.tmp")"
    [ "$SIZE" -le 805306368 ] || { echo "gepama-ota: bundle >768MB, refusing" >&2; exit 1; }
    (cd "$OTA_DIR" && sed 's| .*|  bundle.squashfs.tmp|' bundle.sha256.tmp | sha256sum -c -)
    # Keyring: 2 Ed25519 keys (active+backup) in /etc/gepama/ota-keys/
    ok=0; for k in /etc/gepama/ota-keys/*.pub "$PUBKEY"; do
      [ -f "$k" ] || continue
      if openssl pkeyutl -verify -pubin -inkey "$k" -rawin \
           -in "$OTA_DIR/bundle.squashfs.tmp" \
           -sigfile "$OTA_DIR/bundle.sig.tmp" 2>/dev/null; then ok=1; break; fi
      if openssl dgst -sha256 -verify "$k" \
           -signature "$OTA_DIR/bundle.sig.tmp" \
           "$OTA_DIR/bundle.squashfs.tmp" 2>/dev/null; then ok=1; break; fi
    done
    [ "$ok" = 1 ] || { echo "gepama-ota: signature verify failed" >&2; exit 1; }
    mv "$OTA_DIR/bundle.squashfs.tmp" "$OTA_DIR/bundle.squashfs"
    dd if="$OTA_DIR/bundle.squashfs" of="/dev/disk/by-partlabel/GEPAMA_SYS_$PASSIVE" bs=4M conv=fsync status=progress
    { cat "$BOOT/config.txt"; echo "cmdline=cmdline_$(printf '%s' "$PASSIVE" | tr 'AB' 'ab').txt"; } > "$BOOT/tryboot.txt.tmp"
    mv "$BOOT/tryboot.txt.tmp" "$BOOT/tryboot.txt"; sync
    write_state tryboot-pending
    reboot "0 tryboot"
    ;;
  commit)
    # After healthy boot on new slot: make it permanent.
    SRC="$BOOT/cmdline_$(printf '%s' "$ACTIVE" | tr 'AB' 'ab').txt"
    if [ "$SIMULATE" = "1" ]; then echo "[SIM] cp $SRC -> $BOOT/cmdline.txt atomically; rm tryboot.txt"; write_state simulate-commit-ok; exit 0; fi
    cp "$BOOT/cmdline.txt" "$BOOT/cmdline.txt.bak" 2>/dev/null || true
    cp "$SRC" "$BOOT/cmdline.txt.tmp" && sync && mv "$BOOT/cmdline.txt.tmp" "$BOOT/cmdline.txt" && sync
    cmp -s "$SRC" "$BOOT/cmdline.txt" || { echo "gepama-ota: commit verify failed" >&2; exit 1; }
    rm -f "$BOOT/tryboot.txt"; sync; write_state committed
    ;;
  *) echo "Usage: gepama-ota.sh check|apply|commit|status [--simulate]" >&2; exit 2;;
esac
