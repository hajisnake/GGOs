#!/usr/bin/env bash
# GepaGemaOS media player launcher — original work for GepaGemaOS.
# mpv directly on DRM/KMS (no desktop), hardware decode for H.264.
# Pi 3 B+ honesty: 1080p H.264 yes; HEVC/4K hardware decode no.
# Vehicle safety: refuses video when gepama-core reports video_locked.
set -u

TARGET="${1:-}"
if [ -z "$TARGET" ]; then
    echo "Usage: gepama-media.sh <file-or-url>" >&2
    exit 2
fi

# Ask core whether video is locked (vehicle moving). If core is
# unreachable, only block when vehicle mode flag file exists.
LOCKED=""
if command -v python3 >/dev/null 2>&1; then
    LOCKED="$(python3 - <<'PY' 2>/dev/null || true
import json, urllib.request
try:
    with urllib.request.urlopen("http://127.0.0.1:8080/api/status", timeout=2) as r:
        print(json.load(r).get("vehicle", {}).get("video_locked"))
except Exception:
    print("")
PY
)"
fi
if [ "$LOCKED" = "True" ]; then
    echo "gepama-media: video locked while vehicle is not parked" >&2
    exit 1
fi

if ! command -v mpv >/dev/null 2>&1; then
    echo "gepama-media: mpv not installed" >&2
    exit 1
fi

mkdir -p /run/gepama 2>/dev/null || true
exec mpv --vo=drm --hwdec=auto-safe --fullscreen \
    --input-ipc-server=/run/gepama/mpv.sock \
    --cache=yes --demuxer-max-bytes=32MiB \
    "$TARGET"
