// GepaGemaOS companion PWA — original work for GepaGemaOS (Gemini + Muse).
// Web Bluetooth (Chrome Android) talking the GepaGemaOS BLE protocol:
// Compact JSON <120B per write, no chunking (MTU 185-247). iOS does
// not support Web Bluetooth; a native app comes later (same protocol).
"use strict";

const SERVICE_UUID = "a0e10000-6765-7061-6d61-000000000001";
const CMD_UUID = "a0e10001-6765-7061-6d61-000000000001";
const STATUS_UUID = "a0e10002-6765-7061-6d61-000000000001";
const MAX_MESSAGE_BYTES = 120;

const $ = (id) => document.getElementById(id);
let cmdChar = null;
let demo = false;
let lastSent = null;

function log(msg) {
  const el = $("log");
  el.textContent = (new Date().toLocaleTimeString() + " " + msg + "\n" +
    el.textContent).slice(0, 4000);
}

function encodeMessage(obj) {
  const data = new TextEncoder().encode(JSON.stringify(obj));
  if (data.length > MAX_MESSAGE_BYTES) {
    throw new Error("pesan >120B; BLE hanya kontrol, pakai WiFi");
  }
  return data;
}

function decodeMessage(bytes) {
  return JSON.parse(new TextDecoder().decode(bytes));
}

const demoStatus = { m: "tv", t: 1, vol: 50, cpu: 42, tmp: 54,
                     uv: 0, ip: "192.168.4.1", mic: 1, warn: 0 };

async function send(obj) {
  lastSent = obj;
  log("→ " + JSON.stringify(obj).replace(/"pin":"[^"]*"/, '"pin":"***"'));
  if (demo) {
    const resp = demoHandle(obj);
    handleResponse(resp);
    return resp;
  }
  if (!cmdChar) { log("Belum terhubung ke perangkat."); return null; }
  await cmdChar.writeValueWithResponse(encodeMessage(obj));
  return null; // response arrives via status characteristic notify
}

function demoHandle(obj) {
  if (obj.c === "auth") return { ok: 1, auth: 1, state: demoStatus };
  if (obj.c === "status") return { ok: 1, state: demoStatus };
  if (["shutdown", "reboot"].includes(obj.c) && !obj.n) {
    return { ok: 1, need_nonce: 1, nonce: "demo1234", exp: 15 };
  }
  if (obj.c === "mode") demoStatus.m = obj.v;
  if (obj.c === "tether") demoStatus.t = obj.v ? 1 : 0;
  if (obj.c === "vol") demoStatus.vol = obj.v;
  return { ok: 1, result: { simulated: true, action: obj.c },
           state: demoStatus };
}

function kv(el, pairs) {
  el.innerHTML = pairs.map(([k, v]) =>
    `<div><span>${k}</span><b>${v === null || v === undefined ? "—" : v}</b></div>`
  ).join("");
}

function renderStatus(s) {
  if (!s) return;
  $("connState").textContent =
    `GepaGemaOS · mode ${s.m}` + (demo ? " · DEMO" : "");
  document.querySelectorAll("#modeRow button").forEach((b) =>
    b.classList.toggle("active", b.dataset.mode === s.m));
  kv($("tetherInfo"), [
    ["Tether", s.t ? "nyala" : "mati"],
    ["IP", s.ip]
  ]);
  kv($("voiceInfo"), [
    ["Mic", s.mic ? "terdeteksi" : "tidak terdeteksi"]
  ]);
  kv($("healthInfo"), [
    ["Suhu CPU", s.tmp != null ? s.tmp + " °C" : null],
    ["CPU", s.cpu != null ? s.cpu + "%" : null],
    ["Undervoltage", s.uv ? "YA — cek PSU" : "tidak"],
    ["Volume", s.vol],
    ["Peringatan", s.warn || 0]
  ]);
}

async function handleResponse(resp) {
  if (!resp) return;
  log("← " + JSON.stringify(resp).slice(0, 300));
  if (resp.state) renderStatus(resp.state);
  if (resp.need_nonce) {
    if (window.confirm("Perintah berbahaya. Yakin lanjutkan? (nonce berlaku 15 detik)")) {
      await send(Object.assign({}, lastSent, { n: resp.nonce }));
    } else {
      log("Dibatalkan pengguna.");
    }
  }
  if (resp.ok === 0) log("Error: " + resp.error);
}

async function connect() {
  if (!navigator.bluetooth) {
    log("Web Bluetooth tidak didukung browser ini. Pakai Chrome Android, " +
        "atau web UI lewat WiFi. iOS: aplikasi native menyusul.");
    return;
  }
  try {
    const device = await navigator.bluetooth.requestDevice({
      filters: [{ services: [SERVICE_UUID] }]
    });
    device.addEventListener("gattserverdisconnected", () => {
      $("connState").textContent = "Terputus";
      cmdChar = null;
    });
    const server = await device.gatt.connect();
    const service = await server.getPrimaryService(SERVICE_UUID);
    cmdChar = await service.getCharacteristic(CMD_UUID);
    const statusChar = await service.getCharacteristic(STATUS_UUID);
    await statusChar.startNotifications();
    statusChar.addEventListener("characteristicvaluechanged", (ev) => {
      const bytes = new Uint8Array(ev.target.value.buffer);
      handleResponse(decodeMessage(bytes));
    });
    demo = false;
    $("connState").textContent = "Terhubung: " + (device.name || "GepaGemaOS") +
      " — masukkan PIN lalu Masuk";
    log("BLE terhubung. Bonding/pairing ditangani Android; PIN tetap wajib.");
  } catch (err) {
    log("Gagal hubung: " + err.message);
  }
}

$("btnConnect").addEventListener("click", connect);
$("btnDemo").addEventListener("click", () => {
  demo = true;
  $("connState").textContent = "Mode demo";
  renderStatus(demoStatus);
  log("Mode demo aktif, tidak ada perangkat yang dikontrol.");
});
$("btnAuth").addEventListener("click", () =>
  send({ c: "auth", pin: $("pin").value }));
document.querySelectorAll("#modeRow button").forEach((b) =>
  b.addEventListener("click", () => send({ c: "mode", v: b.dataset.mode })));
$("btnTetherOn").addEventListener("click", () =>
  send({ c: "tether", v: 1 }));
$("btnTetherOff").addEventListener("click", () =>
  send({ c: "tether", v: 0 }));
$("btnPlay").addEventListener("click", () =>
  send({ c: "media", v: "play" }));
$("btnPause").addEventListener("click", () =>
  send({ c: "media", v: "pause" }));
$("volume").addEventListener("change", (ev) => {
  $("volVal").textContent = ev.target.value;
  send({ c: "vol", v: Number(ev.target.value) });
});
$("btnPtt").addEventListener("click", () =>
  send({ c: "ptt" }));
$("btnStatus").addEventListener("click", () => send({ c: "status" }));
$("btnOta").addEventListener("click", () => send({ c: "ota_check" }));
$("btnReboot").addEventListener("click", () => send({ c: "reboot" }));
$("btnShutdown").addEventListener("click", () => send({ c: "shutdown" }));

if ("serviceWorker" in navigator) {
  navigator.serviceWorker.register("sw.js").catch(() => {});
}
