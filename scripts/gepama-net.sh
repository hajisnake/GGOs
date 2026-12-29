#!/usr/bin/env bash
# GepaGemaOS network state machine — spec by Gemini, implemented for
# GepaGemaOS (Gemini + Muse). No NetworkManager: wpa_supplicant +
# hostapd + dnsmasq + nftables only (~8-12MB RAM).
#
# Modes:
#   ap_config  setup AP GepaGemaOS-XXXX 192.168.4.1 + captive portal
#   ap_router  share upstream (eth0/usb0/wwan0/bnep0) as WiFi AP
#              with NAT, ~40-70Mbps, max 10 clients, WPA2-PSK
#   sta_ap     STA+AP on single Pi 3 radio via uap0, same channel,
#              ~15-25Mbps, throughput -50%, EXPERIMENTAL
#   client     WiFi client only (wpa_supplicant)
#   off        everything down
# Monitor (ap_router/sta_ap): every 10s check upstream; if it
# changes, re-apply NAT only — AP stays up, clients keep leases,
# offline page state is reported while upstream is gone.
#
# Cinta fixes vs the raw spec (recorded for Gemini):
#   * run_cmd takes argv arrays, never evals config-derived strings;
#   * --simulate writes state/mode under /tmp, never touches host
#     networking, and monitor stops after 1 cycle;
#   * missing CFG hostapd/dnsmasq files are rendered from templates
#     in /opt/gepama/templates (or ../config in the repo) into RUN;
#   * upstream "none" keeps AP alive without NAT instead of failing;
#   * CFG/RUN overridable via GEPAMA_CFG_DIR/GEPAMA_RUN_DIR for tests.
set -euo pipefail

CFG="${GEPAMA_CFG_DIR:-/etc/gepama}"
RUN="${GEPAMA_RUN_DIR:-/run/gepama}"
SIMULATE=0
ONCE=0
MODE=""
AP_IP="192.168.4.1"
AP_NET="192.168.4.0/24"
WLAN="wlan0"
UAP="uap0"

usage() {
    cat <<'EOF'
Usage: gepama-net.sh [--simulate] [--once]
                    [client|ap_config|ap_router|sta_ap|off]
No mode argument: read $CFG/net.mode (default ap_config).
EOF
}

while [ $# -gt 0 ]; do
    case "$1" in
        --simulate) SIMULATE=1; shift ;;
        --once) ONCE=1; shift ;;
        client|ap_config|ap_router|sta_ap|off) MODE="$1"; shift ;;
        # Backwards-compatible aliases from earlier drafts.
        ap) MODE="ap_config"; shift ;;
        tether) MODE="ap_router"; shift ;;
        repeater) MODE="sta_ap"; shift ;;
        -h|--help) usage; exit 0 ;;
        *) echo "gepama-net: unknown argument: $1" >&2; usage >&2; exit 2 ;;
    esac
done

if [ "$SIMULATE" = "1" ]; then
    # Never touch host state in simulation unless caller pinned dirs.
    [ -n "${GEPAMA_CFG_DIR:-}" ] || CFG="/tmp/gepama-net-sim/cfg"
    [ -n "${GEPAMA_RUN_DIR:-}" ] || RUN="/tmp/gepama-net-sim/run"
fi
mkdir -p "$CFG" "$RUN" 2>/dev/null || true

STATE_FILE="$RUN/net.json"
MODE_FILE="$CFG/net.mode"
if [ -z "$MODE" ]; then
    if [ -r "$MODE_FILE" ]; then
        MODE="$(tr -d '[:space:]' < "$MODE_FILE")"
    fi
    [ -n "$MODE" ] || MODE="ap_config"
fi
case "$MODE" in
    client|ap_config|ap_router|sta_ap|off) ;;
    *) echo "gepama-net: invalid mode in $MODE_FILE: $MODE" >&2; exit 2 ;;
esac

# --- helpers ---------------------------------------------------------
run_cmd() {
    # argv only, no eval: config values can never become shell code.
    if [ "$SIMULATE" = "1" ]; then
        printf '[SIM]'
        printf ' %q' "$@"
        printf '\n'
    else
        printf '+'
        printf ' %q' "$@"
        printf '\n'
        "$@"
    fi
}

