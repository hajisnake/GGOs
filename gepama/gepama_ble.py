#!/usr/bin/env python3
"""GepaGemaOS BLE control daemon — original work for GepaGemaOS (Gemini + Muse).

Custom GATT service (our own UUIDs, Gemini protocol design):
  SERVICE  a0e10000-6765-7061-6d61-000000000001
  CMD      a0e10001-...  Write Encrypted, compact JSON < 120 bytes,
                         no chunking (negotiated MTU 185-247)
  STATE    a0e10002-...  Read/Notify compact state, on change / 5s
           e.g. {"m":"vehicle","t":1,"vol":70,"cpu":42,"tmp":54,
                 "uv":0,"ip":"192.168.4.1"}
  NONCE    a0e10003-...  anti-replay nonce for dangerous commands,
                         expires after 15 seconds

Compact commands (long forms also accepted by the simulator):
  {"c":"auth","pin":"123456"}        {"c":"status"}
  {"c":"mode","v":"tv|vehicle|kiosk|desktop|headless"}
  {"c":"tether","v":1,"ssid":"..."}  (password change = dangerous)
  {"c":"media","v":"play|pause"}     {"c":"vol","v":70}
  {"c":"ptt"}                        voice push-to-talk trigger only,
                                     never raw audio over BLE
  {"c":"health"} {"c":"ota_chk"}     {"c":"sys","v":"reboot|shutdown"}
  (sys always requires nonce; ota_chk is read-only)
Dangerous commands first return {"ok":1,"nonce":"...","exp":15};
resend the same command with "n":"<nonce>" within 15s to execute.

Security: bonding/pairing only in a 60s setup window with passkey,
application PIN auth, no control without authentication, dangerous
commands need nonce confirmation. Big data/OTA/files go over WiFi.

Modes: --simulate (stdin/stdout JSON lines, actions logged only,
safe on x86), --socket PATH (Unix socket), default BlueZ D-Bus
(degrades with a clear message; hardware path not yet Pi-tested).
"""

import argparse
import hmac
import json
import os
import secrets
import socket
import subprocess
import sys
import time
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
from gepama_core import (  # noqa: E402
    MODES,
    cfg_bool,
    collect_status,
    load_config,
    set_mode_override,
)

VERSION = "0.1.0"
SERVICE_UUID = "a0e10000-6765-7061-6d61-000000000001"
CMD_CHAR_UUID = "a0e10001-6765-7061-6d61-000000000001"
STATE_CHAR_UUID = "a0e10002-6765-7061-6d61-000000000001"
NONCE_CHAR_UUID = "a0e10003-6765-7061-6d61-000000000001"

MAX_MESSAGE_BYTES = 120
NONCE_TTL_SECONDS = 15
DANGEROUS = {"shutdown", "reboot", "ota_apply"}

# Compact command aliases -> canonical names
ALIASES = {
    "mode": "set_mode",
    "tether": "wifi_tether",
    "vol": "volume",
    "ptt": "voice_ptt",
    "health": "status",
    "ota_chk": "ota_check",
}


def compact_state(status):
    """STATE characteristic payload (Gemini compact format)."""
    throttled = status["health"].get("throttled") or {}
    tether = status["network"]["tether"]
    interfaces = status["network"].get("interfaces") or []
    ip = tether.get("ap_ip") or next(
        (i.get("ipv4") for i in interfaces if i.get("ipv4")), None)
    load = status["system"].get("load_average") or [0]
    return {
        "m": status["mode"],
        "t": 1 if tether.get("mode") in ("tether", "ap_router") else 0,
        "vol": status.get("media_volume"),
        "cpu": round(load[0] * 25) if load else None,  # rough % of 4 cores
        "tmp": status["health"].get("cpu_temperature_c"),
        "uv": 1 if throttled.get("under_voltage_now") else 0,
        "ip": ip,
        "mic": 1 if status["voice"].get("mic_detected") else 0,
        "warn": len(status.get("warnings") or []),
    }


