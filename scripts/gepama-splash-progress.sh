#!/usr/bin/env bash
# GepaGemaOS psplash progress hook — original (Gemini design).
# Usage: gepama-splash-progress.sh udev|net|core|healthy|quit|<0-100>
# Silent exit 0 when psplash/FIFO absent (headless-safe).
set -u
FIFO="${GEPAMA_PSPLASH_FIFO:-}"
if [ -z "$FIFO" ]; then
  for c in /run/psplash_fifo /tmp/psplash_fifo; do [ -p "$c" ] && FIFO="$c" && break; done
fi
[ -n "$FIFO" ] && [ -p "$FIFO" ] || exit 0
case "${1:-}" in
  udev)    echo "PROGRESS 20" > "$FIFO" ;;
  net)     echo "PROGRESS 45" > "$FIFO" ;;
  core)    echo "PROGRESS 75" > "$FIFO" ;;
  healthy) echo "PROGRESS 100" > "$FIFO" ;;
  quit)    echo "QUIT" > "$FIFO"; sleep 0.2 ;;
  ''|*[!0-9]*) exit 0 ;;
  *)       echo "PROGRESS $1" > "$FIFO" ;;
esac
exit 0
