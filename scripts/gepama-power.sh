#!/usr/bin/env bash
# GepaGemaOS power manager — original work for GepaGemaOS (Gemini + Muse).
#
# Vehicle ignition watcher (spec: Gemini; latch rule: Muse review):
#   GPIO17  ignition sense via optocoupler (never 12V direct to GPIO)
#   GPIO26  power latch, owned by the KERNEL via
#           dtoverlay=gpio-poweroff,gpiopin=26,active_low=1
#           (Gemini design). Userspace never drives GPIO26: the
#           kernel drops the latch only after unmount/sync during
#           poweroff, so power cannot be cut mid-write.
#   Debounce 4s anti-starter: ignition dips while cranking the engine
#   must not trigger shutdown. Shutdown only after ignition stays
#   OFF for the full latch delay (default 18s, design range 15-20s),
#   and only if ignition was seen ON first (bench units that boot
#   with ignition off never shut themselves down).
#   Sequence: stop gepama-media/gepama-obd -> sync -> poweroff.
#   Status JSON in RAM: /run/gepama/power.json
#     {"ignition":bool,"off_seconds":N,"throttled":"0x.."|null,"ts":epoch}
#
# Safe without hardware: missing gpioget -> ignition reads 0.
# --simulate reads ignition from a file and never powers off.
set -u

CONFIG="${GEPAMA_CONFIG:-/etc/gepama/gepama.conf}"
STATUS_FILE="/run/gepama/power.json"
SIMULATE=0
SIMULATE_FILE="${GEPAMA_SIMULATE_FILE:-/tmp/gepama-ignition-sim}"
DRY_RUN=0
ONCE=0
POLL_SECONDS=1
DEBOUNCE_SECONDS=4
SHUTDOWN_DELAY=18
IGNITION_GPIO=17
LATCH_GPIO=27
GPIO_CHIP="gpiochip0"
LATCH_PID=""
SHUTTING_DOWN=0

usage() {
    cat <<'EOF'
Usage: gepama-power.sh [--simulate] [--simulate-file FILE] [--dry-run]
                      [--once] [--status-file FILE] [--config FILE]
                      [--shutdown-delay SEC] [--debounce SEC]
                      [--poll SEC]
EOF
}

while [ $# -gt 0 ]; do
    case "$1" in
        --simulate) SIMULATE=1; DRY_RUN=1; shift ;;
        --simulate-file) SIMULATE_FILE="$2"; shift 2 ;;
        --dry-run) DRY_RUN=1; shift ;;
        --once) ONCE=1; shift ;;
        --status-file) STATUS_FILE="$2"; shift 2 ;;
        --config) CONFIG="$2"; shift 2 ;;
        --shutdown-delay) SHUTDOWN_DELAY="$2"; shift 2 ;;
        --debounce) DEBOUNCE_SECONDS="$2"; shift 2 ;;
        --poll) POLL_SECONDS="$2"; shift 2 ;;
        -h|--help) usage; exit 0 ;;
        *) echo "gepama-power: unknown argument: $1" >&2; usage >&2; exit 2 ;;
    esac
done

# --- tiny INI reader (key = value, sections ignored) -------------------
cfg_get() {
    local key="$1" default="$2" value=""
    if [ -r "$CONFIG" ]; then
        value="$(grep -E "^[[:space:]]*${key}[[:space:]]*=" "$CONFIG" 2>/dev/null \
            | tail -n 1 | cut -d= -f2- | sed 's/^[[:space:]]*//;s/[[:space:]]*$//')"
    fi
    if [ -n "$value" ]; then printf '%s' "$value"; else printf '%s' "$default"; fi
}

VEHICLE_ENABLED="$(cfg_get vehicle_enabled false)"
IGNITION_GPIO="$(cfg_get ignition_gpio "$IGNITION_GPIO")"
LATCH_GPIO="$(cfg_get latch_gpio "$LATCH_GPIO")"
# CLI --shutdown-delay wins only if explicitly different from default
# handling is overkill; config sets the base, CLI already parsed above
# into SHUTDOWN_DELAY, so only apply config when it is not the default
# bench case: keep CLI value if user passed one via env override.
if [ -n "${GEPAMA_SHUTDOWN_DELAY:-}" ]; then
    SHUTDOWN_DELAY="$GEPAMA_SHUTDOWN_DELAY"
elif [ "$SHUTDOWN_DELAY" = "18" ]; then
    SHUTDOWN_DELAY="$(cfg_get shutdown_delay_seconds 18)"
fi
if [ "$(cfg_get power_dry_run true)" = "true" ] && [ "$SIMULATE" = "0" ] \
   && [ -z "${GEPAMA_POWER_REAL:-}" ]; then
    DRY_RUN=1
fi

if [ "$VEHICLE_ENABLED" != "true" ] && [ "$SIMULATE" = "0" ]; then
    echo "gepama-power: vehicle mode disabled in $CONFIG, exiting"
    exit 0
fi

