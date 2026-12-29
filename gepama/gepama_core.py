#!/usr/bin/env python3
"""GepaGemaOS core daemon — original work for GepaGemaOS (Gemini + Muse).

Stdlib-only. Responsibilities:
  * mode detection (tv / vehicle / kiosk / headless / recovery)
  * health monitoring (temperature, vcgencmd throttled/undervoltage,
    RAM, disk, uptime, load, zram, A/B slot)
  * lightweight web UI + JSON API on port 8080 (configurable)

Runs on a Raspberry Pi 3 Model B+ and also on x86 for testing: every
Pi-specific probe degrades to ``None``/``unknown`` when the hardware
files are absent instead of crashing.
"""

import argparse
import configparser
import json
import os
import platform
import shutil
import socket
import subprocess
import sys
import threading
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from urllib.parse import parse_qs, urlparse

VERSION = "0.1.0"
FIRMWARE = "GepaGemaOS"
MODES = ("tv", "vehicle", "kiosk", "desktop", "headless", "recovery")

DEFAULT_CONFIG_PATHS = ("/etc/gepama/gepama.conf",)
DEFAULTS = {
    "mode": "auto",
    "host": "0.0.0.0",
    "port": "8080",
    "api_token": "",
    "state_file": "/var/lib/gepama/state.json",
    "mode_override_file": "/data/gepama/mode",
    "health_file": "/run/gepama/health.json",
    "power_status_file": "/run/gepama/power.json",
    "kiosk_url": "http://127.0.0.1:8080/",
    "ssh_enabled_modes": "headless,recovery",
    "hotspot_enabled": "false",
    "hotspot_ssid": "GepaGemaOS-Setup",
    "hotspot_ip": "192.168.4.1",
    "net_mode": "client",
    "ap_ssid": "",
    "ap_password": "",
    "ap_ip": "192.168.4.1",
    "ap_channel": "6",
    "ap_band": "2.4",
    "ap_max_clients": "10",
    "ap_country": "ID",
    "tether_upstream": "auto",
    "net_status_file": "/run/gepama/net.json",
    "dnsmasq_leases_file": "/run/gepama/dnsmasq.leases",
    "voice_enabled": "false",
    "voice_status_file": "/run/gepama/voice.json",
    "mic_device": "auto",
    "speaker_device": "auto",
    "wake_word_enabled": "false",
    "stt_engine": "cloud",
    "tts_engine": "piper",
    "ai_backend": "muse-cli",
    "ble_enabled": "false",
    "ble_pin": "",
    "ble_status_file": "/run/gepama/ble.json",
    "vehicle_enabled": "false",
    "ignition_gpio": "17",
    "handbrake_gpio": "",
    "shutdown_delay_seconds": "18",
    "power_dry_run": "true",
    "recovery_flag_file": "/data/gepama/recovery",
}


# --------------------------------------------------------------------------
# Config
# --------------------------------------------------------------------------

def load_config(path=None):
    """Load simple INI config; missing file -> built-in defaults.

    Sections are flattened: [gepama] keys and [vehicle] keys (prefixed
    vehicle_ where needed) end up in one dict of strings.
    """
    cfg = dict(DEFAULTS)
    candidates = [path] if path else list(DEFAULT_CONFIG_PATHS)
    env_path = os.environ.get("GEPAMA_CONFIG")
    if env_path and not path:
        candidates = [env_path]
    for cand in candidates:
        if cand and Path(cand).is_file():
            parser = configparser.ConfigParser()
            parser.optionxform = str
            parser.read(cand, encoding="utf-8")
            for section in parser.sections():
                for key, value in parser.items(section):
                    cfg[key.strip().lower()] = value.strip()
            cfg["_config_path"] = cand
            break
    else:
        cfg["_config_path"] = None
    if os.environ.get("GEPAMA_STATE_FILE"):
        cfg["state_file"] = os.environ["GEPAMA_STATE_FILE"]
    return cfg


def cfg_bool(cfg, key, default=False):
    raw = str(cfg.get(key, "")).strip().lower()
    if raw in ("1", "true", "yes", "on"):
        return True
    if raw in ("0", "false", "no", "off", ""):
        return False
    return default


def cfg_int(cfg, key, default):
    try:
        return int(str(cfg.get(key, "")).strip())
    except (TypeError, ValueError):
        return default


# --------------------------------------------------------------------------
# Probes (all degrade gracefully off-Pi)
# --------------------------------------------------------------------------

def read_text(path):
    try:
        return Path(path).read_text(encoding="utf-8", errors="replace").strip()
    except OSError:
        return None


def device_model():
    raw = read_text("/proc/device-tree/model")
    if raw:
        return raw.rstrip("\x00")
    return None


def is_raspberry_pi(model=None):
    model = model if model is not None else device_model()
    return bool(model and "Raspberry Pi" in model)


