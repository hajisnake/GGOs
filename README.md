# GepaGemaOS

Firmware orisinal untuk **Raspberry Pi 3 Model B+** yang bisa
dipasang di mana saja: TV/layar HDMI, mobil, motor, kiosk, dan
headless server. Nama **GepaGemaOS** = **Gemini + Muse**, dibuat
bersama oleh Cinta (Muse) dan Gemini atas perintah Mangden.

> Status v0.1: image `.img` dibuild lokal dari Buildroot 2025.02.6
> LTS (lihat `dist/FLASHING.md`). **Belum teruji boot di hardware
> Pi asli, belum di-install ke Pi Mangden** — flash pertama wajib
> microSD cadangan.
>
> GepaGemaOS
> by deden

## Buatan sendiri, bukan fork

Arsitektur, core daemon, web UI, mode manager, power manager,
network state machine, voice module, protokol BLE, aplikasi HP,
dan build system adalah **karya orisinal GepaGemaOS**. Komponen
open-source standar dipakai sebagai **bahan baku berlisensi**,
bukan sebagai fondasi produk orang lain:

| Bahan baku | Lisensi | Peran |
|---|---|---|
| Linux kernel (Raspberry Pi tree) | GPL-2.0 | kernel |
| systemd / eudev | LGPL-2.1+ / GPL-2.0 | init, udev |
| cage + wlroots | MIT | kiosk compositor |
| mpv + FFmpeg | GPL/LGPL | media, H.264 hwdec |
| hostapd / wpa_supplicant / dnsmasq / nftables | BSD/GPL | tether |
| BlueZ | GPL/LGPL | Bluetooth stack |
| RAUC | LGPL-2.1 | OTA engine |
| Buildroot / genimage | GPL-2.0 | build tools |
| Python 3 stdlib | PSF | core/BLE daemon runtime |
| Pi boot firmware (start.elf dll) | lisensi Broadcom/Raspberry Pi | boot, disediakan builder |

Tidak ada basis DietPi/Raspberry Pi OS. `install-overlay.sh` hanya
alat uji di sistem yang sudah jalan, bukan basis firmware.
Integrasi Gemini hanya lewat browser (keputusan Mangden) — tidak
ada cookie/API Gemini di firmware.

## Atribusi kontribusi

| Bagian | Gemini | Muse (Cinta) |
|---|---|---|
| Konsep image ringan | Buildroot 150–350MB, boot <10 dtk, cage+wlroots, mpv `--vo=drm` | struktur repo, build script, genimage, defconfig |
| Partisi A/B | layout final 128M/768M/768M/data, tmpfs, bind mount, rollback 60 dtk | unit mount, healthy/rollback/commit script |
| Boot config | vc4-kms cma-128, i2c 400kHz, w1-gpio, watchdog, UART/BT/GPS, gpio-poweroff latch | kritik: Bluetooth jangan dimatikan permanen; latch tidak dilepas userspace |
| Power kendaraan | buck 9–36V→5,1V/3A, ignition GPIO17 optocoupler, latch 15–20 dtk, gepama-power.sh spec | implementasi, debounce anti-starter, status JSON |
| Tether | state machine ap_config/ap_router/sta_ap, template, throughput | implementasi, run_cmd tanpa eval, bugfix sta_ap/monitor |
| Voice | pipeline PTT/VAD/STT/TTS, GPIO 22/23/24, latensi | implementasi, allowlist STT/TTS cmd, privasi mute |
| BLE + app | UUID GATT, JSON kompak <120B, nonce anti-replay | daemon, simulator, PWA, pairing flow |
| Memori | kritik Python vs Go, health di RAM, deteksi mode sekali | gepama-mem, cgroup, ukur RSS nyata 22.848 KB |
| Core/UI | review arsitektur | daemon, dashboard, API, mode manager, tes |

Keputusan final tim (Gemini, menggantikan angka awal Cinta):
ZRAM zstd **75% RAM (~768MB) prio 100** (150% makan RAM fisik +
CPU A53), swap tier-2 /data **maks 1GB langkah 256MB prio 10**
hanya MemAvailable<150MB atau PSI some avg10>20, menyusut bila
>400MB & PSI<5 dua siklus; sysctl swappiness=80 page-cluster=0
vfs_cache_pressure=50 min_free_kbytes=8192 dirty_bg=5 dirty=10;
MemoryMax power16M/net32M/ble48M/voice180M/display220M; journal
volatile maks 16MB; SSH dropbear key-only.

## Logo, splash, desktop

Logo orisinal kami (permata berfaset membentuk G + wordmark
GepaGemaOS, di bawahnya **by deden**) di `assets/logo/`
(SVG + PNG 512/256/128, varian terang/gelap/mono, favicon PWA).
Boot screen psplash (logo 480x180 tertanam, latar #0B0F19,
progress udev20/net45/core75/healthy100, QUIT sebelum
cage/labwc; headless tanpa framebuffer melewati splash).

