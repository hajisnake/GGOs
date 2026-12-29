# GepaGemaOS memory design

Mangden delegated the numbers to Cinta+Gemini ("rekomendasi kalian
saja"). Locked team decisions, implemented in `scripts/gepama-mem.sh`,
`config/zram-generator.conf`, `config/sysctl-gepama.conf`, and the
systemd units:

| Decision | Value | Reason |
|---|---|---|
| ZRAM | zstd, **75% of RAM** (~768MB on Pi 3), priority 100 | Best pressure relief per CPU cost on 1GB |
| swappiness | **80** | Tuned for zram; higher thrashes, lower wastes zram |
| Tier-2 swap | /data swapfile, staged 256MB steps→**1GB max**, only at high PSI | Emergency valve, SD wear bounded |
| Idle target | headless **<120MB**, tv/kiosk **<200MB** before media | Leaves headroom for media/browser |
| Services | only active-mode services run (gepama-profile.sh) | RAM follows the job |
| Cgroups | MemoryMax/High per service (core 64M, net 64M, power 32M, ble 48M, voice 192M, kiosk/media 256M) | One runaway cannot take the OS |
| OOM policy | protect core/power/net (OOMScoreAdjust negative), kill media/browser first (earlyoom config) | Control plane survives |
| Journal/tmpfs | volatile journal 32MB, tmpfs 48MB each | No microSD log wear |

Measured locally: gepama-core idle RSS **22,848 KB** on x86
Python 3.12. Gemini estimated Python idle 40–100MB vs Go 10–15MB;
the real number is better than feared, so v0.1 stays Python
stdlib-only (no Go toolchain on the build VM; porting is a later
option if Pi measurements disagree).

## How gepama-mem decides

Reads `/proc/meminfo` + PSI `/proc/pressure/memory` every minute
(timer) and writes `/run/gepama/mem.json`:

- PSI avg10 ≥ 50 (critical): grow tier-2 one 256MB step, even in
  vehicle mode — a live system beats SD wear.
- PSI avg10 ≥ 20 (high): grow one 256MB stage, except
  vehicle mode holds (no SD swap while driving unless critical).
- PSI avg10 ≤ 2 and RAM available > 25%: shrink tier-2 off.
- Resize cooldown 300s bounds SD writes from flapping pressure.

## Honest limits

Big swap is **not real RAM**. ZRAM's gain depends on compression
ratio (~2–3x for anonymous pages, much less for compressed media
buffers) and it burns Pi 3 CPU on every fault. Tier-2 swap on
microSD is slow (random 4K writes on consumer cards are brutal)
and wears the card; it exists so a memory spike degrades instead
of killing the control plane. If a workload needs tier-2 swap
routinely, the workload is too big for a Pi 3 B+, full stop.

Simulation: `bash scripts/gepama-mem.sh simulate` with
`GEPAMA_SIM_PSI_AVG10`, `GEPAMA_SIM_MODE`, `GEPAMA_SIM_SWAPFILE_MB`.