def detect_hdmi(drm_root="/sys/class/drm"):
    """True/False if a DRM connector reports state, else None (unknown)."""
    root = Path(drm_root)
    if not root.is_dir():
        return None
    seen = False
    try:
        entries = list(root.iterdir())
    except OSError:
        return None
    for entry in entries:
        status = read_text(entry / "status")
        if status is None:
            continue
        seen = True
        if status == "connected":
            return True
    return False if seen else None


def cpu_temperature_c():
    raw = read_text("/sys/class/thermal/thermal_zone0/temp")
    if raw:
        try:
            value = float(raw)
            return round(value / 1000.0, 1) if value > 1000 else round(value, 1)
        except ValueError:
            pass
    out = run_vcgencmd("measure_temp")
    if out and "=" in out:
        try:
            return round(float(out.split("=", 1)[1].replace("'C", "")), 1)
        except ValueError:
            return None
    return None


def run_vcgencmd(*args):
    exe = shutil.which("vcgencmd")
    if not exe:
        return None
    try:
        proc = subprocess.run(
            [exe, *args], capture_output=True, text=True, timeout=3, check=False
        )
    except (OSError, subprocess.TimeoutExpired):
        return None
    if proc.returncode != 0:
        return None
    return proc.stdout.strip()


# vcgencmd get_throttled bit meanings (Raspberry Pi firmware documentation)
THROTTLED_BITS = {
    0: "under_voltage_now",
    1: "arm_frequency_capped_now",
    2: "throttled_now",
    3: "soft_temperature_limit_now",
    16: "under_voltage_occurred",
    17: "arm_frequency_capped_occurred",
    18: "throttled_occurred",
    19: "soft_temperature_limit_occurred",
}


def parse_throttled(value):
    """Parse 'throttled=0x50000' / '0x50000' / int into flag dict."""
    if value is None:
        return None
    if isinstance(value, str):
        text = value.strip()
        if "=" in text:
            text = text.split("=", 1)[1].strip()
        try:
            number = int(text, 16) if text.lower().startswith("0x") else int(text)
        except ValueError:
            return None
    else:
        number = int(value)
    flags = {name: bool(number & (1 << bit)) for bit, name in THROTTLED_BITS.items()}
    flags["raw"] = "0x%x" % number
    flags["healthy"] = number == 0
    return flags


def throttled_status():
    out = run_vcgencmd("get_throttled")
    return parse_throttled(out) if out else None


def parse_meminfo(text):
    info = {}
    for line in (text or "").splitlines():
        if ":" not in line:
            continue
        key, rest = line.split(":", 1)
        parts = rest.split()
        if parts and parts[0].isdigit():
            info[key.strip()] = int(parts[0]) * 1024  # kB -> bytes
    return info


def memory_status():
    info = parse_meminfo(read_text("/proc/meminfo") or "")
    total = info.get("MemTotal")
    available = info.get("MemAvailable", info.get("MemFree"))
    if not total:
        return {"total_bytes": None, "available_bytes": None, "used_percent": None}
    used_pct = None
    if available is not None:
        used_pct = round(100.0 * (total - available) / total, 1)
    return {
        "total_bytes": total,
        "available_bytes": available,
        "used_percent": used_pct,
        "swap_total_bytes": info.get("SwapTotal"),
        "swap_free_bytes": info.get("SwapFree"),
    }


def zram_status(swaps_text=None):
    text = swaps_text if swaps_text is not None else (read_text("/proc/swaps") or "")
    devices = []
    for line in text.splitlines()[1:]:
        parts = line.split()
        if len(parts) >= 4 and "zram" in parts[0]:
            try:
                devices.append(
                    {
                        "device": parts[0],
                        "size_bytes": int(parts[2]) * 1024,
                        "used_bytes": int(parts[3]) * 1024,
                    }
                )
            except ValueError:
                continue
    return {"active": bool(devices), "devices": devices}


def disk_status(path="/"):
    try:
        usage = shutil.disk_usage(path)
    except OSError:
        return {"path": path, "total_bytes": None, "free_bytes": None,
                "used_percent": None}
    used_pct = round(100.0 * usage.used / usage.total, 1) if usage.total else None
    return {
        "path": path,
        "total_bytes": usage.total,
        "free_bytes": usage.free,
        "used_percent": used_pct,
    }


def uptime_seconds():
    raw = read_text("/proc/uptime")
    if raw:
        try:
            return float(raw.split()[0])
        except (ValueError, IndexError):
            return None
    return None


def load_average():
    try:
        return [round(v, 2) for v in os.getloadavg()]
    except OSError:
        return None


def ab_slot(cmdline=None):
    """Detect A/B slot from kernel cmdline gepama.slot=a|b or root= label."""
    text = cmdline if cmdline is not None else (read_text("/proc/cmdline") or "")
    for token in text.split():
        if token.startswith("gepama.slot="):
            value = token.split("=", 1)[1].strip().lower()
            if value in ("a", "b"):
                return value
    return None


