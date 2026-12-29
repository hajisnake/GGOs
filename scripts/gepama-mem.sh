#!/usr/bin/env bash
# GepaGemaOS memory manager — original work for GepaGemaOS (Gemini + Muse).
#
# Locked team decisions (Mangden delegated to Cinta+Gemini):
#   * ZRAM zstd sized 75% of RAM (~768MB on Pi 3, final team decision), swap priority 100
#   * vm.swappiness=80, page-cluster=0 (final team decision)
#   * Tier-2 swapfile on /data, 256MB steps to 1GB max prio10, only
#     when MemAvailable<150MB or PSI some avg10>20; shrinks when
#     MemAvailable>400MB and PSI<5 for two consecutive cycles
#   * Idle targets: headless <120MB RAM, tv/kiosk <200MB pre-media
#   * Only services for the active mode run; cgroup MemoryMax per
#     service; OOM policy protects core/power/net, kills media/
#     browser first
#
# Honest limits: big swap is NOT real RAM. ZRAM eats Pi 3 CPU and
# its effective gain depends on compression ratio (typically ~2-3x
# for anonymous pages, far less for already-compressed data).
# Tier-2 swap on microSD is slow and wears the card; it is an
# emergency pressure valve, not a performance feature, and stays
# off in vehicle mode except under critical pressure.
#
# Usage: gepama-mem.sh status|apply|simulate
# Simulate env: GEPAMA_SIM_MEMTOTAL_KB, GEPAMA_SIM_MEMAVAILABLE_KB,
#   GEPAMA_SIM_PSI_AVG10, GEPAMA_SIM_MODE, GEPAMA_SIM_SWAPFILE_MB
set -euo pipefail

CMD="${1:-status}"
RUN="${GEPAMA_RUN_DIR:-/run/gepama}"
STATE_FILE="$RUN/mem.json"
SWAPFILE="${GEPAMA_SWAPFILE:-/data/swapfile}"
COOLDOWN_FILE="$RUN/mem-last-change"
COOLDOWN_SECONDS=300
PSI_HIGH=20        # avg10 % some-pressure: grow tier-2
PSI_CRITICAL=50    # emergency: grow even in vehicle mode
PSI_LOW=5          # shrink tier-2 when pressure is gone (2 cycles)
TIER2_MAX_MB=1024
TIER2_STEP_MB=256
AVAIL_GROW_MB=150
AVAIL_SHRINK_MB=400

case "$CMD" in
    status|apply|simulate) ;;
    -h|--help)
        echo "Usage: gepama-mem.sh status|apply|simulate"; exit 0 ;;
    *) echo "gepama-mem: unknown command: $CMD" >&2; exit 2 ;;
esac
SIMULATE=0
[ "$CMD" = "simulate" ] && SIMULATE=1
if [ "$SIMULATE" = "1" ] && [ -z "${GEPAMA_RUN_DIR:-}" ]; then
    RUN="/tmp/gepama-mem-sim"
    STATE_FILE="$RUN/mem.json"
    COOLDOWN_FILE="$RUN/mem-last-change"
fi
mkdir -p "$RUN" 2>/dev/null || true

meminfo_kb() {
    # $1 = MemTotal|MemAvailable|SwapTotal|SwapFree
    if [ "$SIMULATE" = "1" ]; then
        case "$1" in
            MemTotal) echo "${GEPAMA_SIM_MEMTOTAL_KB:-1048576}" ;;
            MemAvailable) echo "${GEPAMA_SIM_MEMAVAILABLE_KB:-524288}" ;;
            SwapTotal) echo "${GEPAMA_SIM_SWAPTOTAL_KB:-1572864}" ;;
            SwapFree) echo "${GEPAMA_SIM_SWAPFREE_KB:-1048576}" ;;
        esac
        return 0
    fi
    awk -v k="$1:" '$1==k{print $2}' /proc/meminfo
}

