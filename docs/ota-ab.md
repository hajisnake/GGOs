# GepaGemaOS A/B slots and OTA

Original design for GepaGemaOS (Gemini + Muse), RAUC as the update
engine ingredient.

## Layout (locked)

| Partition | Size | Type | Purpose |
|---|---|---|---|
| p1 GEPAMA_BOOT | 128MB | FAT32 | firmware, kernel, config.txt, cmdline_a/b, tryboot.txt |
| p2 GEPAMA_SYS_A | 768MB | SquashFS zstd ro | root slot A |
| p3 GEPAMA_SYS_B | 768MB | SquashFS zstd ro | root slot B |
| p4 GEPAMA_DATA | 512MB→card | ext4 noatime,commit=60 | config/state/media, expands first boot |

Root is read-only. Writable state: `/etc/gepama` bind-mounted from
`/data/config`, `/var/lib/gepama` from `/data/state`, tmpfs
`/tmp` `/run` `/var/log` (48MB each), journal volatile. Settings
and mode override (`/data/gepama/mode`) survive slot switches.

## Update flow

1. RAUC bundle (signed, `build/rauc/`) writes the **inactive**
   SquashFS slot. Running system is untouched.
2. Installer writes `tryboot.txt` pointing at the new slot's
   cmdline, sets `/data/gepama/ota-trial`, reboots once with
   `reboot "0 tryboot"` — firmware uses tryboot.txt for exactly
   one boot.
3. `gepama-healthcheck` polls core `/healthz`; on success it starts
   `gepama-healthy.target` (Requires core + network-online, Wants
   power) and `gepama-ota-commit` promotes the trial cmdline to
   `cmdline.txt` and marks the slot good.
4. If healthy is not reached within **60 seconds**,
   `gepama-rollback.timer` fires; on a trial boot it reboots
   normally and firmware returns to the previous slot. On a normal
   boot it only logs — no reboot loops.

## Honest status

Design + units + scripts exist and simulate locally. RAUC bundle
signing keys, bootloader integration details, and the whole flow
are **not yet tested on hardware**. Kernel/boot firmware files
(kernel8.img, dtb, start.elf, fixup.dat, bootcode.bin) must be
supplied from licensed sources at build time; they are not in
this repo.
