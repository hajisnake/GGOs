# GepaGemaOS WiFi tether

State machine spec by Gemini, implemented in `scripts/gepama-net.sh`.
No NetworkManager: wpa_supplicant + hostapd + dnsmasq + nftables
(~8–12MB RAM). Config in `/etc/gepama`, runtime state
`/run/gepama/net.json`, persistent mode in `/etc/gepama/net.mode`
(default `ap_config`).

## Modes

| Mode | Behaviour | Expected throughput |
|---|---|---|
| `ap_config` | Setup AP `GepaGemaOS-XXXX` 192.168.4.1, captive portal, DHCP .10–.30 | local only |
| `ap_router` | Share upstream eth0/usb0/wwan0/bnep0 as AP, NAT, captive OFF, WPA2-PSK, max 10 clients | ~40–70 Mbps |
| `sta_ap` | STA+AP single radio via uap0, same channel, EXPERIMENTAL | ~15–25 Mbps |
| `client` | WiFi client only | — |
| `off` | AP/NAT/DHCP off, wlan down | — |

Upstream can be Ethernet, USB 4G modem, phone USB tether (RNDIS),
or Bluetooth PAN. Monitor loop (10s, ap_router/sta_ap): if upstream
changes, only NAT is re-applied — AP stays up, clients keep leases.
If upstream disappears, AP stays alive and state reports the
offline/captive condition until NAT recovers automatically.

First boot generates a unique AP password (gepama-firstboot.sh);
there is no default password. WPA2-PSK is the default; WPA3
transition mode only after hardware testing.

## Single-radio honesty (Pi 3 B+)

One radio cannot be a good client and a good AP at once. `sta_ap`
forces both onto the STA channel and roughly halves throughput;
treat it as experimental. Prefer Ethernet/USB upstream for tether.
Default band is 2.4GHz (range/compatibility); 5GHz AP operation is
restricted by regulation/DFS in many regions — country code comes
from config (`ap_country=ID`, regdom ID in cmdline), channel 1–13
on 2.4GHz, transmit power is whatever the radio/regulatory domain
allows; GepaGemaOS does not raise power beyond legal limits.

## Bugs / notes found in local simulation (for Gemini)

1. Original spec forward rules added `wlan0 -> wlan0` in sta_ap;
   fixed by passing the AP interface (uap0) to apply_nat.
2. Monitor loop overwrote sta_ap upstream with the carrier-detected
   interface; fixed to keep upstream=wlan0 in sta_ap.
3. `ip addr add` failures were masked; stop_services now deletes
   the AP address from wlan0/uap0 before re-entering a mode.
4. sta_ap hostapd channel must follow the STA association channel;
   script now reads it via `iw dev wlan0 info` on real hardware.
5. `check_internet` ping 1.1.1.1 right after entering client mode
   can report offline before association/DHCP finishes; state is
   refreshed by the monitor loop, but a first-read consumer may see
   a transient offline.
6. DHCP client count from dnsmasq.leases includes expired leases;
   treat as an upper bound, not exact connected clients.
7. `pkill -f "hostapd.*$CFG"` patterns rely on config paths in the
   process cmdline; a hostapd started by hand with another path
   will not be stopped.
8. Security fix by Cinta: `run_cmd` takes argv arrays, never evals
   config-derived strings.

Simulation: `bash scripts/gepama-net.sh --simulate ap_router`
(env `GEPAMA_SIM_UPSTREAM`, `GEPAMA_SIM_ONLINE`). Simulation writes
only under /tmp and never touches host networking.
