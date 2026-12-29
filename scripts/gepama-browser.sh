#!/usr/bin/env bash
# GepaGemaOS desktop browser launcher: Falkon if installed (evaluated,
# QtWebEngine), else lightest available. Cache on /data.
set -u
URL="${1:-http://127.0.0.1:8080/}"
export HOME="${HOME:-/var/lib/gepama}"
mkdir -p /data/browser-cache 2>/dev/null || true
for b in falkon netsurf epiphany midori cog; do
  if command -v "$b" >/dev/null 2>&1; then
    case "$b" in
      falkon) exec falkon --no-remote "$URL" ;;
      *) exec "$b" "$URL" ;;
    esac
  fi
done
echo "gepama-browser: no browser installed" >&2; exit 1