def ipv4_of(iface):
    try:
        import fcntl
        import struct

        sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
        try:
            packed = fcntl.ioctl(
                sock.fileno(),
                0x8915,  # SIOCGIFADDR
                struct.pack("256s", iface[:15].encode()),
            )
            return socket.inet_ntoa(packed[20:24])
        finally:
            sock.close()
    except Exception:
        return None


def network_status():
    interfaces = []
    root = Path("/sys/class/net")
    if root.is_dir():
        for entry in sorted(root.iterdir()):
            if entry.name == "lo":
                continue
            interfaces.append(
                {
                    "name": entry.name,
                    "operstate": read_text(entry / "operstate"),
                    "mac": read_text(entry / "address"),
                    "ipv4": ipv4_of(entry.name),
                }
            )
    ssid = None
    iwgetid = shutil.which("iwgetid")
    if iwgetid:
        try:
            proc = subprocess.run(
                [iwgetid, "-r"], capture_output=True, text=True, timeout=2,
                check=False,
            )
            if proc.returncode == 0 and proc.stdout.strip():
                ssid = proc.stdout.strip()
        except (OSError, subprocess.TimeoutExpired):
            ssid = None
    return {"hostname": socket.gethostname(), "interfaces": interfaces,
            "wifi_ssid": ssid}


def default_route_iface(route_text=None):
    text = route_text if route_text is not None else (read_text("/proc/net/route") or "")
    for line in text.splitlines()[1:]:
        parts = line.split()
        # Iface Destination Gateway Flags ... Destination 00000000 = default
        if len(parts) >= 2 and parts[1] == "00000000":
            return parts[0]
    return None


def count_dhcp_clients(leases_text):
    count = 0
    for line in (leases_text or "").splitlines():
        if len(line.split()) >= 3:
            count += 1
    return count


def tether_status(cfg):
    """WiFi tether/AP status from gepama-net.sh state file + leases."""
    data = {}
    raw = read_text(cfg.get("net_status_file") or "")
    if raw:
        try:
            parsed = json.loads(raw)
            if isinstance(parsed, dict):
                data = parsed
        except ValueError:
            data = {}
    leases = read_text(cfg.get("dnsmasq_leases_file") or "")
    clients = data.get("clients")
    if clients is None and leases is not None:
        clients = count_dhcp_clients(leases)
    stamp = data.get("ts", data.get("updated_at"))
    stale = True
    if stamp:
        try:
            stale = (time.time() - float(stamp)) > 30
        except (TypeError, ValueError):
            stale = True
    return {
        "mode": data.get("mode") or cfg.get("net_mode", "client"),
        "upstream": data.get("upstream") or default_route_iface(),
        "upstream_type": data.get("upstream_type"),
        "ssid": data.get("ssid") or cfg.get("ap_ssid") or None,
        "ap_ip": data.get("ap_ip") or cfg.get("ap_ip", "192.168.4.1"),
        "channel": data.get("channel") or cfg_int(cfg, "ap_channel", 6),
        "band_ghz": cfg.get("ap_band", "2.4"),
        "max_clients": cfg_int(cfg, "ap_max_clients", 10),
        "clients": clients,
        "captive_portal": bool(data.get("captive_portal", False)),
        "stale": stale,
    }


def voice_status(cfg):
    """Voice module status from gepama-voice.sh state file + ALSA probe."""
    data = {}
    raw = read_text(cfg.get("voice_status_file") or "")
    if raw:
        try:
            parsed = json.loads(raw)
            if isinstance(parsed, dict):
                data = parsed
        except ValueError:
            data = {}
    cards = read_text("/proc/asound/cards") or ""
    mic_detected = data.get("mic_detected")
    if mic_detected is None:
        # USB/I2S capture devices show up as ALSA cards; the Pi 3 B+
        # has no built-in mic, so no card usually means no mic.
        mic_detected = bool(cards.strip()) and Path("/dev/snd").is_dir()
    return {
        "enabled": cfg_bool(cfg, "voice_enabled"),
        "state": data.get("state", "idle" if mic_detected else "no-mic"),
        "mic_detected": mic_detected,
        "mic_device": data.get("mic_device") or cfg.get("mic_device", "auto"),
        "speaker_device": cfg.get("speaker_device", "auto"),
        "muted": bool(data.get("muted", False)),
        "wake_word_enabled": cfg_bool(cfg, "wake_word_enabled"),
        "stt_engine": cfg.get("stt_engine", "cloud"),
        "tts_engine": cfg.get("tts_engine", "piper"),
        "ai_backend": cfg.get("ai_backend", "muse-cli"),
        "listening": bool(data.get("listening", False)),
    }