cfg_get() {
    local key="$1" default="$2" value="" conf="$CFG/gepama.conf"
    if [ -r "$conf" ]; then
        value="$(grep -E "^[[:space:]]*${key}[[:space:]]*=" "$conf" 2>/dev/null \
            | tail -n 1 | cut -d= -f2- | sed 's/^[[:space:]]*//;s/[[:space:]]*$//' || true)"
    fi
    if [ -n "$value" ]; then printf '%s' "$value"; else printf '%s' "$default"; fi
}

AP_SSID="$(cfg_get ap_ssid "")"
if [ -z "$AP_SSID" ]; then
    mac_tail=""
    [ -r "/sys/class/net/$WLAN/address" ] \
        && mac_tail="$(tr -d ':' < "/sys/class/net/$WLAN/address" | tail -c 5 | tr 'a-f' 'A-F')"
    AP_SSID="GepaGemaOS-${mac_tail:-SETUP}"
fi
AP_PASSWORD="$(cfg_get ap_password "")"
AP_CHANNEL="$(cfg_get ap_channel 6)"
AP_MAX_CLIENTS="$(cfg_get ap_max_clients 10)"
AP_COUNTRY="$(cfg_get ap_country ID)"

template_dir() {
    local script_dir cand
    script_dir="$(cd "$(dirname "$0")" && pwd)"
    for cand in "${GEPAMA_TEMPLATE_DIR:-}" "$script_dir/../config" \
                "/opt/gepama/templates" "$CFG/templates"; do
        if [ -n "$cand" ] && [ -r "$cand/hostapd.conf.template" ]; then
            printf '%s' "$cand"; return 0
        fi
    done
    printf '%s' "$script_dir/../config"
}

# Resolve a config file: prefer $CFG/<name>, else render template
# <name>.template into $RUN/<name> with values from gepama.conf.
resolve_conf() {
    local name="$1" upstream="${2:-eth0}"
    if [ -r "$CFG/$name" ]; then
        printf '%s' "$CFG/$name"; return 0
    fi
    local tpl dst
    tpl="$(template_dir)/$name.template"
    dst="$RUN/$name"
    if [ -r "$tpl" ]; then
        sed -e "s|{{AP_IFACE}}|$WLAN|g" \
            -e "s|{{AP_SSID}}|$AP_SSID|g" \
            -e "s|{{AP_PASSWORD}}|$AP_PASSWORD|g" \
            -e "s|{{AP_IP}}|$AP_IP|g" \
            -e "s|{{AP_CHANNEL}}|$AP_CHANNEL|g" \
            -e "s|{{AP_HW_MODE}}|g|g" \
            -e "s|{{AP_MAX_CLIENTS}}|$AP_MAX_CLIENTS|g" \
            -e "s|{{AP_COUNTRY}}|$AP_COUNTRY|g" \
            -e "s|{{UPSTREAM_IFACE}}|$upstream|g" \
            "$tpl" > "$dst"
        if [ -z "$AP_PASSWORD" ]; then
            sed -i '/#GEPAMA_WPA_BEGIN/,/#GEPAMA_WPA_END/d' "$dst"
        else
            sed -i '/#GEPAMA_WPA_BEGIN/d;/#GEPAMA_WPA_END/d' "$dst"
        fi
        chmod 600 "$dst" 2>/dev/null || true
        printf '%s' "$dst"; return 0
    fi
    printf '%s' "$CFG/$name"
}

detect_upstream() {
    if [ "$SIMULATE" = "1" ]; then
        printf '%s' "${GEPAMA_SIM_UPSTREAM:-eth0}"
        return 0
    fi
    local iface carrier
    for iface in eth0 usb0 wwan0 bnep0; do
        carrier="/sys/class/net/$iface/carrier"
        if [ -r "$carrier" ] && [ "$(cat "$carrier" 2>/dev/null)" = "1" ]; then
            printf '%s' "$iface"; return 0
        fi
    done
    printf 'none'
}

