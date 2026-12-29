#!/usr/bin/env python3
"""GepaGemaOS unit tests — original work for GepaGemaOS (Gemini + Muse).
Run: python3 -m unittest discover -s tests -v
"""

import json
import sys
import tempfile
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent.parent / "gepama"))

import gepama_ble  # noqa: E402
import gepama_core  # noqa: E402


class ThrottledTest(unittest.TestCase):
    def test_healthy(self):
        flags = gepama_core.parse_throttled("throttled=0x0")
        self.assertTrue(flags["healthy"])
        self.assertFalse(flags["under_voltage_now"])

    def test_undervoltage_occurred(self):
        # 0x50000 = under-voltage occurred + throttled occurred,
        # the classic marginal-PSU signature on Pi 3 B+.
        flags = gepama_core.parse_throttled("throttled=0x50000")
        self.assertTrue(flags["under_voltage_occurred"])
        self.assertTrue(flags["throttled_occurred"])
        self.assertFalse(flags["under_voltage_now"])
        self.assertFalse(flags["healthy"])

    def test_garbage(self):
        self.assertIsNone(gepama_core.parse_throttled("banana"))
        self.assertIsNone(gepama_core.parse_throttled(None))


class ModeTest(unittest.TestCase):
    def test_auto_hdmi_tv(self):
        mode, _ = gepama_core.decide_mode("auto", True, False, False)
        self.assertEqual(mode, "tv")

    def test_auto_no_hdmi_headless(self):
        mode, _ = gepama_core.decide_mode("auto", False, False, False)
        self.assertEqual(mode, "headless")

    def test_auto_unknown_hdmi_headless(self):
        mode, _ = gepama_core.decide_mode("auto", None, False, False)
        self.assertEqual(mode, "headless")

    def test_vehicle_wins_over_hdmi(self):
        mode, _ = gepama_core.decide_mode("auto", True, True, False)
        self.assertEqual(mode, "vehicle")

    def test_recovery_flag_wins_over_all(self):
        mode, _ = gepama_core.decide_mode("tv", True, True, True)
        self.assertEqual(mode, "recovery")

    def test_fixed_mode(self):
        mode, _ = gepama_core.decide_mode("kiosk", False, False, False)
        self.assertEqual(mode, "kiosk")


class ConfigAndStateTest(unittest.TestCase):
    def test_defaults_without_file(self):
        cfg = gepama_core.load_config("/nonexistent/gepama.conf")
        self.assertEqual(cfg["port"], "8080")
        self.assertEqual(cfg["mode"], "auto")
        self.assertEqual(cfg["ap_max_clients"], "10")

    def test_mode_override_file_roundtrip(self):
        with tempfile.TemporaryDirectory() as tmp:
            cfg = gepama_core.load_config("/nonexistent/gepama.conf")
            cfg["state_file"] = str(Path(tmp) / "state.json")
            cfg["mode_override_file"] = str(Path(tmp) / "mode")
            Path(tmp, "mode").write_text("kiosk\n")
            self.assertEqual(gepama_core.read_mode_override_file(cfg), "kiosk")
            gepama_core.set_mode_override(cfg, "vehicle")
            self.assertEqual(Path(tmp, "mode").read_text().strip(), "vehicle")
            gepama_core.set_mode_override(cfg, "auto")
            self.assertFalse(Path(tmp, "mode").exists())
            with self.assertRaises(ValueError):
                gepama_core.set_mode_override(cfg, "banana")


class StatusTest(unittest.TestCase):
    def test_status_shape_on_x86(self):
        with tempfile.TemporaryDirectory() as tmp:
            cfg = gepama_core.load_config("/nonexistent/gepama.conf")
            cfg["state_file"] = str(Path(tmp) / "state.json")
            cfg["mode_override_file"] = str(Path(tmp) / "mode")
            cfg["health_file"] = str(Path(tmp) / "health.json")
            cfg["recovery_flag_file"] = str(Path(tmp) / "recovery")
            gepama_core._detector.invalidate()
            status = gepama_core.collect_status(cfg, refresh=True)
            self.assertEqual(status["firmware"], "GepaGemaOS")
            self.assertIn(status["mode"], gepama_core.MODES)
            self.assertIn("tether", status["network"])
            self.assertIn("voice", status)
            self.assertIn("ble", status)
            # health.json written to RAM path (here: tmp)
            self.assertTrue(Path(tmp, "health.json").exists())
            json.loads(Path(tmp, "health.json").read_text())


