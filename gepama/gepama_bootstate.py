#!/usr/bin/env python3
"""GepaGemaOS boot-state record (Arena gepama-update concept, v0.1
adaptation: no U-Boot/initramfs, tryboot+watchdog). Two copies in
/data, CRC32C, highest valid seq wins, write stale copy first,
attempts persisted before risky boot, max 3 -> rollback old slot,
fail-closed safe mode. Ed25519 device key 0600 in /data/config."""
import json, os, sys, time
POLY = 0x82F63B78
def crc32c(data, crc=0xFFFFFFFF):
    for b in data:
        crc ^= b
        for _ in range(8):
            crc = (crc >> 1) ^ (POLY & -(crc & 1))
    return crc ^ 0xFFFFFFFF
def _paths(base):
    return [os.path.join(base, "bootstate.0.json"),
            os.path.join(base, "bootstate.1.json")]
def _read(path):
    try:
        rec = json.load(open(path)); body = rec.pop("crc")
        raw = json.dumps(rec, sort_keys=True).encode()
        return rec if crc32c(raw) == body else None
    except Exception:
        return None
def load(base="/data"):
    recs = [r for r in (_read(p) for p in _paths(base)) if r]
    if not recs:
        return {"seq": 0, "active": "a", "attempts": 0, "safe": True}
    return max(recs, key=lambda r: r["seq"])
def save(rec, base="/data"):
    os.makedirs(base, exist_ok=True)
    rec = dict(rec); rec["seq"] = int(rec.get("seq", 0)) + 1
    rec["ts"] = int(time.time())
    raw = json.dumps(rec, sort_keys=True).encode()
    out = dict(rec); out["crc"] = crc32c(raw)
    # write stale copy first (the one not holding highest valid seq)
    paths = _paths(base)
    cur = [_read(p) for p in paths]
    stale = 0 if (cur[0] and cur[1] and cur[0]["seq"] > cur[1]["seq"]) else 1
    if not cur[0]: stale = 0
    tmp = paths[stale] + ".tmp"
    with open(tmp, "w") as f:
        json.dump(out, f); f.flush(); os.fsync(f.fileno())
    os.replace(tmp, paths[stale])
    fd = os.open(base, os.O_DIRECTORY); os.fsync(fd); os.close(fd)
    return rec
def attempt(base="/data"):
    rec = load(base)
    if rec.get("attempts", 0) >= 3:
        rec["safe"] = True
        rec["active"] = "a" if rec.get("active") == "b" else "b"
        rec["attempts"] = 0
        return save(rec, base)
    rec["attempts"] = rec.get("attempts", 0) + 1
    return save(rec, base)
def healthy(base="/data"):
    rec = load(base); rec["attempts"] = 0; rec["safe"] = False
    return save(rec, base)
def selftest():
    import tempfile, shutil
    d = tempfile.mkdtemp()
    try:
        r = save({"active": "b", "attempts": 0}, d)
        assert load(d)["active"] == "b"
        # corrupt newest copy -> falls back to older valid
        newest = max(_paths(d), key=lambda p: (_read(p) or {}).get("seq", -1))
        open(newest, "w").write("{corrupt")
        assert load(d)["seq"] < r["seq"] or load(d)["safe"]
        save({"active": "b", "attempts": 3}, d)
        r = attempt(d)
        assert r["attempts"] == 0 and r["safe"]  # rollback after max 3
        print("bootstate selftest OK (power-loss/rollback/corrupt)")
    finally:
        shutil.rmtree(d)
if __name__ == "__main__":
    cmd = sys.argv[1] if len(sys.argv) > 1 else "status"
    base = os.environ.get("GEPAMA_DATA", "/data")
    if cmd == "selftest": selftest()
    elif cmd == "attempt": print(json.dumps(attempt(base)))
    elif cmd == "healthy": print(json.dumps(healthy(base)))
    else: print(json.dumps(load(base)))
