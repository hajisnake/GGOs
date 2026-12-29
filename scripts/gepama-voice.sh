#!/usr/bin/env bash
# GepaGemaOS voice module — spec by Gemini, implemented for GepaGemaOS
# (Gemini + Muse). Talk to the Pi through a microphone.
# Pi 3 B+ has NO built-in mic: USB mic/webcam or I2S (INMP441 /
# ReSpeaker). Output: HDMI / 3.5mm / Bluetooth / I2S amp.
#
# Pipeline: PTT (GPIO22 / web UI / BLE trigger) -> ALSA 16kHz mono
# -> tmpfs /run/gepama/voice/in.wav (max 10s) -> VAD silence 1.2s
# -> STT_CMD -> text -> AI brain (muse-cli / user endpoint, handled
# by the configured STT/TTS wrapper commands) -> TTS_CMD -> speaker.
# LED GPIO23 = listening, mute switch GPIO24 wins over everything.
# Mic detection is udev-driven (99-gepama-mic.rules), never polling.
# Default STT is cloud when online; offline Vosk small Indonesian
# (~120-180MB). Never run heavy local STT + wake word with mpv/cage
# on 1GB RAM (OOM). Latency: online ~2.5-4.5s, offline ~1-3s.
#
# Security fix by Cinta vs raw spec: STT_CMD/TTS_CMD from config are
# NOT executed as free shell strings. They are split into argv, the
# executable must be allowlisted and present, and every argument
# must match a safe character set. No eval, no pipes, no redirects.
#
# Usage: gepama-voice.sh [--simulate] test-mic|test-speaker|
#                        record-once|status
set -euo pipefail

SIMULATE=0
CMD=""
while [ $# -gt 0 ]; do
    case "$1" in
        --simulate) SIMULATE=1; shift ;;
        test-mic|test-speaker|record-once|status) CMD="$1"; shift ;;
        -h|--help)
            echo "Usage: gepama-voice.sh [--simulate] test-mic|test-speaker|record-once|status"
            exit 0 ;;
        *) echo "gepama-voice: unknown argument: $1" >&2; exit 2 ;;
    esac
done
[ -n "$CMD" ] || CMD="status"

CFG_FILE="${GEPAMA_VOICE_CONF:-/data/config/voice.conf}"
RUN="${GEPAMA_RUN_DIR:-/run/gepama}"
if [ "$SIMULATE" = "1" ]; then
    [ -n "${GEPAMA_VOICE_CONF:-}" ] || CFG_FILE="/tmp/gepama-voice-sim/voice.conf"
    [ -n "${GEPAMA_RUN_DIR:-}" ] || RUN="/tmp/gepama-voice-sim/run"
fi
AUDIO_DIR="$RUN/voice"
IN_WAV="$AUDIO_DIR/in.wav"
STATE_FILE="$RUN/voice.json"
mkdir -p "$AUDIO_DIR" "$(dirname "$CFG_FILE")" 2>/dev/null || true

cfg_get() {
    local key="$1" default="$2" value=""
    if [ -r "$CFG_FILE" ]; then
        value="$(grep -E "^[[:space:]]*${key}[[:space:]]*=" "$CFG_FILE" 2>/dev/null \
            | tail -n 1 | cut -d= -f2- | sed 's/^[[:space:]]*//;s/[[:space:]]*$//' || true)"
    fi
    if [ -n "$value" ]; then printf '%s' "$value"; else printf '%s' "$default"; fi
}

CAPTURE_DEVICE="$(cfg_get capture_device default)"
PLAYBACK_DEVICE="$(cfg_get playback_device default)"
PTT_GPIO="$(cfg_get ptt_gpio 22)"
LED_GPIO="$(cfg_get led_gpio 23)"
MUTE_GPIO="$(cfg_get mute_gpio 24)"
MAX_RECORD_SEC="$(cfg_get max_record_sec 10)"
STT_CMD="$(cfg_get stt_cmd "")"
TTS_CMD="$(cfg_get tts_cmd "")"
SILENCE_THRESHOLD="$(cfg_get silence_threshold 1%)"
case "$MAX_RECORD_SEC" in
    ''|*[!0-9]*) MAX_RECORD_SEC=10 ;;