class BleProtocolTest(unittest.TestCase):
    def make_controller(self, clock=None):
        cfg = gepama_core.load_config("/nonexistent/gepama.conf")
        cfg["ble_pin"] = "123456"
        cfg["state_file"] = "/tmp/gepama-test-state.json"
        cfg["mode_override_file"] = "/tmp/gepama-test-mode"
        cfg["health_file"] = "/tmp/gepama-test-health.json"
        kwargs = {"simulate": True}
        if clock is not None:
            kwargs["clock"] = clock
        return gepama_ble.BleController(cfg, **kwargs)

    def test_no_control_without_auth(self):
        ctl = self.make_controller()
        resp = ctl.handle({"c": "status"})
        self.assertEqual(resp["ok"], 0)

    def test_wrong_pin(self):
        ctl = self.make_controller()
        self.assertEqual(ctl.handle({"c": "auth", "pin": "000000"})["ok"], 0)
        self.assertFalse(ctl.authenticated)

    def test_auth_and_compact_state(self):
        ctl = self.make_controller()
        resp = ctl.handle({"c": "auth", "pin": "123456"})
        self.assertEqual(resp["ok"], 1)
        state = resp["state"]
        for key in ("m", "t", "cpu", "tmp", "uv", "ip"):
            self.assertIn(key, state)
        # Compact state must fit the BLE budget.
        self.assertLessEqual(len(json.dumps(state).encode()), 160)

    def test_oversize_message_rejected(self):
        ctl = self.make_controller()
        ctl.handle({"c": "auth", "pin": "123456"})
        resp = ctl.handle({"c": "status"}, raw_bytes=500)
        self.assertEqual(resp["ok"], 0)

    def test_dangerous_needs_nonce(self):
        ctl = self.make_controller()
        ctl.handle({"c": "auth", "pin": "123456"})
        resp = ctl.handle({"c": "shutdown"})
        self.assertEqual(resp.get("need_nonce"), 1)
        # Nothing executed yet.
        self.assertEqual(ctl.action_log, [])
        resp2 = ctl.handle({"c": "shutdown", "n": resp["nonce"]})
        self.assertEqual(resp2["ok"], 1)
        self.assertEqual(ctl.action_log[0]["action"], "shutdown")
        self.assertTrue(ctl.action_log[0]["simulate"])

    def test_nonce_expires(self):
        now = [1000.0]
        ctl = self.make_controller(clock=lambda: now[0])
        ctl.handle({"c": "auth", "pin": "123456"})
        resp = ctl.handle({"c": "reboot"})
        now[0] += gepama_ble.NONCE_TTL_SECONDS + 1
        resp2 = ctl.handle({"c": "reboot", "n": resp["nonce"]})
        self.assertEqual(resp2["ok"], 0)
        self.assertEqual(ctl.action_log, [])

    def test_nonce_replay_rejected(self):
        ctl = self.make_controller()
        ctl.handle({"c": "auth", "pin": "123456"})
        resp = ctl.handle({"c": "shutdown"})
        ctl.handle({"c": "shutdown", "n": resp["nonce"]})
        replay = ctl.handle({"c": "shutdown", "n": resp["nonce"]})
        # Replay is rejected as bad_nonce, does not execute again.
        self.assertEqual(replay["ok"], 0)
        self.assertEqual(replay["error"], "bad_nonce")
        self.assertEqual(len(ctl.action_log), 1)

    def test_sys_and_health_aliases(self):
        ctl = self.make_controller()
        ctl.handle({"c": "auth", "pin": "123456"})
        self.assertEqual(ctl.handle({"c": "health"})["ok"], 1)
        self.assertEqual(ctl.handle({"c": "ota_chk"})["ok"], 1)
        bad = ctl.handle({"c": "sys", "v": "shutdown", "n": "badbad"})
        self.assertEqual(bad["error"], "bad_nonce")
        resp = ctl.handle({"c": "sys", "v": "reboot"})
        self.assertEqual(len(resp["nonce"]), 6)  # hex6 token
        self.assertEqual(
            ctl.handle({"c": "sys", "v": "reboot", "n": resp["nonce"]})["ok"], 1)

    def test_set_mode_validation(self):
        ctl = self.make_controller()
        ctl.handle({"c": "auth", "pin": "123456"})
        self.assertEqual(ctl.handle({"c": "mode", "v": "banana"})["ok"], 0)
        self.assertEqual(ctl.handle({"c": "mode", "v": "tv"})["ok"], 1)


if __name__ == "__main__":
    unittest.main()

class AiToolTest(unittest.TestCase):
    def test_allowlist_and_confirm(self):
        import sys, os
        sys.path.insert(0, os.path.join(os.path.dirname(__file__), "..", "gepama"))
        import gepama_ai as ai
        self.assertFalse(ai.execute_tool("bash", {"cmd": "id"})["ok"])
        self.assertFalse(ai.execute_tool("audio_vol", {"level": 999})["ok"])
        r = ai.execute_tool("sys_power", {"action": "reboot"})
        self.assertTrue(r["needs_confirm"])
        ai._pending[r["confirm_id"]] = ("sys_power", {"action": "reboot"}, 0)
        self.assertFalse(ai.execute_tool("sys_power", {}, r["confirm_id"])["ok"])