# Effective trigger = max(debounce, latch delay); debounce alone (4s)
# only filters starter-motor dips, it never shuts down by itself.
TRIGGER_SECONDS="$SHUTDOWN_DELAY"
awk "BEGIN{exit !($DEBOUNCE_SECONDS > $TRIGGER_SECONDS)}" 2>/dev/null \
    && TRIGGER_SECONDS="$DEBOUNCE_SECONDS"

# --- GPIO helpers (libgpiod) -------------------------------------------
read_ignition() {
    if [ "$SIMULATE" = "1" ]; then
        local raw="0"
        [ -r "$SIMULATE_FILE" ] && raw="$(tr -d '[:space:]' < "$SIMULATE_FILE")"
        case "$raw" in 1|on|true|yes) echo 1 ;; *) echo 0 ;; esac
        return 0
    fi
    if command -v gpioget >/dev/null 2>&1; then
        local out=""
        out="$(gpioget "$GPIO_CHIP" "$IGNITION_GPIO" 2>/dev/null || true)"
        case "$out" in
            *active*|*\"=1\"*|1) echo 1; return 0 ;;
            *inactive*|*\"=0\"*|0) echo 0; return 0 ;;
        esac
    fi
    echo 0  # no hardware / no libgpiod: safe fallback
}

hold_latch() {
    # No gpioset here by design: gpio-poweroff overlay owns GPIO26.
    echo "gepama-power: latch GPIO$LATCH_GPIO owned by kernel gpio-poweroff overlay"
}

release_latch() {
    # Userspace never releases the latch. On bench/simulate exit
    # there is nothing to release; in the vehicle the kernel drops
    # GPIO26 after unmount/sync as part of poweroff.
    :
}

trap 'release_latch; exit 0' INT TERM

throttled_raw() {
    if command -v vcgencmd >/dev/null 2>&1; then
        local out
        out="$(vcgencmd get_throttled 2>/dev/null || true)"
        case "$out" in
            throttled=*) printf '"%s"' "${out#throttled=}"; return 0 ;;
        esac
    fi
    printf 'null'
}

write_status() {
    local ignition="$1" off_seconds="$2" dir tmp
    dir="$(dirname "$STATUS_FILE")"
    mkdir -p "$dir" 2>/dev/null || { STATUS_FILE="/tmp/gepama-power.json"; dir="/tmp"; }
    tmp="$STATUS_FILE.tmp"
    local ign_json="false"
    [ "$ignition" = "1" ] && ign_json="true"
    printf '{"ignition":%s,"off_seconds":%s,"throttled":%s,"ts":%s}\n' \
        "$ign_json" "$off_seconds" "$(throttled_raw)" "$(date +%s)" > "$tmp" \
        && mv "$tmp" "$STATUS_FILE"
}

shutdown_sequence() {
    SHUTTING_DOWN=1
    echo "gepama-power: ignition OFF stable ${TRIGGER_SECONDS}s, shutting down"
    if [ "$DRY_RUN" = "1" ]; then
        echo "gepama-power: DRY-RUN: would stop gepama-media.service gepama-obd.service"
        echo "gepama-power: DRY-RUN: would sync, then systemctl poweroff"
        echo "gepama-power: DRY-RUN: kernel gpio-poweroff drops latch after unmount/sync"
        SHUTTING_DOWN=0
        release_latch
        return 0
    fi
    # Latch stays held through every step below; the kernel
    # gpio-poweroff driver drops it after unmount/sync, never us.
    systemctl stop gepama-media.service gepama-obd.service 2>/dev/null || true
    sync
    systemctl poweroff
    # If poweroff returns (failed), keep the latch held and stay up
    # rather than cutting power under a running system.
    echo "gepama-power: poweroff command returned, latch still kernel-held" >&2
    while :; do sleep 3600; done
}

hold_latch
echo "gepama-power: watching ignition GPIO$IGNITION_GPIO (debounce ${DEBOUNCE_SECONDS}s, latch delay ${TRIGGER_SECONDS}s, dry_run=$DRY_RUN, simulate=$SIMULATE)"

SEEN_ON=0
OFF_SECONDS=0
while :; do
    IGNITION="$(read_ignition)"
    if [ "$IGNITION" = "1" ]; then
        SEEN_ON=1
        OFF_SECONDS=0
    elif [ "$SEEN_ON" = "1" ]; then
        OFF_SECONDS="$(awk "BEGIN{printf \"%.1f\", $OFF_SECONDS + $POLL_SECONDS}")"
    fi
    write_status "$IGNITION" "$OFF_SECONDS"
    if [ "$ONCE" = "1" ]; then
        cat "$STATUS_FILE"
        release_latch
        exit 0
    fi
    if [ "$SEEN_ON" = "1" ] \
       && awk "BEGIN{exit !($OFF_SECONDS >= $TRIGGER_SECONDS)}"; then
        shutdown_sequence
        exit 0
    fi
    sleep "$POLL_SECONDS"
done