esac
[ "$MAX_RECORD_SEC" -gt 10 ] && MAX_RECORD_SEC=10
[ "$MAX_RECORD_SEC" -lt 1 ] && MAX_RECORD_SEC=1

has_mic() {
    if [ "$SIMULATE" = "1" ]; then
        [ "${GEPAMA_SIM_MIC:-1}" = "1" ]
        return
    fi
    command -v arecord >/dev/null 2>&1 \
        && arecord -l 2>/dev/null | grep -i '^card' | grep -viE 'hdmi|vc4|loopback' | grep -q .
}

is_muted() {
    if [ "$SIMULATE" = "1" ]; then
        [ "${GEPAMA_SIM_MUTED:-0}" = "1" ]
        return
    fi
    if command -v gpioget >/dev/null 2>&1; then
        [ "$(gpioget gpiochip0 "$MUTE_GPIO" 2>/dev/null || echo 0)" = "1" ]
        return
    fi
    return 1
}

LED_PID=""
led_set() {
    local value="$1"
    if [ "$SIMULATE" = "1" ]; then
        echo "[SIM] gpioset gpiochip0 $LED_GPIO=$value"
        return 0
    fi
    if command -v gpioset >/dev/null 2>&1; then
        if [ "$value" = "1" ]; then
            gpioset gpiochip0 "$LED_GPIO=1" &
            LED_PID=$!
        else
            [ -n "$LED_PID" ] && kill "$LED_PID" 2>/dev/null || true
            LED_PID=""
            gpioset gpiochip0 "$LED_GPIO=0" 2>/dev/null || true
        fi
    fi
}

write_state() {
    local state="$1" listening=0 mic=0 muted=0
    [ "$state" = "listening" ] && listening=1
    has_mic && mic=1 || mic=0
    is_muted && muted=1 || muted=0
    mkdir -p "$RUN" 2>/dev/null || true
    printf '{"state":"%s","listening":%s,"mic":%s,"mic_detected":%s,"muted":%s,"ptt_gpio":%s,"led_gpio":%s,"mute_gpio":%s,"ts":%s}\n' \
        "$state" \
        "$([ "$listening" = "1" ] && echo true || echo false)" \
        "$mic" \
        "$([ "$mic" = "1" ] && echo true || echo false)" \
        "$([ "$muted" = "1" ] && echo true || echo false)" \
        "$PTT_GPIO" "$LED_GPIO" "$MUTE_GPIO" "$(date +%s)" \
        > "$STATE_FILE.tmp"
    mv "$STATE_FILE.tmp" "$STATE_FILE"
    cat "$STATE_FILE"
}

# Validate + run a configured command without a shell.
# $1 = config value, rest = extra argv appended (wav path / text).
run_configured_cmd() {
    local spec="$1"; shift
    [ -n "$spec" ] || return 0
    local -a argv=()
    read -r -a argv <<< "$spec"
    local exe="${argv[0]}" base arg
    base="$(basename "$exe")"
    case "$base" in
        vosk-transcriber|whisper-cli|whisper|gepama-stt|gepama-stt-cloud|\
        piper|espeak-ng|gepama-tts|muse-cli) ;;
        *)
            echo "gepama-voice: refusing non-allowlisted command: $base" >&2
            return 1 ;;
    esac
    for arg in "${argv[@]:1}"; do
        case "$arg" in
            *[!A-Za-z0-9_./:=,-]*)
                echo "gepama-voice: refusing unsafe argument: $arg" >&2
                return 1 ;;
        esac
    done
    if [ "$SIMULATE" = "1" ]; then
        printf '[SIM] exec' >&2
        printf ' %q' "${argv[@]}" "$@" >&2
        printf '\n' >&2
        # Fake transcript so the handoff chain is visible in tests.
        echo "halo gepama"
        return 0
    fi
    if ! command -v "$exe" >/dev/null 2>&1 && [ ! -x "$exe" ]; then
        echo "gepama-voice: command not found: $exe" >&2
        return 1
    fi
    "${argv[@]}" "$@"
}

cleanup_record() {
    led_set 0 >/dev/null 2>&1 || true
    rm -f "$IN_WAV"
}

