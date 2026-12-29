# GepaGemaOS vehicle hardware

Design by Gemini, implemented/documented by Muse for GepaGemaOS.
Not yet tested on a real vehicle or Pi.

## Power chain

- Automotive buck converter, input 9–36V (covers 12V car and 24V
  truck, survives cranking dips and load dump better than a phone
  charger), output **5.1V / 3A** to the Pi 3 B+ USB power input.
  The Pi 3 B+ is specified 5V/2.5A; 5.1V compensates cable drop.
  Undervoltage is the number one cause of Pi instability — GepaGemaOS
  health monitoring reads `vcgencmd get_throttled` and warns.
- Ignition sense: vehicle ignition line → optocoupler → **GPIO17**
  (input, pull-down in config.txt). Never wire 12V to a GPIO pin.
- Power latch: **GPIO26** driven by the kernel
  `dtoverlay=gpio-poweroff,gpiopin=26,active_low=1`. Userspace
  never touches GPIO26; the kernel drops the latch only after
  unmount/sync during poweroff, so power cannot be cut mid-write.
  The latch circuit keeps the buck converter enabled after ignition
  off until the kernel releases it.
- Shutdown sequence (gepama-power.sh): ignition off → 4s debounce
  (anti starter-motor dips) → latch delay 15–20s (default 18s) →
  stop gepama-media/gepama-obd → sync → poweroff → kernel drops latch.
- A unit that boots with ignition already off never shuts itself
  down (bench safety).

## Video lock

In vehicle mode video is locked unless a positive parked signal
exists (handbrake switch GPIO, or future speed/GPS input). No
signal = locked. This is deliberate: a screen the driver can watch
while moving is a safety and legal problem.

## Bluetooth / GPS UARTs

`enable_uart=1`, `dtoverlay=miniuart-bt`, `core_freq=250`:
Bluetooth on mini-UART ttyS0 (OBD dongle, A2DP audio), PL011
ttyAMA0 on GPIO14/15 free for GPS. Trade-off: mini-UART baud rate
follows core clock (hence the pin) and lacks some PL011 features;
acceptable for Bluetooth HCI here. Bluetooth is never disabled
permanently — OBD/audio need it. Per-mode profiles
(gepama-profile.sh) stop/start gpsd and bluetoothd without reboot.

## Motorcycle note

Same power chain works on a motorcycle (12V), but vibration,
water, and heat are harsher: sealed enclosure, conformal coating
consideration, and a display readable in sunlight matter more than
software. Ignition sense from the key switch via optocoupler.

Pin final (Arena review, keputusan tim): ignition sense GPIO17
input saja (optocoupler, debounce 4 detik anti-crank), latch
gpio-poweroff GPIO26 terpisah. Reboot OTA/watchdog tidak melepas
latch (hanya poweroff kernel setelah unmount/sync). Bench test
wajib sebelum kendaraan: crank drop ke ~6V, pastikan tidak
shutdown palsu dan latch menahan sampai sync selesai.