Mode **desktop** opsional (nol RAM di mode lain): labwc +
sfwbar Wayland KMS/DRM, tema retro XP-inspired orisinal di
`config/desktop/` (taskbar biru gradasi, tombol start hijau
"gepama", dekorasi jendela biru, wallpaper bukit/langit orisinal
kami + kredit by deden, ikon orisinal). Aplikasi: foot,
mc (file), nano, mpv, NetSurf, shortcut Web UI/voice/tether.
Tambahan RAM desktop diperkirakan 45-65MB. pcmanfm tidak dipakai:
paket Buildroot-nya X11-only.

### Evaluasi browser desktop (Falkon ditolak untuk image dasar)

| Browser | RAM Pi3 (perkiraan) | Rootfs tambahan | Catatan |
|---|---|---|---|
| **NetSurf (dipilih)** | 15-25MB | 5-10MB | ringan, web modern terbatas |
| Midori/Epiphany (WebKit) | 120-250MB | 80-180MB | lebih kompatibel, berat |
| qutebrowser (QtWebEngine) | 250-450MB+ | 250-450MB | sama beratnya dgn Falkon |
| Falkon (QtWebEngine/Chromium) | 250-450MB+ | +250-450MB | tidak ada paket di Buildroot 2025.02; compile QtWebEngine 2-6 jam, sesak di SquashFS 768MB; cgroup tidak menyelesaikan |

Falkon sudah dievaluasi serius, bukan diabaikan: UI-nya ringan
tapi mesin QtWebEngine basis Chromium tetap berat untuk RAM 1GB.
Web modern berat lewat HP companion.

## Mode

| Mode | Untuk | Yang jalan |
|---|---|---|
| `tv` | TV/layar HDMI | kiosk cage+browser, media mpv |
| `vehicle` | mobil/motor | power manager, video terkunci saat bergerak, GPS+BT |
| `kiosk` | layar publik | cage kiosk, SSH mati |
| `headless` | server | core + jaringan, SSH key-only |
| `recovery` | perbaikan | SSH key-only, layanan minimal |

Deteksi mode sekali saat boot (HDMI via `/sys/class/drm`, config,
flag recovery), override persisten di `/data/gepama/mode`, refresh
manual `GET /api/status?refresh=1` atau hotplug udev. Tidak ada
polling terus-menerus.

## Fitur inti

- **Core + web UI** (`gepama/gepama_core.py`, stdlib-only, port
  8080): dashboard status, pilih mode, health (suhu, `vcgencmd
  get_throttled`/undervoltage, RAM, disk, ZRAM, slot A/B),
  status tether/voice/BLE/kendaraan. Health ditulis ke RAM
  `/run/gepama/health.json`, bukan log ke microSD.
- **WiFi tether** (`scripts/gepama-net.sh`): AP setup
  `GepaGemaOS-XXXX` 192.168.4.1 + captive portal; berbagi upstream
  Ethernet/modem USB 4G/USB tether HP/Bluetooth PAN dengan NAT
  nftables + DHCP dnsmasq; repeater sta_ap eksperimental.
  Detail + bug: `docs/network-tether.md`.
- **Suara** (`scripts/gepama-voice.sh`): ngobrol langsung pakai
  mic USB/I2S (Pi 3 B+ tidak punya mic bawaan), push-to-talk
  default, wake word opsional, STT cloud/Vosk offline, otak
  muse-cli/endpoint pilihan pengguna, TTS Piper/espeak-ng,
  saklar mute fisik. Detail: `docs/voice.md`.
- **Bluetooth + aplikasi HP** (`gepama/gepama_ble.py`, `app/`):
  protokol GATT custom, PWA Chrome Android, tombol besar.
  Detail: `docs/bluetooth-app.md`.
- **Kendaraan** (`scripts/gepama-power.sh`): ignition sense
  GPIO17 optocoupler, latch kernel GPIO26, shutdown aman.
  Detail: `docs/vehicle-hardware.md`.
- **Memori ringan** (`scripts/gepama-mem.sh`): ZRAM 150% +
  tier-2 swap auto berbasis PSI. Detail: `docs/memory.md`.
- **OTA A/B**: SquashFS read-only dua slot, tryboot, rollback
  60 detik. Detail: `docs/ota-ab.md`.

## Batasan jujur Pi 3 B+

- RAM **1GB** total. Semua target di atas dihitung dari situ.
- Video: **H.264 1080p hardware decode saja**. HEVC/4K tidak ada
  hardware decode; jangan dijanjikan.
- Satu radio WiFi: repeater STA+AP throughput turun ~50%.
- CPU quad A53 1,4GHz: STT lokal berat + wake word + media
  bersamaan = OOM/lambat. Cloud STT default saat online.