check_internet() {
    if [ "$SIMULATE" = "1" ]; then
        [ "${GEPAMA_SIM_ONLINE:-1}" = "1" ] && echo 1 || echo 0
        return 0
    fi
    # Two independent targets: one transient failure != offline.
    if ping -c 1 -W 2 1.1.1.1 >/dev/null 2>&1 || ping -c 1 -W 2 8.8.8.8 >/dev/null 2>&1; then echo 1; else echo 0; fi
}

write_state() {
    local upstream="$1" online="$2" captive=0 clients="null"
    [ "$MODE" = "ap_config" ] && captive=1
    [ "$online" = "0" ] && [ "$MODE" = "ap_router" ] && captive=1
    if [ -r "$RUN/dnsmasq.leases" ]; then
        clients="$(awk -v now="$(date +%s)" '$1>now{c++} END{print c+0}' "$RUN/dnsmasq.leases" 2>/dev/null || echo 0)"
    fi
    mkdir -p "$RUN" 2>/dev/null || true
    printf '{"mode":"%s","upstream":"%s","online":%s,"ssid":"%s","ap_ip":"%s","channel":%s,"clients":%s,"max_clients":%s,"captive_portal":%s,"ts":%s}\n' \
        "$MODE" "$upstream" "$online" "$AP_SSID" "$AP_IP" "$AP_CHANNEL" \
        "$clients" "$AP_MAX_CLIENTS" \
        "$([ "$captive" = "1" ] && echo true || echo false)" \
        "$(date +%s)" > "$STATE_FILE.tmp"
    mv "$STATE_FILE.tmp" "$STATE_FILE"
    printf '%s\n' "$MODE" > "$MODE_FILE" 2>/dev/null || true
    cat "$STATE_FILE"
}

stop_services() {
    # Explicit PID files only (Gemini patch): never pkill -f patterns.
    local name pidfile pid
    for name in hostapd dnsmasq wpa_supplicant; do
        pidfile="$RUN/$name.pid"
        if [ "$SIMULATE" = "1" ]; then echo "[SIM] kill $(cat "$pidfile" 2>/dev/null || echo "<$name.pid>") # $name"; continue; fi
        if [ -r "$pidfile" ]; then
            pid="$(cat "$pidfile" 2>/dev/null || true)"
            case "$pid" in ''|*[!0-9]*) ;; *) kill "$pid" 2>/dev/null || true;; esac
            rm -f "$pidfile"
        fi
    done
    run_cmd nft delete table ip gepama_nat || true
    run_cmd nft delete table inet gepama_filter || true
    # Flush stale AP addresses on both interfaces before mode switch.
    run_cmd ip addr flush dev "$WLAN" || true
    run_cmd ip addr flush dev "$UAP" || true
    run_cmd iw dev "$UAP" del || true
}

apply_nat() {
    # $1 = upstream iface, $2 = AP iface (default wlan0).
    # Re-applies NAT only; AP is not restarted.
    local upstream="$1" ap_iface="${2:-$WLAN}" nft_conf
    if [ "$upstream" = "none" ] || [ -z "$upstream" ]; then
        echo "gepama-net: no upstream, AP stays up without NAT (offline page state)"
        return 0
    fi
    nft_conf="$(resolve_conf nftables-tether.conf "$upstream")"
    run_cmd sysctl -w net.ipv4.ip_forward=1
    run_cmd nft -f "$nft_conf"
    run_cmd nft add rule ip gepama_nat postrouting \
        ip saddr "$AP_NET" oifname "$upstream" masquerade
    run_cmd nft add rule inet gepama_filter forward \
        iifname "$ap_iface" oifname "$upstream" accept
    run_cmd nft add rule inet gepama_filter forward \
        iifname "$upstream" ct state related,established accept
}

start_dnsmasq() {
    local conf
    conf="$(resolve_conf "$1")"
    run_cmd dnsmasq --conf-file="$conf" --pid-file="$RUN/dnsmasq.pid"
}