def ble_status(cfg):
    data = {}
    raw = read_text(cfg.get("ble_status_file") or "")
    if raw:
        try:
            parsed = json.loads(raw)
            if isinstance(parsed, dict):
                data = parsed
        except ValueError:
            data = {}
    return {
        "enabled": cfg_bool(cfg, "ble_enabled"),
        "state": data.get("state", "unknown"),
        "service_uuid": data.get(
            "service_uuid", "a0e10000-6765-7061-6d61-000000000001"),
        "pin_configured": bool(cfg.get("ble_pin")),
    }


def power_status(cfg):
    """Read gepama-power status file if fresh; else unknown."""
    for cand in (cfg.get("power_status_file"), "/var/lib/gepama/power.json"):
        if not cand:
            continue
        raw = read_text(cand)
        if not raw:
            continue
        try:
            data = json.loads(raw)
        except ValueError:
            continue
        stamp = data.get("updated_at", data.get("ts", 0))
        age = time.time() - float(stamp or 0)
        data["stale"] = age > 15
        data["age_seconds"] = round(age, 1)
        return data
    return {"ignition": None, "parked": None, "stale": True,
            "age_seconds": None}


# --------------------------------------------------------------------------
# Mode management
# --------------------------------------------------------------------------

def decide_mode(configured, hdmi, vehicle_enabled, recovery_flag):
    """Pure mode decision. Returns (mode, reason)."""
    configured = (configured or "auto").strip().lower()
    if recovery_flag:
        return "recovery", "recovery flag file present"
    if configured in MODES:
        return configured, "fixed in config/state"
    if vehicle_enabled:
        return "vehicle", "vehicle mode enabled in config"
    if hdmi is True:
        return "tv", "HDMI display connected"
    if hdmi is False:
        return "headless", "no HDMI display connected"
    return "headless", "HDMI state unknown (non-Pi or no DRM), default headless"


def read_state(cfg):
    raw = read_text(cfg.get("state_file") or "")
    if raw:
        try:
            data = json.loads(raw)
            if isinstance(data, dict):
                return data
        except ValueError:
            pass
    return {}


def write_state(cfg, state):
    path = Path(cfg.get("state_file") or "/var/lib/gepama/state.json")
    path.parent.mkdir(parents=True, exist_ok=True)
    tmp = path.with_suffix(".tmp")
    tmp.write_text(json.dumps(state, indent=2) + "\n", encoding="utf-8")
    tmp.replace(path)
    return path


def read_mode_override_file(cfg):
    """Plain-text override at /data/gepama/mode (Gemini review point).

    Survives A/B slot switches because /data is shared. Returns a
    valid mode, 'auto', or None when absent/invalid.
    """
    raw = read_text(cfg.get("mode_override_file") or "")
    if raw:
        value = raw.strip().lower()
        if value in MODES or value == "auto":
            return value
    return None


def set_mode_override(cfg, mode):
    """Persist a mode override; mode='auto' clears it.

    Primary store is the plain-text override file on /data when its
    directory exists (real firmware layout); otherwise the JSON state
    file (bench/x86). Both are kept in sync when possible.
    """
    if mode != "auto" and mode not in MODES:
        raise ValueError("invalid mode: %r (choose %s or auto)"
                         % (mode, "/".join(MODES)))
    override_path = Path(cfg.get("mode_override_file") or "/data/gepama/mode")
    wrote_override = False
    if override_path.parent.is_dir():
        try:
            if mode == "auto":
                override_path.unlink(missing_ok=True)
            else:
                tmp = override_path.with_suffix(".tmp")
                tmp.write_text(mode + "\n", encoding="utf-8")
                tmp.replace(override_path)
            wrote_override = True
        except OSError:
            wrote_override = False
    state = read_state(cfg)
    if mode == "auto":
        state.pop("mode_override", None)
    else:
        state["mode_override"] = mode
    state["updated_at"] = int(time.time())
    try:
        write_state(cfg, state)
    except OSError:
        if not wrote_override:
            raise
    _detector.invalidate()
    return state


class ModeDetector:
    """Detect mode once at boot; refresh only on demand (Gemini review).

    No continuous polling: HDMI/mode are probed on first use and then
    cached. Refresh happens on POST /api/mode, GET ?refresh=1, or a
    future udev hotplug event calling invalidate().
    """

    def __init__(self):
        self._cache = None
        self._lock = threading.Lock()

    def invalidate(self):
        with self._lock:
            self._cache = None

    def detect(self, cfg, refresh=False):
        with self._lock:
            if self._cache is not None and not refresh:
                return dict(self._cache)
        hdmi = detect_hdmi()
        state = read_state(cfg)
        configured = (read_mode_override_file(cfg)
                      or state.get("mode_override")
                      or cfg.get("mode", "auto"))
        recovery_flag = bool(
            cfg.get("recovery_flag_file")
            and Path(cfg["recovery_flag_file"]).exists()
        )
        vehicle_enabled = cfg_bool(cfg, "vehicle_enabled")
        mode, reason = decide_mode(configured, hdmi, vehicle_enabled,
                                   recovery_flag)
        result = {
            "mode": mode,
            "mode_reason": reason,
            "configured_mode": configured,
            "hdmi_connected": hdmi,
            "vehicle_enabled": vehicle_enabled,
            "detected_at": int(time.time()),
        }
        with self._lock:
            self._cache = result
        return dict(result)