class BleController:
    """Protocol state machine, transport-independent and testable."""

    def __init__(self, cfg, simulate=True, action_log=None, clock=time.time):
        self.cfg = cfg
        self.simulate = simulate
        self.authenticated = False
        self._nonces = {}  # nonce -> (action, detail, expires_at)
        self.action_log = action_log if action_log is not None else []
        self._clock = clock

    def _pin(self):
        return str(self.cfg.get("ble_pin") or "")

    def status_summary(self):
        return compact_state(collect_status(self.cfg))

    def _execute(self, action, detail=None):
        detail = detail or {}
        self.action_log.append({"action": action, "detail": detail,
                                "simulate": self.simulate,
                                "ts": int(self._clock())})
        if self.simulate:
            return {"executed": False, "simulated": True, "action": action}
        try:
            if action == "set_mode":
                set_mode_override(self.cfg, detail["mode"])
            elif action == "wifi_tether":
                subprocess.run(
                    ["/opt/gepama/gepama-net.sh",
                     "ap_router" if detail.get("on") else "client"],
                    timeout=30, check=False)
            elif action == "voice_ptt":
                subprocess.run(["/opt/gepama/gepama-voice.sh", "record-once"],
                               timeout=30, check=False)
            elif action in ("reboot", "shutdown"):
                subprocess.run(
                    ["systemctl",
                     "reboot" if action == "reboot" else "poweroff"],
                    timeout=30, check=False)
            elif action in ("media", "volume"):
                return self._media(action, detail)
            elif action == "ota_check":
                return {"executed": True, "action": action,
                        "update_available": Path(
                            "/data/gepama/ota-available").exists()}
            else:
                return {"executed": False, "error": "unknown action"}
        except (OSError, subprocess.TimeoutExpired, ValueError) as exc:
            return {"executed": False, "error": str(exc)}
        return {"executed": True, "action": action}

    def _media(self, action, detail):
        sock_path = "/run/gepama/mpv.sock"
        if not Path(sock_path).exists():
            return {"executed": False, "error": "media not playing"}
        if action == "volume":
            command = ["set_property", "volume", detail.get("value", 50)]
        else:
            command = ["set_property", "pause",
                       detail.get("action") == "pause"]
        client = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
        client.settimeout(3)
        client.connect(sock_path)
        client.sendall((json.dumps({"command": command}) + "\n").encode())
        client.close()
        return {"executed": True, "action": action}

    def handle(self, message, raw_bytes=None):
        if not isinstance(message, dict):
            return {"ok": 0, "error": "message must be a JSON object"}
        if raw_bytes is not None and raw_bytes > MAX_MESSAGE_BYTES:
            return {"ok": 0,
                    "error": "message >120B; BLE is control-only, use WiFi"}
        cmd = str(message.get("c") or message.get("cmd") or "")
        cmd = ALIASES.get(cmd, cmd)

        if cmd == "auth":
            pin = self._pin()
            if not pin:
                return {"ok": 0,
                        "error": "ble_pin not configured on device"}
            if hmac.compare_digest(str(message.get("pin") or ""), pin):
                self.authenticated = True
                return {"ok": 1, "auth": 1, "state": self.status_summary()}
            return {"ok": 0, "error": "wrong PIN"}

        if not self.authenticated:
            return {"ok": 0, "error": "not authenticated"}

        if cmd == "status":
            return {"ok": 1, "state": self.status_summary()}

        if cmd == "sys":
            action = str(message.get("v") or "").lower()
            if action not in ("reboot", "shutdown"):
                return {"ok": 0, "error": "sys v=reboot|shutdown"}
            cmd = action

        # Normalise detail per command.
        if cmd == "set_mode":
            detail = {"mode": str(message.get("v") or message.get("mode")
                                  or "").lower()}
            if detail["mode"] not in MODES:
                return {"ok": 0, "error": "mode tv|vehicle|kiosk|desktop|headless"}
        elif cmd == "wifi_tether":
            detail = {"on": bool(message.get("v", message.get("on"))),
                      "ssid": message.get("ssid")}
            if message.get("password"):
                detail["password"] = "***"
        elif cmd == "media":
            detail = {"action": str(message.get("v")
                                    or message.get("action") or "")}
            if detail["action"] not in ("play", "pause"):
                return {"ok": 0, "error": "media play|pause"}
        elif cmd == "volume":
            try:
                value = int(message.get("v", message.get("value", 50)))
            except (TypeError, ValueError):
                return {"ok": 0, "error": "volume must be 0-100"}
            if not 0 <= value <= 100:
                return {"ok": 0, "error": "volume must be 0-100"}
            detail = {"value": value}
        else:
            detail = {}

        dangerous = cmd in DANGEROUS or (
            cmd == "wifi_tether" and message.get("password"))
        if dangerous:
            nonce = str(message.get("n") or "")
            pending = self._nonces.pop(nonce, None) if nonce else None
            if nonce and pending is None:
                return {"ok": 0, "error": "bad_nonce"}
            if pending is None:
                fresh = secrets.token_hex(3)  # hex6
                self._nonces[fresh] = (cmd, detail,
                                       self._clock() + NONCE_TTL_SECONDS)
                return {"ok": 1, "need_nonce": 1, "nonce": fresh,
                        "exp": NONCE_TTL_SECONDS}
            action, saved_detail, expires = pending
            if self._clock() > expires:
                return {"ok": 0, "error": "nonce expired, retry"}
            if action != cmd:
                return {"ok": 0, "error": "nonce does not match command"}
            return {"ok": 1, "result": self._execute(action, saved_detail)}

        if cmd in ("set_mode", "wifi_tether", "media", "volume",
                   "voice_ptt", "ota_check"):
            return {"ok": 1, "result": self._execute(cmd, detail)}
        return {"ok": 0, "error": "unknown cmd: %s" % cmd}