enter_mode() {
    local upstream online
    upstream="$(detect_upstream)"
    online="$(check_internet)"
    echo "gepama-net: mode=$MODE upstream=$upstream online=$online ssid=$AP_SSID"
    stop_services
    case "$MODE" in
        ap_config)
            run_cmd ip addr add "$AP_IP/24" dev "$WLAN" || true
            run_cmd ip link set "$WLAN" up
            run_cmd hostapd -B -P "$RUN/hostapd.pid" "$(resolve_conf hostapd-config.conf)"
            start_dnsmasq dnsmasq-captive.conf
            ;;
        ap_router)
            if [ "$SIMULATE" = "0" ] && [ "${#AP_PASSWORD}" -lt 8 ] \
               && [ ! -r "$CFG/hostapd.conf" ]; then
                echo "gepama-net: ap_router needs ap_password >=8 chars (first-boot generates a unique one)" >&2
                return 1
            fi
            run_cmd ip addr add "$AP_IP/24" dev "$WLAN" || true
            run_cmd ip link set "$WLAN" up
            run_cmd hostapd -B -P "$RUN/hostapd.pid" "$(resolve_conf hostapd.conf)"
            start_dnsmasq dnsmasq.conf
            apply_nat "$upstream"
            ;;
        sta_ap)
            echo "gepama-net: EXPERIMENTAL sta_ap, same channel, throughput -50%"
            if [ "$SIMULATE" = "0" ] && command -v iw >/dev/null 2>&1; then
                sta_channel="$(iw dev "$WLAN" info 2>/dev/null \
                    | awk '/channel/{print $2; exit}' || true)"
                [ -n "${sta_channel:-}" ] && AP_CHANNEL="$sta_channel"
            fi
            run_cmd iw dev "$WLAN" interface add "$UAP" type __ap
            run_cmd ip addr add "$AP_IP/24" dev "$UAP" || true
            run_cmd ip link set "$UAP" up
            run_cmd wpa_supplicant -B -P "$RUN/wpa_supplicant.pid" -i "$WLAN" \
                -c "$(resolve_conf wpa_supplicant.conf)"
            run_cmd hostapd -B -P "$RUN/hostapd.pid" "$(resolve_conf hostapd-uap.conf)"
            start_dnsmasq dnsmasq-uap.conf
            apply_nat "$WLAN" "$UAP"
            upstream="$WLAN"
            ;;
        client)
            run_cmd ip link set "$WLAN" up
            run_cmd wpa_supplicant -B -P "$RUN/wpa_supplicant.pid" -i "$WLAN" \
                -c "$(resolve_conf wpa_supplicant.conf)"
            ;;
        off)
            run_cmd ip link set "$WLAN" down
            ;;
    esac
    write_state "$upstream" "$online"
    LAST_UPSTREAM="$upstream"
}

monitor() {
    # ap_router/sta_ap only. Upstream change -> apply_nat only.
    local cycles=0 upstream online
    while :; do
        cycles=$((cycles + 1))
        if [ "$SIMULATE" = "1" ]; then
            upstream="$(detect_upstream)"
            [ "$MODE" = "sta_ap" ] && upstream="$WLAN"
            online="$(check_internet)"
            echo "gepama-net: [SIM] monitor cycle $cycles upstream=$upstream online=$online (stopping after 1 cycle)"
            write_state "$upstream" "$online" >/dev/null
            break
        fi
        sleep 10
        upstream="$(detect_upstream)"
        [ "$MODE" = "sta_ap" ] && upstream="$WLAN"
        online="$(check_internet)"
        if [ "$MODE" = "ap_router" ] && [ "$upstream" != "$LAST_UPSTREAM" ]; then
            echo "gepama-net: upstream changed $LAST_UPSTREAM -> $upstream, re-applying NAT only"
            apply_nat "$upstream"
            LAST_UPSTREAM="$upstream"
        fi
        write_state "$upstream" "$online" >/dev/null
    done
}

LAST_UPSTREAM="none"
enter_mode
if [ "$ONCE" = "0" ]; then
    case "$MODE" in
        ap_router|sta_ap) monitor ;;
    esac
fi