_detector = ModeDetector()

_health_snapshot = {"written_at": 0.0, "path": None}
_health_lock = threading.Lock()


def write_health_snapshot(cfg, status):
    """Write health metrics to RAM (/run/gepama/health.json), throttled.

    Never writes logs/metrics to microSD. Falls back to /tmp on
    bench/x86 where /run/gepama is not writable.
    """
    now = time.time()
    with _health_lock:
        target = cfg.get("health_file") or "/run/gepama/health.json"
        if (now - _health_snapshot["written_at"] < 1.0
                and _health_snapshot["path"] == target):
            return _health_snapshot["path"]
        payload = {
            "ts": int(now),
            "firmware": FIRMWARE,
            "version": VERSION,
            "mode": status["mode"],
            "health": status["health"],
            "warnings": status["warnings"],
            "vehicle": status["vehicle"],
        }
        candidates = [cfg.get("health_file") or "/run/gepama/health.json",
                      "/tmp/gepama-health.json"]
        for cand in candidates:
            try:
                path = Path(cand)
                path.parent.mkdir(parents=True, exist_ok=True)
                tmp = path.with_suffix(".tmp")
                tmp.write_text(json.dumps(payload) + "\n", encoding="utf-8")
                tmp.replace(path)
                _health_snapshot.update(written_at=now, path=str(path))
                return str(path)
            except OSError:
                continue
        return None


def collect_status(cfg, refresh=False):
    model = device_model()
    detection = _detector.detect(cfg, refresh=refresh)
    hdmi = detection["hdmi_connected"]
    configured = detection["configured_mode"]
    vehicle_enabled = detection["vehicle_enabled"]
    mode, reason = detection["mode"], detection["mode_reason"]
    throttled = throttled_status()
    temp = cpu_temperature_c()
    mem = memory_status()
    disk_root = disk_status("/")
    disk_data = disk_status("/data") if Path("/data").is_dir() else None
    power = power_status(cfg)
    ssh_modes = [m.strip() for m in cfg.get("ssh_enabled_modes", "").split(",")
                 if m.strip()]

    # Vehicle safety: video is locked unless we positively know the
    # vehicle is parked (handbrake/speed signal via gepama-power).
    video_locked = None
    if mode == "vehicle":
        video_locked = power.get("parked") is not True

    warnings = []
    if throttled:
        if throttled["under_voltage_now"]:
            warnings.append(
                "UNDERVOLTAGE now: check PSU/cable (Pi 3 B+ needs 5.1V/2.5A; "
                "vehicle build: 9-36V buck converter, 5.1V/3A output)")
        elif throttled["under_voltage_occurred"]:
            warnings.append("Undervoltage occurred since boot (PSU marginal)")
        if throttled["throttled_now"]:
            warnings.append("CPU throttled now (temperature or voltage)")
    if temp is not None and temp >= 80:
        warnings.append("CPU temperature high: %.1f C" % temp)
    if mem["used_percent"] is not None and mem["used_percent"] >= 90:
        warnings.append("RAM usage high: %.1f%%" % mem["used_percent"])
    if disk_root["used_percent"] is not None and disk_root["used_percent"] >= 95:
        warnings.append("Root filesystem nearly full")
    if video_locked:
        warnings.append("Vehicle mode: video locked until parked signal")

    network = network_status()
    network["tether"] = tether_status(cfg)
    status = {
        "firmware": FIRMWARE,
        "version": VERSION,
        "timestamp": int(time.time()),
        "mode": mode,
        "mode_reason": reason,
        "mode_detected_at": detection["detected_at"],
        "configured_mode": configured,
        "available_modes": list(MODES) + ["auto"],
        "system": {
            "model": model,
            "is_raspberry_pi": is_raspberry_pi(model),
            "hostname": socket.gethostname(),
            "kernel": platform.release(),
            "machine": platform.machine(),
            "python": platform.python_version(),
            "ab_slot": ab_slot(),
            "uptime_seconds": uptime_seconds(),
            "load_average": load_average(),
        },
        "display": {"hdmi_connected": hdmi},
        "health": {
            "cpu_temperature_c": temp,
            "throttled": throttled,
            "memory": mem,
            "zram": zram_status(),
            "disk_root": disk_root,
            "disk_data": disk_data,
        },
        "network": network,
        "voice": voice_status(cfg),
        "ble": ble_status(cfg),
        "vehicle": {
            "enabled": vehicle_enabled,
            "ignition": power.get("ignition"),
            "parked": power.get("parked"),
            "power_status_stale": power.get("stale"),
            "power_throttled": power.get("throttled"),
            "video_locked": video_locked,
        },
        "services": {
            "ssh_allowed_in_mode": mode in ssh_modes,
            "ssh_enabled_modes": ssh_modes,
            "hotspot_enabled": cfg_bool(cfg, "hotspot_enabled"),
            "hotspot_ssid": cfg.get("hotspot_ssid"),
            "hotspot_ip": cfg.get("hotspot_ip"),
            "kiosk_url": cfg.get("kiosk_url"),
        },
        "warnings": warnings,
        "config_path": cfg.get("_config_path"),
    }
    status["health_file"] = write_health_snapshot(cfg, status)
    return status