psi_avg10() {
    if [ "$SIMULATE" = "1" ]; then
        echo "${GEPAMA_SIM_PSI_AVG10:-0}"
        return 0
    fi
    if [ -r /proc/pressure/memory ]; then
        awk '/^some/{for(i=1;i<=NF;i++) if($i ~ /^avg10=/){sub("avg10=","",$i); print $i}}' \
            /proc/pressure/memory
    else
        echo 0
    fi
}

current_mode() {
    if [ "$SIMULATE" = "1" ]; then
        echo "${GEPAMA_SIM_MODE:-headless}"; return 0
    fi
    if [ -r /data/gepama/mode ]; then
        tr -d '[:space:]' < /data/gepama/mode; echo; return 0
    fi
    echo headless
}

swapfile_mb() {
    if [ "$SIMULATE" = "1" ]; then
        echo "${GEPAMA_SIM_SWAPFILE_MB:-0}"; return 0
    fi
    if [ -e "$SWAPFILE" ]; then
        echo $(( $(stat -c %s "$SWAPFILE") / 1048576 ))
    else
        echo 0
    fi
}

# Decision logic, pure and simulate-testable.
decide() {
    local ram_mb="$1" avail_mb="$2" psi="$3" mode="$4" current_mb="$5"
    local zram_mb=$(( ram_mb * 3 / 4 ))
    local target="$current_mb" action="hold"
    local psi_int="${psi%.*}"; [ -n "$psi_int" ] || psi_int=0
    local low_streak=0
    [ -r "$RUN/mem-low-streak" ] && low_streak="$(cat "$RUN/mem-low-streak" 2>/dev/null || echo 0)"
    case "$low_streak" in *[!0-9]*) low_streak=0;; esac
    if [ "$psi_int" -ge "$PSI_CRITICAL" ] || [ "$avail_mb" -lt 60 ]; then
        target=$(( current_mb + TIER2_STEP_MB )); [ "$target" -gt "$TIER2_MAX_MB" ] && target="$TIER2_MAX_MB"
        action="grow-emergency"; low_streak=0
    elif [ "$psi_int" -gt "$PSI_HIGH" ] || [ "$avail_mb" -lt "$AVAIL_GROW_MB" ]; then
        low_streak=0
        if [ "$mode" = "vehicle" ]; then action="hold-vehicle"
        elif [ "$current_mb" -lt "$TIER2_MAX_MB" ]; then
            target=$(( current_mb + TIER2_STEP_MB )); [ "$target" -gt "$TIER2_MAX_MB" ] && target="$TIER2_MAX_MB"; action="grow"
        else action="hold-max"; fi
    elif [ "$psi_int" -lt "$PSI_LOW" ] && [ "$avail_mb" -gt "$AVAIL_SHRINK_MB" ] && [ "$current_mb" -gt 0 ]; then
        low_streak=$(( low_streak + 1 ))
        if [ "$low_streak" -ge 2 ]; then
            target=$(( current_mb - TIER2_STEP_MB )); [ "$target" -lt 0 ] && target=0; action="shrink"; low_streak=0
        else action="shrink-wait"; fi
    else
        low_streak=0
    fi
    printf '%s' "$low_streak" > "$RUN/mem-low-streak" 2>/dev/null || true
    printf '%s %s %s' "$zram_mb" "$target" "$action"
}

RAM_MB=$(( $(meminfo_kb MemTotal) / 1024 ))
AVAIL_MB=$(( $(meminfo_kb MemAvailable) / 1024 ))
PSI="$(psi_avg10)"
MODE="$(current_mode)"
CURRENT_MB="$(swapfile_mb)"
read -r ZRAM_MB TIER2_MB ACTION <<< "$(decide "$RAM_MB" "$AVAIL_MB" "$PSI" "$MODE" "$CURRENT_MB")"