case "$CMD" in
    status)
        if ! has_mic; then
            write_state no_mic
        elif is_muted; then
            write_state muted
        else
            write_state idle
        fi
        ;;
    test-mic)
        if ! has_mic; then
            echo "gepama-voice: no microphone detected (Pi 3 B+ has no built-in mic; attach USB/I2S)"
            write_state no_mic
            exit 10
        fi
        if [ "$SIMULATE" = "1" ]; then
            echo "[SIM] arecord -D $CAPTURE_DEVICE -d 2 -f S16_LE -r 16000 -c 1 $IN_WAV"
            printf 'SIM_WAV' > "$IN_WAV"
            echo "gepama-voice: simulate mic OK, wrote SIM_WAV to $IN_WAV"
        else
            arecord -q -D "$CAPTURE_DEVICE" -d 2 -f S16_LE -r 16000 \
                -c 1 "$IN_WAV"
            echo "gepama-voice: mic OK, 2s sample at $IN_WAV"
        fi
        write_state idle
        ;;
    test-speaker)
        TEXT="Tes suara Gepa Gema OS. Speaker berfungsi."
        if [ "$SIMULATE" = "1" ]; then
            echo "[SIM] espeak-ng -v id --stdout \"$TEXT\" | aplay -D $PLAYBACK_DEVICE"
            echo "[SIM] fallback: speaker-test -t sine -f 440 -l 1"
            write_state idle
            exit 0
        fi
        if command -v espeak-ng >/dev/null 2>&1 \
           && command -v aplay >/dev/null 2>&1; then
            espeak-ng -v id --stdout "$TEXT" | aplay -q -D "$PLAYBACK_DEVICE"
        elif command -v speaker-test >/dev/null 2>&1; then
            speaker-test -t sine -f 440 -l 1 -D "$PLAYBACK_DEVICE" || true
        else
            echo "gepama-voice: no espeak-ng/aplay/speaker-test available" >&2
            exit 1
        fi
        write_state idle
        ;;
    record-once)
        if ! has_mic; then
            echo "gepama-voice: record cancelled, no microphone"
            write_state no_mic
            exit 10
        fi
        if is_muted; then
            echo "gepama-voice: record cancelled, mute switch on (GPIO$MUTE_GPIO)"
            write_state muted
            exit 11
        fi
        trap cleanup_record EXIT INT TERM INT TERM
        led_set 1
        write_state listening >/dev/null
        if [ "$SIMULATE" = "1" ]; then
            echo "[SIM] sox -t alsa $CAPTURE_DEVICE $IN_WAV silence 1 0.1 ${SILENCE_THRESHOLD:-1%} 1 1.2 ${SILENCE_THRESHOLD:-1%} trim 0 $MAX_RECORD_SEC"
            printf 'SIM_WAV' > "$IN_WAV"
        elif command -v sox >/dev/null 2>&1; then
            # VAD: start on sound, stop after 1.2s silence, cap 10s.
            sox -q -t alsa "$CAPTURE_DEVICE" -r 16000 -c 1 "$IN_WAV" \
                silence 1 0.1 ${SILENCE_THRESHOLD:-1%} 1 1.2 ${SILENCE_THRESHOLD:-1%} trim 0 "$MAX_RECORD_SEC" || true
        else
            arecord -q -D "$CAPTURE_DEVICE" -d "$MAX_RECORD_SEC" \
                -f S16_LE -r 16000 -c 1 "$IN_WAV"
        fi
        led_set 0
        # Handoff: STT_CMD in.wav -> text -> TTS_CMD "text".
        # Utterance lives only in tmpfs and is deleted afterwards.
        TRANSCRIPT=""
        if [ -n "$STT_CMD" ]; then
            TRANSCRIPT="$(run_configured_cmd "$STT_CMD" "$IN_WAV" || true)"
            echo "gepama-voice: transcript: $TRANSCRIPT"
        else
            echo "gepama-voice: no stt_cmd configured, skipping STT handoff"
        fi
        if [ -n "$TTS_CMD" ] && [ -n "$TRANSCRIPT" ]; then
            run_configured_cmd "$TTS_CMD" "$TRANSCRIPT" >/dev/null || true
        fi
        cleanup_record
        trap - EXIT INT TERM
        write_state done
        ;;
esac