# --------------------------------------------------------------------------
# Web UI + API
# --------------------------------------------------------------------------

DASHBOARD_HTML = """<!DOCTYPE html>
<html lang="id"><head><meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>GepaGemaOS</title>
<style>
body{font-family:system-ui,sans-serif;background:#101418;color:#e8eef2;
margin:0;padding:20px}
h1{margin:0 0 4px}.sub{color:#9fb3c0;margin-bottom:18px}
.grid{display:grid;grid-template-columns:repeat(auto-fit,minmax(230px,1fr));
gap:14px}
.card{background:#1a2129;border:1px solid #2b3642;border-radius:12px;padding:14px}
.card h2{font-size:15px;margin:0 0 10px;color:#8fd0ff}
.kv{display:flex;justify-content:space-between;gap:10px;padding:3px 0;
font-size:14px}.kv b{text-align:right;word-break:break-all}
.warn{background:#4a2b12;border:1px solid #a8641c;border-radius:12px;
padding:12px 14px;margin-bottom:14px;display:none}
button{background:#243140;color:#e8eef2;border:1px solid #3a4c61;
border-radius:8px;padding:8px 12px;margin:3px;cursor:pointer}
button.active{background:#0f6fbf;border-color:#0f6fbf}
input{background:#101418;color:#e8eef2;border:1px solid #3a4c61;
border-radius:8px;padding:8px;width:90%}
small{color:#9fb3c0}
</style></head><body>
<h1>GepaGemaOS</h1><div class="sub" id="sub">memuat status…</div>
<div class="warn" id="warn"></div>
<div class="grid">
<div class="card"><h2>Mode</h2><div id="modes"></div>
<p><small id="modeReason"></small></p>
<input id="token" type="password" placeholder="API token (jika diaktifkan)">
</div>
<div class="card"><h2>Sistem</h2><div id="system"></div></div>
<div class="card"><h2>Kesehatan</h2><div id="health"></div></div>
<div class="card"><h2>Jaringan</h2><div id="net"></div></div>
<div class="card"><h2>AI Gepa</h2>
<div id="aiLog" style="max-height:220px;overflow:auto;font-size:14px"></div>
<input id="aiText" placeholder="Tanya AI / perintah: cek kesehatan, nyalakan tether, volume 50">
<button onclick="askAI()">Kirim</button>
<details><summary>Konfigurasi AI</summary>
<input id="aiEndpoint" placeholder="Endpoint https://.../v1">
<input id="aiModel" placeholder="Model">
<input id="aiKey" type="password" placeholder="API key (disimpan chmod 600)">
<button onclick="saveAI()">Simpan</button></details>
<p><small>GepaGemaOS<br>by deden</small></p></div>
</div>
<script>
const $=id=>document.getElementById(id);
const fmt=(v,suffix='')=>v===null||v===undefined?'—':v+suffix;
const gb=v=>v===null||v===undefined?'—':(v/1073741824).toFixed(2)+' GB';
const kv=(k,v)=>`<div class="kv"><span>${k}</span><b>${v}</b></div>`;
let currentMode='';
async function setMode(m){
  const headers={'Content-Type':'application/json'};
  const t=$('token').value.trim();
  if(t)headers['X-Gepama-Token']=t;
  const r=await fetch('/api/mode',{method:'POST',headers,
    body:JSON.stringify({mode:m})});
  if(!r.ok)alert('Gagal: '+(await r.text()));
  refresh();
}
async function refresh(){
  try{
    const s=await (await fetch('/api/status')).json();
    currentMode=s.mode;
    $('sub').textContent=`${s.firmware} v${s.version} · mode ${s.mode}`+
      ` · ${s.system.hostname} · slot ${fmt(s.system.ab_slot)}`;
    $('modeReason').textContent=s.mode_reason;
    $('modes').innerHTML=s.available_modes.map(m=>
      `<button class="${m===s.configured_mode?'active':''}"
        onclick="setMode('${m}')">${m}</button>`).join('');
    const w=$('warn');
    if(s.warnings.length){w.style.display='block';
      w.innerHTML='<b>Peringatan</b><br>'+s.warnings.join('<br>');}
    else w.style.display='none';
    const up=s.system.uptime_seconds;
    $('system').innerHTML=
      kv('Model',fmt(s.system.model))+kv('Kernel',s.system.kernel)+
      kv('HDMI',fmt(s.display.hdmi_connected))+
      kv('Uptime',up===null?'—':Math.floor(up/3600)+'j '+
        Math.floor(up%3600/60)+'m')+
      kv('Load',fmt((s.system.load_average||[]).join(' / ')));
    const t=s.health.throttled;
    $('health').innerHTML=
      kv('Suhu CPU',fmt(s.health.cpu_temperature_c,' °C'))+
      kv('Throttled',t?t.raw+' '+(t.healthy?'(sehat)':'(ada flag)'):'—')+
      kv('Undervoltage',t?fmt(t.under_voltage_now):'—')+
      kv('RAM',gb(s.health.memory.available_bytes)+' bebas / '+
        gb(s.health.memory.total_bytes))+
      kv('RAM terpakai',fmt(s.health.memory.used_percent,'%'))+
      kv('ZRAM',s.health.zram.active?'aktif':'tidak')+
      kv('Disk /',fmt(s.health.disk_root.used_percent,'% terpakai'));
    const ifs=s.network.interfaces.map(i=>
      kv(i.name,(i.ipv4||'—')+' · '+(i.operstate||''))).join('');
    $('net').innerHTML=ifs+
      kv('WiFi SSID',fmt(s.network.wifi_ssid))+
      kv('SSH di mode ini',s.services.ssh_allowed_in_mode?'diizinkan':'mati')+
      kv('Tether/AP',s.network.tether.mode+
        (s.network.tether.ssid?' · '+s.network.tether.ssid:''))+
      kv('Upstream',fmt(s.network.tether.upstream))+
      kv('Klien AP',fmt(s.network.tether.clients)+
        ' / '+s.network.tether.max_clients)+
      kv('Captive portal',s.network.tether.captive_portal?'aktif':'mati')+
      kv('Mic / suara',s.voice.mic_detected?
        s.voice.state+(s.voice.muted?' · mute':''):'mic tidak terdeteksi')+
      kv('Wake word',s.voice.wake_word_enabled?'aktif':'mati (push-to-talk)')+
      kv('Ignition',fmt(s.vehicle.ignition))+
      kv('Video terkunci',fmt(s.vehicle.video_locked));
  }catch(e){$('sub').textContent='gagal memuat status: '+e;}
}
refresh();setInterval(refresh,5000);
async function askAI(confirm){
  const q=$('aiText').value.trim(); if(!q)return;
  $('aiLog').innerHTML+=`<p><b>Kamu:</b> ${q}</p>`;
  const r=await fetch('/api/ai',{method:'POST',headers:{'Content-Type':'application/json'},
    body:JSON.stringify({text:q,confirm:!!confirm})});
  const d=await r.json();
  $('aiLog').innerHTML+=`<p><b>AI Gepa:</b> ${d.reply||JSON.stringify(d)}</p>`;
  if(d.needs_confirm && confirm('Jalankan perintah berisiko ini?')) askAI(true);
}
async function saveAI(){
  const r=await fetch('/api/ai/config',{method:'POST',headers:{'Content-Type':'application/json'},
   body:JSON.stringify({endpoint:$('aiEndpoint').value,model:$('aiModel').value,api_key:$('aiKey').value})});
  alert(r.ok?'AI tersimpan':'Gagal: '+(await r.text()));
}
document.addEventListener('keydown',e=>{if(e.metaKey&&e.code==='Space'){$('aiText').focus();e.preventDefault();}});
</script></body></html>
"""