write_state() {
    printf '{"mode":"%s","ram_total_mb":%s,"ram_available_mb":%s,"psi_avg10":%s,"zram_target_mb":%s,"zram_priority":100,"tier2_current_mb":%s,"tier2_target_mb":%s,"tier2_max_mb":%s,"action":"%s","ts":%s}\n' \
        "$MODE" "$RAM_MB" "$AVAIL_MB" "$PSI" "$ZRAM_MB" "$CURRENT_MB" \
        "$TIER2_MB" "$TIER2_MAX_MB" "$ACTION" "$(date +%s)" \
        > "$STATE_FILE.tmp"
    mv "$STATE_FILE.tmp" "$STATE_FILE"
    cat "$STATE_FILE"
}

run_cmd() {
    if [ "$SIMULATE" = "1" ] || [ "$CMD" = "status" ]; then
        printf '[SIM]'; printf ' %q' "$@"; printf '\n'
    else
        printf '+'; printf ' %q' "$@"; printf '\n'
        "$@"
    fi
}

apply_zram() {
    # Preferred path is systemd-zram-generator with our config
    # (zram-size = ram * 0.75). This fallback sets up zram0 directly
    # when the generator did not run. Never resizes a live zram.
    if grep -q zram /proc/swaps 2>/dev/null; then
        echo "gepama-mem: zram swap already active"
        return 0
    fi
    if [ "$SIMULATE" = "1" ]; then
        echo "[SIM] zram: algorithm=zstd disksize=${ZRAM_MB}MB mkswap swapon -p 100 /dev/zram0"
        return 0
    fi
    if [ -e /dev/zram0 ]; then
        echo zstd > /sys/block/zram0/comp_algorithm || true
        echo "${ZRAM_MB}M" > /sys/block/zram0/disksize
        mkswap /dev/zram0 >/dev/null
        swapon -p 100 /dev/zram0
        echo "gepama-mem: zram ${ZRAM_MB}MB zstd active, priority 100"
    else
        echo "gepama-mem: /dev/zram0 absent (kernel CONFIG_ZRAM?), skipping" >&2
    fi
}

apply_tier2() {
    if [ "$TIER2_MB" = "$CURRENT_MB" ]; then
        echo "gepama-mem: tier-2 swap unchanged at ${CURRENT_MB}MB ($ACTION)"
        return 0
    fi
    # SD wear guard: at most one resize per cooldown window,
    # emergency growth excepted.
    if [ "$SIMULATE" = "0" ] && [ "$ACTION" != "grow-emergency" ] \
       && [ -e "$COOLDOWN_FILE" ]; then
        local last now
        last="$(cat "$COOLDOWN_FILE" 2>/dev/null || echo 0)"
        now="$(date +%s)"
        if [ $((now - last)) -lt "$COOLDOWN_SECONDS" ]; then
            echo "gepama-mem: tier-2 resize in cooldown (SD wear guard), holding"
            return 0
        fi
    fi
    if [ "$TIER2_MB" = "0" ]; then
        run_cmd swapoff "$SWAPFILE"
        run_cmd rm -f "$SWAPFILE"
        echo "gepama-mem: tier-2 swap off and removed (pressure gone)"
    else
        echo "gepama-mem: WARNING tier-2 swap on microSD is slow and wears the card; emergency valve only"
        run_cmd swapoff "$SWAPFILE" || true
        if command -v fallocate >/dev/null 2>&1; then
            run_cmd fallocate -l "${TIER2_MB}M" "$SWAPFILE"
        else
            run_cmd dd if=/dev/zero of="$SWAPFILE" bs=1M count="$TIER2_MB" status=none
        fi
        run_cmd chmod 600 "$SWAPFILE"
        run_cmd mkswap "$SWAPFILE"
        run_cmd swapon -p 10 "$SWAPFILE"
        echo "gepama-mem: tier-2 swap ${TIER2_MB}MB active, priority 10"
    fi
    [ "$SIMULATE" = "0" ] && date +%s > "$COOLDOWN_FILE" || true
}

case "$CMD" in
    status)
        write_state
        ;;
    simulate)
        write_state
        apply_zram
        apply_tier2
        ;;
    apply)
        if [ "$(id -u)" != "0" ]; then
            echo "gepama-mem: apply needs root" >&2; exit 1
        fi
        write_state
        apply_zram
        apply_tier2
        ;;
esac
