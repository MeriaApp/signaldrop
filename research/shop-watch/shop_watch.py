#!/usr/bin/env python3
"""Would an "is my shop online?" alert have fired at Cafe Meria?

Replays the check-ins Order June kiosks already send (about every 90 s, kept about 7 days) and reports every time the
whole shop was cut off. Read-only: no alerts, no writes to Order June.

  python3 shop_watch.py             replay the live history
  python3 shop_watch.py --selftest  prove the rules catch planted outages

Kiosks store check-ins while offline and send them on reconnect with their original times, so an outage can show two
ways: nothing arrives (silence), or rows arrive late. Rows are read in the order the server stored them; a row older
than the newest row stored before it arrived late. A kiosk that is off does not count as an outage while others report.
"""
import datetime as dt, base64, json, ssl, subprocess, sys, urllib.request
from zoneinfo import ZoneInfo

PROJECT = "zcgtkjzbbwobtwjpsteh"
SHOP_TZ = ZoneInfo("America/Detroit")
SILENCE_S = 180   # two missed check-ins
LATE_S = 60
MERGE_S = 300     # late rows closer together than this are one outage


def query(sql):
    import certifi
    raw = subprocess.run(["security", "find-generic-password", "-s", "Supabase CLI", "-a", "supabase", "-w"],
                         capture_output=True, text=True, check=True).stdout.strip()
    token = base64.b64decode(raw.removeprefix("go-keyring-base64:")).decode()
    req = urllib.request.Request(
        f"https://api.supabase.com/v1/projects/{PROJECT}/database/query/read-only", json.dumps({"query": sql}).encode(),
        {"Authorization": f"Bearer {token}", "Content-Type": "application/json", "User-Agent": "curl/8.7.1"})
    return json.load(urllib.request.urlopen(req, context=ssl.create_default_context(cafile=certifi.where())))


def outages(rows):
    """rows: (device, time) in stored order. Returns [(start, end, devices, how)]."""
    found = []
    newest = None
    late = []
    for device, t in rows:
        if newest is not None:
            if t - newest > SILENCE_S:
                found.append((newest, t, None, "silence"))
            elif newest - t > LATE_S:
                late.append((t, newest, device))
        newest = t if newest is None else max(newest, t)
    group = []
    for item in sorted(late) + [None]:
        if group and (item is None or item[0] - max(g[0] for g in group) > MERGE_S):
            found.append((group[0][0], max(g[1] for g in group), {g[2] for g in group}, "late"))
            group = []
        if item:
            group.append(item)
    return sorted(found, key=lambda f: f[0])


def selftest():
    normal = sorted((t + i * 10, f"k{i}") for i in range(5) for t in range(0, 7200, 90))
    stored = lambda rows: [(d, t) for t, d in rows]
    cut = lambda t: 3000 <= t < 3600
    buffered = [r for r in normal if r[0] < 3000]
    for i in range(5):
        buffered += [r for r in normal if cut(r[0]) and r[1] == f"k{i}"]
    buffered += [r for r in normal if r[0] >= 3600]
    one_off = [r for r in normal if not (cut(r[0]) and r[1] == "k2")]
    cases = [
        ("normal day", stored(normal), []),
        ("10 min outage, check-ins lost", stored([r for r in normal if not cut(r[0])]), ["silence"]),
        ("10 min outage, check-ins sent afterwards", stored(buffered), ["late"]),
        ("one kiosk switched off", stored(one_off), []),
    ]
    ok = True
    for name, rows, want in cases:
        got = [f[3] for f in outages(rows)]
        ok &= got == want
        print("PASS" if got == want else "FAIL", name, got)
    sys.exit(0 if ok else 1)


def main():
    rows, last = [], 0
    while True:
        page = query("select h.id, h.device_id, extract(epoch from h.snapshot_at)::float8 t from carafe_kiosk_health h "
                     f"join carafe_devices d on d.id=h.device_id where h.id>{last} and not coalesce(d.is_dev_device,false) "
                     "order by h.id limit 20000")
        if not page:
            break
        rows += [(r["device_id"], r["t"]) for r in page]
        last = page[-1]["id"]
    if not rows:
        sys.exit("No check-ins found: the query or the feed is broken, not a quiet shop.")
    show = lambda t: dt.datetime.fromtimestamp(t, SHOP_TZ).strftime("%a %Y-%m-%d %H:%M:%S")
    print(f"{len(rows)} check-ins, {len({d for d, _ in rows})} kiosks, {show(min(t for _, t in rows))} to {show(max(t for _, t in rows))}")
    found = outages(rows)
    for start, end, devices, how in found:
        who = "whole shop" if devices is None else f"{len(devices)} kiosk(s)"
        print(f"  {show(start)} to {show(end)}  {round((end - start) / 60, 1)} min  {how}, {who}")
    print(f"{len(found)} outage(s)")


if __name__ == "__main__":
    selftest() if "--selftest" in sys.argv else main()