def make_handler(cfg):
    class Handler(BaseHTTPRequestHandler):
        server_version = "GepaGemaOS/" + VERSION

        def log_message(self, fmt, *args):  # journal-friendly, not noisy
            sys.stderr.write("%s %s\n" % (self.address_string(), fmt % args))

        def _send(self, code, body, content_type):
            data = body.encode("utf-8") if isinstance(body, str) else body
            self.send_response(code)
            self.send_header("Content-Type", content_type)
            self.send_header("Content-Length", str(len(data)))
            self.send_header("Cache-Control", "no-store")
            self.send_header("X-Content-Type-Options", "nosniff")
            self.end_headers()
            self.wfile.write(data)

        def _json(self, code, obj):
            self._send(code, json.dumps(obj, indent=2),
                       "application/json; charset=utf-8")

        def do_GET(self):
            parsed = urlparse(self.path)
            path = parsed.path
            refresh = parse_qs(parsed.query).get("refresh", ["0"])[0] == "1"
            if path == "/":
                self._send(200, DASHBOARD_HTML, "text/html; charset=utf-8")
            elif path == "/api/status":
                self._json(200, collect_status(cfg, refresh=refresh))
            elif path == "/api/health":
                status = collect_status(cfg)
                self._json(200, {"mode": status["mode"],
                                 "health": status["health"],
                                 "warnings": status["warnings"]})
            elif path == "/api/mode":
                status = collect_status(cfg)
                self._json(200, {"mode": status["mode"],
                                 "configured_mode": status["configured_mode"],
                                 "available_modes": status["available_modes"]})
            elif path == "/healthz":
                self._send(200, "ok\n", "text/plain; charset=utf-8")
            else:
                self._json(404, {"error": "not found", "path": path})

        def do_POST(self):
            path = urlparse(self.path).path
            if path in ("/api/ai", "/api/ai/config", "/api/ai/confirm", "/api/ai/tool"):
                try:
                    length = int(self.headers.get("Content-Length") or 0)
                    payload = json.loads(self.rfile.read(min(length, 16384)).decode("utf-8"))
                    import gepama_ai
                    if path == "/api/ai/tool":
                        self._json(200, gepama_ai.execute_tool(
                            str(payload.get("tool", "")), payload.get("args") or {}))
                    elif path == "/api/ai/confirm":
                        self._json(200, gepama_ai.execute_tool(
                            str(payload.get("tool", "")), {},
                            str(payload.get("confirm_id", ""))))
                    elif path == "/api/ai":
                        self._json(200, gepama_ai.chat(str(payload.get("text", "")),
                                                      bool(payload.get("confirm"))))
                    else:
                        self._json(200, gepama_ai.save_config(
                            str(payload.get("endpoint", "")), str(payload.get("model", "")),
                            str(payload.get("api_key", ""))))
                except Exception as exc:
                    self._json(400, {"error": str(exc)})
                return
            if path != "/api/mode":
                self._json(404, {"error": "not found", "path": path})
                return
            token = str(cfg.get("api_token") or "")
            if token and self.headers.get("X-Gepama-Token") != token:
                self._json(401, {"error": "invalid or missing API token"})
                return
            try:
                length = int(self.headers.get("Content-Length") or 0)
            except ValueError:
                length = 0
            if length <= 0 or length > 4096:
                self._json(400, {"error": "invalid body size"})
                return
            try:
                payload = json.loads(self.rfile.read(length).decode("utf-8"))
                mode = str(payload.get("mode", "")).strip().lower()
                set_mode_override(cfg, mode)
            except (ValueError, UnicodeDecodeError) as exc:
                self._json(400, {"error": str(exc)})
                return
            except OSError as exc:
                self._json(500, {"error": "cannot persist state: %s" % exc})
                return
            status = collect_status(cfg)
            self._json(200, {"mode": status["mode"],
                             "configured_mode": status["configured_mode"]})

    return Handler