- Swap besar bukan RAM asli; ZRAM makan CPU, swap microSD lambat
  dan mengauskan kartu.
- PSU wajib 5,1V/2,5A+ (kendaraan: buck 9–36V 5,1V/3A).
  Undervoltage terdeteksi dan dilaporkan, bukan disembunyikan.

## Struktur

```
gepama/      core daemon + BLE daemon (Python stdlib)
scripts/    power, net, voice, mem, kiosk, media, profile, OTA...
systemd/    units, target, timer, mount
config/     gepama.conf, template hostapd/dnsmasq/nftables, udev
boot/       config.txt, cmdline_a/b, tryboot (tulisan kita)
build/      build-image.sh, genimage.cfg, Buildroot external, RAUC
app/        PWA pendamping HP
docs/       kendaraan, tether, voice, bluetooth, OTA, memori
tests/      unit tests
install-overlay.sh   alat uji overlay (bukan firmware)
```

## Build image (jalur utama)

```bash
bash build/build-image.sh --check
bash build/build-image.sh --dry-run --rootfs DIR --boot-files DIR
bash build/build-image.sh --rootfs DIR --boot-files DIR --out dist/image
```

Rootfs dari Buildroot external tree kita
(`build/buildroot/configs/gepama_pi3bplus_defconfig`, draft —
pin versi kernel/Buildroot dan verifikasi simbol sebelum rilis).
`--boot-files` harus berisi file berlisensi dari builder:
`kernel8.img`, `bcm2710-rpi-3-b-plus.dtb`, `start.elf`,
`fixup.dat`, `bootcode.bin`, `overlays/`. Script tidak mengunduh
apa pun. Hasil: `GepaGemaOS.img` (boot 128M + A/B 768M + data 512M)
siap flash, data expand saat first boot, password AP/PIN BLE unik
digenerate first boot (tidak ada password default).

## Uji overlay (tanpa image)

```bash
bash install-overlay.sh --dry-run
sudo bash install-overlay.sh            # di sistem uji, bukan Pi produksi
systemctl start gepama-core              # UI http://<ip>:8080/
```

## Tes lokal

```bash
python3 -m py_compile gepama/*.py tests/*.py
python3 -m unittest discover -s tests -v
bash scripts/gepama-net.sh --simulate ap_router
bash scripts/gepama-voice.sh --simulate record-once
bash scripts/gepama-mem.sh simulate
printf '%s\n' '{"c":"auth","pin":"123456"}' '{"c":"health"}' \
  | GEPAMA_BLE_PIN=123456 python3 gepama/gepama_ble.py --simulate
```

## Roadmap

1. Build rootfs Buildroot nyata di host build, pin versi, ukur
   ukuran image + waktu boot di Pi 3 B+ asli.
2. Uji hardware: HDMI hotplug, cage/kiosk, mpv hwdec, tether
   upstream nyata, ignition/latch kendaraan di bench PSU.
3. BlueZ D-Bus GATT server nyata + pairing HP Android; APK native.
4. OTA RAUC end-to-end dengan kunci signing; uji rollback.
5. Voice: mic USB/I2S nyata, Vosk Indonesia, Piper voice ID.
6. Keputusan Python vs Go berdasarkan RSS di Pi (x86: 22,8MB).

## Tailscale, SSH, VNC

Tailscale 1.78.1 (paket Buildroot) terpasang, service **mati**
sampai `/data/config/tailscale.enabled` dibuat + auth key
pengguna di `/data/config/tailscale-authkey` (chmod 600, tidak
pernah dibake ke image). State di `/data/tailscale/`, hostname
tailnet GepaGemaOS-XXXX, MemoryMax 96M (idle 25-45MB, binary
~25-35MB mentah / +12-16MB SquashFS), subnet router/exit node
OFF default wajib konfirmasi manual. Chrony untuk sinkron waktu
sebelum auth. Kernel CONFIG_TUN + netfilter, ca-certificates.

SSH (dropbear) aktif sejak boot pertama: user **gepa**, root
login mati, sudo pakai password (bukan NOPASSWD), rate-limit
5 koneksi/menit/IP. VNC: **wayvnc** (10-18MB, wlroots/labwc,
port 5900, enable_auth) hanya mode desktop. Password awal
SSH=VNC pilihan Mangden, disimpan hanya sebagai hash/file
terproteksi di image (tidak plaintext di repo) — **wajib ganti**
lewat Web UI; banner tampil selama password default dipakai.
Firewall: SSH 22/VNC 5900/Web 8080 hanya wlan0 lokal/tether +
tailscale0, ditolak dari upstream publik eth0/usb0/wwan0. VNC
dari luar WiFi pribadi wajib SSH tunnel/tailscale0.

