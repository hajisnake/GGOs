# GepaGemaOS voice

Spec by Gemini, implemented in `scripts/gepama-voice.sh`.
Pi 3 B+ has **no built-in microphone**: attach a USB mic/webcam or
I2S mic (INMP441, ReSpeaker). Output via HDMI, 3.5mm, Bluetooth,
or I2S amp. Mic hotplug is udev-driven (99-gepama-mic.rules), no
polling. The systemd unit is inactive until voice is enabled and a
mic is detected.

## Pipeline

Push-to-talk (GPIO22 button / web UI / BLE app trigger — BLE never
carries raw audio) → ALSA 16kHz mono → tmpfs
`/run/gepama/voice/in.wav` (max 10s) → VAD silence 1.2s → STT →
conversation brain (muse-cli, proven on Mangden's Pi with the
Monica account, or a user-configured AI endpoint; credentials in a
chmod 600 file, **never a Gemini cookie** — Gemini collaboration
is browser-only by Mangden's decision) → TTS Piper, fallback
espeak-ng. LED GPIO23 shows listening; mute switch GPIO24 wins
over everything. Utterance audio lives only in tmpfs and is
deleted after transcription; nothing records continuously to cloud.

Config: `/data/config/voice.conf` (capture/playback device,
ptt_gpio=22, led_gpio=23, mute_gpio=24, max_record_sec=10,
stt_cmd, tts_cmd). Wake word (openWakeWord, local) is optional
and off by default; push-to-talk is the safe default.

## STT choices and honest latency

- **Cloud STT (default when online):** fastest, no RAM pressure.
  End-to-end conversation latency ~2.5–4.5s.
- **Vosk small Indonesian (offline):** ~120–180MB RAM, limited
  commands work offline, free conversation does not. ~1–3s.
- **whisper.cpp tiny/base:** slow on Pi 3; not together with wake
  word + mpv/cage (OOM risk on 1GB).
- Free conversation needs internet (cloud STT + AI brain). Offline
  is for bounded commands only. Anyone promising full offline
  conversation on a Pi 3 B+ is overselling.

## Security fix by Cinta

`stt_cmd`/`tts_cmd` from config are **not** executed as free shell
strings. They are split into argv, the executable must be on an
allowlist (vosk-transcriber, whisper-cli, gepama-stt*, piper,
espeak-ng, gepama-tts, muse-cli), arguments must match a safe
character set, and the wav path / transcript are passed as single
argv entries. No eval, pipes, or redirects from config.

## Bugs / notes found in local simulation (for Gemini)

1. Simulated STT `[SIM] exec` line initially polluted the captured
   transcript; fixed by printing simulation traces to stderr.
2. `arecord -l | grep '^card'` can count HDMI-only cards as a mic;
   on real hardware prefer checking capture devices (`arecord -L`
   / `/proc/asound` capture streams). Untested on Pi.
3. sox ALSA silence thresholds (1%) are room-dependent; quiet
   vehicle cabins vs noisy streets will need tuning, and sox
   device naming (`-t alsa default` vs `hw:1,0`) varies by mic.
4. `gpioset` holds the LED line only while its process lives;
   LED-off kills it and pulses 0. A crashed script can leave the
   LED state ambiguous until next run.
5. espeak-ng `--stdout | aplay` format defaults must match the
   playback device; speaker-test fallback is a tone, not speech.
6. record-once with no mic / muted exits 0 by design (service
   friendly), so callers must read state JSON, not exit codes.

Simulation: `bash scripts/gepama-voice.sh --simulate record-once`
(env `GEPAMA_SIM_MIC`, `GEPAMA_SIM_MUTED`).