def serve(cfg, host=None, port=None):
    host = host if host is not None else cfg.get("host", "0.0.0.0")
    port = port if port is not None else cfg_int(cfg, "port", 8080)
    server = ThreadingHTTPServer((host, port), make_handler(cfg))
    server.daemon_threads = True
    print("%s core v%s listening on http://%s:%d/"
          % (FIRMWARE, VERSION, host, port), flush=True)
    try:
        server.serve_forever(poll_interval=0.5)
    except KeyboardInterrupt:
        pass
    finally:
        server.server_close()
    return 0


def main(argv=None):
    parser = argparse.ArgumentParser(prog="gepama-core", description=__doc__)
    parser.add_argument("--config", help="path to gepama.conf")
    parser.add_argument("--host", help="bind host (default from config)")
    parser.add_argument("--port", type=int, help="bind port (default 8080)")
    parser.add_argument("--state-file", help="override state file path")
    parser.add_argument("--once", action="store_true",
                        help="print status JSON once and exit")
    parser.add_argument("--set-mode", metavar="MODE",
                        help="persist mode override (or 'auto') and exit")
    parser.add_argument("--version", action="version",
                        version="%s %s" % (FIRMWARE, VERSION))
    args = parser.parse_args(argv)

    cfg = load_config(args.config)
    if args.state_file:
        cfg["state_file"] = args.state_file
    if args.set_mode:
        try:
            set_mode_override(cfg, args.set_mode.strip().lower())
        except (ValueError, OSError) as exc:
            print("gepama-core: %s" % exc, file=sys.stderr)
            return 2
        print(json.dumps(collect_status(cfg), indent=2))
        return 0
    if args.once:
        print(json.dumps(collect_status(cfg), indent=2))
        return 0
    return serve(cfg, host=args.host, port=args.port)


if __name__ == "__main__":
    raise SystemExit(main())