def run_simulator(cfg, instream=None, outstream=None):
    instream = instream or sys.stdin
    outstream = outstream or sys.stdout
    controller = BleController(cfg, simulate=True)
    print(json.dumps({"ok": 1, "gepama_ble": "simulate",
                      "service": SERVICE_UUID,
                      "hint": 'one compact JSON per line, auth first: '
                              '{"c":"auth","pin":"..."}'}),
          file=outstream, flush=True)
    for line in instream:
        line = line.strip()
        if not line:
            continue
        try:
            response = controller.handle(
                json.loads(line), raw_bytes=len(line.encode("utf-8")))
        except ValueError as exc:
            response = {"ok": 0, "error": "invalid JSON: %s" % exc}
        print(json.dumps(response), file=outstream, flush=True)
    return 0


def run_socket_server(cfg, path, simulate=True):
    if Path(path).exists():
        Path(path).unlink()
    server = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
    server.bind(path)
    server.listen(1)
    print("gepama-ble: protocol socket at %s (simulate=%s)"
          % (path, simulate), flush=True)
    try:
        while True:
            conn, _ = server.accept()
            controller = BleController(cfg, simulate=simulate)
            buf = b""
            with conn:
                while True:
                    data = conn.recv(4096)
                    if not data:
                        break
                    buf += data
                    while b"\n" in buf:
                        line, buf = buf.split(b"\n", 1)
                        if not line.strip():
                            continue
                        try:
                            response = controller.handle(
                                json.loads(line.decode("utf-8")),
                                raw_bytes=len(line))
                        except ValueError as exc:
                            response = {"ok": 0, "error": str(exc)}
                        conn.sendall((json.dumps(response) + "\n").encode())
    except KeyboardInterrupt:
        pass
    finally:
        server.close()
        if Path(path).exists():
            Path(path).unlink()
    return 0


def run_bluez(cfg):
    """BlueZ D-Bus GATT server; degrades clearly when unavailable.

    Full GATT registration needs python3-dbus + PyGObject on the Pi
    plus hardware testing. The protocol (BleController) is transport
    independent and exercised by --simulate; v0.1 does not claim the
    hardware BLE path works yet.
    """
    try:
        import dbus  # noqa: F401
        from gi.repository import GLib  # noqa: F401
    except ImportError as exc:
        print("gepama-ble: BlueZ D-Bus bindings unavailable (%s)." % exc,
              file=sys.stderr)
        print("gepama-ble: install python3-dbus + python3-gi on the Pi, "
              "or run --simulate for protocol testing.", file=sys.stderr)
        return 1
    print("gepama-ble: BlueZ bindings present, but GATT registration is "
          "not hardware-tested yet in v0.1; refusing to claim BLE "
          "control works. Use --simulate.", file=sys.stderr)
    return 1


def write_ble_status(cfg, state):
    path = Path(cfg.get("ble_status_file") or "/run/gepama/ble.json")
    try:
        path.parent.mkdir(parents=True, exist_ok=True)
        tmp = path.with_suffix(".tmp")
        tmp.write_text(json.dumps({
            "state": state, "service_uuid": SERVICE_UUID,
            "enabled": cfg_bool(cfg, "ble_enabled"),
            "ts": int(time.time()),
        }) + "\n", encoding="utf-8")
        tmp.replace(path)
    except OSError:
        pass


def main(argv=None):
    parser = argparse.ArgumentParser(prog="gepama-ble", description=__doc__)
    parser.add_argument("--config", help="path to gepama.conf")
    parser.add_argument("--simulate", action="store_true",
                        help="protocol over stdin/stdout, actions logged only")
    parser.add_argument("--socket", metavar="PATH",
                        help="protocol over Unix socket (local testing)")
    parser.add_argument("--version", action="version",
                        version="GepaGemaOS ble %s" % VERSION)
    args = parser.parse_args(argv)

    cfg = load_config(args.config)
    if os.environ.get("GEPAMA_BLE_PIN"):
        cfg["ble_pin"] = os.environ["GEPAMA_BLE_PIN"]
    if args.simulate:
        write_ble_status(cfg, "simulate")
        return run_simulator(cfg)
    if args.socket:
        write_ble_status(cfg, "socket")
        return run_socket_server(cfg, args.socket, simulate=True)
    if not cfg_bool(cfg, "ble_enabled"):
        print("gepama-ble: ble_enabled=false in config, exiting")
        write_ble_status(cfg, "disabled")
        return 0
    write_ble_status(cfg, "starting")
    return run_bluez(cfg)


if __name__ == "__main__":
    raise SystemExit(main())
