#!/usr/bin/env bash
# GepaGemaOS health gate — original work for GepaGemaOS (Gemini + Muse).
# Polls gepama-core /healthz; on success starts gepama-healthy.target
# and marks the OTA slot good. Run by gepama-healthcheck.service.
set -u

URL="${GEPAMA_HEALTH_URL:-http://127.0.0.1:8080/healthz}"
TRIES="${GEPAMA_HEALTH_TRIES:-25}"

if [ "${1:-}" = "--simulate" ]; then
    echo "[SIM] poll $URL up to $TRIES times"
    echo "[SIM] systemctl start gepama-healthy.target"
    echo "[SIM] rauc mark-good (if RAUC present)"
    exit 0
fi

i=0
while [ "$i" -lt "$TRIES" ]; do
    if python3 -c "
import sys, urllib.request
try:
    with urllib.request.urlopen('$URL', timeout=2) as r:
        sys.exit(0 if r.status == 200 else 1)
except Exception:
    sys.exit(1)
"; then
        echo "gepama-health: core healthy after $i retries"
        mkdir -p /run/gepama
        touch /run/gepama/healthy
        systemctl start gepama-healthy.target || true
        systemctl start gepama-ota-commit.service || true
        exit 0
    fi
    i=$((i + 1))
    sleep 2
done
echo "gepama-health: core NOT healthy after $TRIES retries" >&2
exit 1