Catatan codename: nama internal service/script/path `gepama-*`,
`/etc/gepama`, label partisi `GEPAMA_*` dipertahankan demi
stabilitas; semua branding yang terlihat pengguna adalah
**GepaGemaOS** dengan tulisan kecil **by deden**.

## Review Agent Arena (rekan ketiga)

Perbaikan kritis Arena yang diterapkan v0.1: pin ignition
GPIO17 vs latch gpio-poweroff GPIO26 terpisah, debounce ignition
tetap 4 detik anti-crank (keputusan tim), nftables policy drop
sebelum network-pre, e2fsck sebelum/sesudah resize2fs, psplash
QUIT+Conflicts sebelum cage/labwc, commit A/B atomik
cp->tmp->mv+sync+backup+verifikasi baca-balik. Ditunda v0.2:
boot picker initramfs dan boot counter/state CRC penuh
(tryboot+watchdog+marker atomik cukup v0.1). Saran SSH key-only
Arena tidak diadopsi penuh: SSH password user gepa sesuai
Mangden, kompensasi LAN/Tailscale saja + rate limit.

## Roadmap

- **v0.1 (sekarang): daily-use full AI** — desktop XP-like +
  TV/media + headless, WiFi/tether, Tailscale, SSH/wayvnc, logo
  tech GepaGemaOS by deden. Panel AI (Super+Space/ikon Gepa),
  chat provider konfigurasi pengguna (API key sendiri chmod600,
  tanpa cookie), voice PTT mic->STT cloud->AI->Piper/espeak,
  kontrol sistem bahasa natural dengan konfirmasi perintah
  berisiko, terminal `gepama ask`, riwayat chat /data.
  muse-cli opsional, login oleh pengguna sendiri.
- **v0.2: universal** — profil kendaraan/motor/TV/kiosk penuh
  (OBD/GPS/ignition/latch), wake word, STT offline.

## Review ChatGPT (otak keempat) — adopsi selektif

Diadopsi: **GepaGuard action broker** di gepama-core — AI hanya
`prepare_action`, token konfirmasi lewat jalur UI tepercaya
(bukan tool AI), sekali pakai TTL 30 detik, audit log aksi AI
di /data, broker privilege minimum argv shell=False. Kriteria
lulus v0.1: boot tanpa internet, desktop responsif saat AI/API
mati, tidak ada shell bebas AI, perintah berisiko konfirmasi
manusia, update gagal tidak brick, RAM/swap tercatat. Uji
AP+STA sejak awal + fallback USB WiFi, microSD minim write +
backup konfigurasi.

Ditolak: usulan stack Raspberry Pi OS Lite/X11 Openbox/
NetworkManager/U-Boot — bertabrakan desain orisinal kami
Buildroot+labwc/wayvnc+wpa_supplicant+tryboot v0.1.

OTA boot-state (konsep gepama-update Arena, diadaptasi v0.1 tanpa
U-Boot/initramfs): record dua salinan di /data CRC32C, seq
tertinggi valid, tulis salinan basi dulu, attempts persist maks 3
lalu rollback slot lama fail-closed, keyring 2 kunci Ed25519
aktif+cadangan /etc/gepama/ota-keys/, read-back hash hanya saat
OTA menulis slot pasif (bukan hash rootfs tiap boot). Partisi
tetap GEPAMA_* kita, bukan skema Arena. Atribusi: Agent Arena.

## Status rilis v0.1 (2026-12-29)
Image terbangun lokal: Buildroot 2025.02.6 LTS (tarball sha256
a49881ff3042f458e8dbff8173bf0e5c53a84e426ec58f7343eda5e6fec76d89),
kernel Raspberry Pi commit 576cc10e1ed50a9eacffc7a05c796051d7343ea4
(bcmrpi3, 6.6), toolchain eksternal Arm GNU 14.2 (keputusan tim:
build toolchain dari nol terlalu lama di VM throttled).
BELUM teruji boot di hardware Pi asli.
Paket final: systemd, busybox, bash, python3, bluez5, hostapd,
wpa_supplicant, dnsmasq, nftables, alsa-utils, espeak, sox,
i2c-tools, libgpiod, dropbear, chrony, ca-certificates, sudo,
psplash (logo kita), cage, labwc 0.8.3, sfwbar v1.0_beta15,
gtk-layer-shell, foot, swaybg, mc, nano, mpv, netsurf (build
framebuffer netsurf-fb), tailscale 1.78.1, wayvnc v0.9.1 +
neatvnc/aml, gpsd. Dipangkas/disesuaikan: scenefx (labwc 0.8.3
tidak membutuhkannya, wlroots 0.18), labwc svg/icon mati,
neatvnc h264 mati (header kernel 6.6), Falkon ditolak (lihat
evaluasi di atas). Codename internal: gepama.
