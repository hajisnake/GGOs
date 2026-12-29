#!/usr/bin/env bash
# gepama ask — terminal AI assistant (also: gepama ask --log)
set -eu
if [ "${1:-}" = "--log" ]; then
  journalctl -n 100 --no-pager 2>/dev/null | tail -100 > /tmp/gepa-log.txt || true
  exec python3 -c "import sys; sys.path.insert(0,'/opt/gepama'); import gepama_ai; print(gepama_ai.chat('Ringkas log ini:\n'+open('/tmp/gepa-log.txt').read()[-4000:])['reply'])"
fi
exec python3 -c "import sys; sys.path.insert(0,'/opt/gepama'); import gepama_ai; print(gepama_ai.chat(' '.join(sys.argv[1:]))['reply'])" "$@"
