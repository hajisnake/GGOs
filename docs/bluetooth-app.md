# GepaGemaOS Bluetooth control + phone app

Protocol spec by Gemini, implemented in `gepama/gepama_ble.py`
(daemon/simulator) and `app/` (companion PWA).

## GATT service (our own UUIDs)

| Characteristic | UUID | Properties |
|---|---|---|
| Service | `a0e10000-6765-7061-6d61-000000000001` | — |
| CMD | `a0e10001-6765-7061-6d61-000000000001` | Write Encrypted |
| STATE | `a0e10002-6765-7061-6d61-000000000001` | Read + Notify |
| NONCE | `a0e10003-6765-7061-6d61-000000000001` | Read Encrypted |

Commands are compact JSON, **< 120 bytes, no chunking** (negotiated
MTU 185–247). STATE is compact too, notified on change / every 5s:

```json
{"m":"vehicle","t":1,"vol":70,"cpu":42,"tmp":54,"uv":0,"ip":"192.168.4.1"}
```

Commands: `auth`, `health`/`status`, `mode` (tv|vehicle|kiosk|
headless), `tether` on/off + SSID, `media` play/pause, `vol`,
`ptt` (voice push-to-talk trigger only, never raw audio),
`ota_chk`, `sys` reboot|shutdown. Dangerous commands (sys, WiFi
password change, OTA apply) require a one-time hex6 nonce from the
NONCE flow, expiring in 15 seconds; a wrong/replayed nonce returns
`bad_nonce`. BLE is control-only: big data, OTA files, and file
transfer go over WiFi/web UI.

## Security and first pairing

1. On the Pi, set `ble_pin` in `/etc/gepama/gepama.conf` (first boot
   generates a unique one) and `ble_enabled=true`; create
   `/etc/gepama/ble-enabled` to start the unit.
2. Open a 60-second pairing window (button/web UI; design), pair
   from the phone with passkey entry (bonding at BlueZ layer).
3. Open the PWA in **Chrome Android**, tap "Hubungkan ke GepaGemaOS",
   pick the device, enter the PIN, tap "Masuk dengan PIN".
4. No control is accepted before PIN auth, even when bonded.
   Dangerous actions additionally need in-app confirmation + nonce.

There is no default PIN. Without `ble_pin` configured, auth always
fails closed.

## App

`app/` is an original PWA (pure HTML/CSS/JS): big touch targets
for mode/tether/media/voice/health, safe to use while parked.
Web Bluetooth works in Chrome Android. **iOS Safari does not
support Web Bluetooth** — iPhone users use the WiFi web UI for
now; a native app is planned (Android APK first, Kotlin BLE with
the same protocol, then iOS CoreBluetooth). A demo mode in the PWA
exercises the UI without hardware.

## Status / honesty

The protocol and simulator are tested locally
(`printf ... | GEPAMA_BLE_PIN=123456 python3 gepama/gepama_ble.py
--simulate`, including bad_nonce). The BlueZ D-Bus GATT server
path requires python3-dbus + PyGObject on the Pi and is **not yet
hardware-tested**; the daemon degrades with a clear message
instead of pretending BLE control works.
