#!/usr/bin/env bash
# GepaGemaOS Tailscale control — off until user adds auth key.
# Auth key: /data/config/tailscale-authkey (chmod 600, never baked).
# Subnet router / exit node: off unless config confirms explicitly.
set -eu
CMD="${1:-status}"; SIMULATE=0; [ "${2:-}" = "--simulate" ] && SIMULATE=1
CFG="${GEPAMA_CFG_DIR:-/data/config}"; RUN="${GEPAMA_RUN_DIR:-/run/gepama}"
KEY="$CFG/tailscale-authkey"; STATE="$RUN/tailscale.json"
mkdir -p "$RUN" 2>/dev/null || true
HOST="$(cat "$CFG/hostname" 2>/dev/null || echo GepaGemaOS)"
case "$CMD" in
  status)
    if [ "$SIMULATE" = "1" ] || ! command -v tailscale >/dev/null 2>&1; then
      printf '{"installed":%s,"configured":%s,"hostname":"%s"}\n' \
        "$([ "$SIMULATE" = 1 ] && echo true || echo false)" \
        "$([ -r "$KEY" ] && echo true || echo false)" "$HOST" | tee "$STATE"
    else tailscale status --json > "$STATE.tmp" 2>/dev/null && mv "$STATE.tmp" "$STATE" || echo '{"status":"down"}' > "$STATE"; cat "$STATE"; fi ;;
  up)
    if [ "$SIMULATE" = "1" ]; then echo "[SIM] tailscaled + tailscale up --hostname=$HOST (auth key from $KEY, not baked)"; exit 0; fi
    [ -r "$KEY" ] || { echo "gepama-tailscale: no auth key at $KEY (add via Web UI)" >&2; exit 1; }
    chmod 600 "$KEY"
    EXTRA=""
    # Only with explicit confirmation flags in /data/config/tailscale.conf
    grep -q '^subnet_router=confirmed' "$CFG/tailscale.conf" 2>/dev/null && EXTRA="$EXTRA --advertise-routes=192.168.4.0/24"
    grep -q '^exit_node=confirmed' "$CFG/tailscale.conf" 2>/dev/null && EXTRA="$EXTRA --advertise-exit-node"
    if [ "$SIMULATE" = "1" ]; then echo "[SIM] tailscaled + tailscale up --hostname=$HOST --authkey=file:$KEY $EXTRA"; exit 0; fi
    systemctl start tailscaled.service
    # shellcheck disable=SC2086
    tailscale up --hostname="$HOST" --authkey="file:$KEY" $EXTRA ;;
  down) [ "$SIMULATE" = "1" ] && echo "[SIM] tailscale down" || tailscale down ;;
  *) echo "Usage: gepama-tailscale.sh status|up|down [--simulate]" >&2; exit 2;;
esac
