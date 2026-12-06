#!/usr/bin/env python3
"""Read a log of rtl/m1/m1_log.sv: the Pocket's "<game>.log" save file, or the simulations' dumps
(tb_m1sys with LOG=1: build/sim/m1sys/log_<tag>.bin; tb_g3d_sys +timeline: build/sim/g3d_sys/log.bin).

    python tools/m1_log.py <log file> [--frames | --stutter] [--last N] [--from F] [--to F]

--stutter: every place where the screen leaves the game's rhythm, with its cause (see stutter()).

Without --frames: a summary per stretch of frames (3D pictures, their share of the budget, late
ones, how busy the SDRAM was, how long the 3D layer waited for it). With --frames: one line a
frame with every event (times in lines of 3160 clocks after the frame's vd)."""
import struct
import sys

LINE = 3160
FRAME = 408 * LINE
QA = {0: "A-idle", 1: "A-run", 2: "A-wait", 3: "A-hand", 4: "A-rst"}
QB = {0: "B-idle", 1: "B-sort", 2: "B-cw", 3: "C0", 4: "C-edge", 5: "B-fin", 6: "RC0", 7: "RC1",
      8: "RC", 9: "C-rst"}
EV = {1: "VD", 2: "VB", 3: "FLIP", 4: "LW", 5: "LWend", 6: "PAL", 7: "PALend", 8: "QA", 9: "QB",
      10: "READY", 13: "TAKEN", 14: "MISSED", 15: "VBRST"}
VAL = {16: "frame", 17: "sd_busy", 18: "3d_wait", 19: "3d_jobs", 20: "v60_jobs", 21: "2d_jobs",
       22: "snd_jobs", 23: "tgp_jobs", 24: "iob_jobs", 25: "ps0_wait", 26: "ps1_wait",
       27: "late_rows", 28: "queue_full"}


def words(path):
    d = open(path, "rb").read()
    n = len(d) // 4
    w = struct.unpack(f"<{n}I", d[:4 * n])
    if w[0] != 0x4D314C47:
        sys.exit(f"{path}: no log (magic {w[0]:08x})")
    nxt = w[1]
    ring = list(w[16:])
    k = nxt - 16
    if not 0 <= k <= len(ring):
        sys.exit(f"{path}: bad ring index {nxt}")
    # oldest first: after the write position (if the ring went round), then from the start
    tail = [x for x in ring[k:] if x not in (0, 0xFFFFFFFF)]
    return tail + ring[:k]


def frames(ws):
    """[(frame number or None, [events (code, data, t)], {values})] split at the VD events"""
    out = []
    cur = None
    for x in ws:
        code = x >> 27
        if code == 1:
            cur = {"ev": [(1, (x >> 21) & 63, x & 0x1FFFFF)], "val": {}, "frame": None}
            out.append(cur)
        elif cur is None:
            continue
        elif code in (11, 12):
            cur["val"]["work" if code == 11 else "budget"] = x & 0xFFFFFF
            if code == 12 and "pics" in cur:
                cur["pics"][-1] = (cur["pics"][-1][0], cur["val"]["work"], x & 0xFFFFFF)
        elif code >= 16:
            v = x & 0x7FFFFFF
            cur["val"][VAL.get(code, str(code))] = v
            if code == 16:
                cur["frame"] = v
        else:
            cur["ev"].append((code, (x >> 21) & 63, x & 0x1FFFFF))
            if code == 10:
                cur.setdefault("pics", []).append((x & 0x1FFFFF, 0, 0))
    return out


def ev_text(code, data, t):
    name = EV.get(code, f"?{code}")
    ln = t / LINE
    if code == 1:
        return f"VD(odd{data >> 5 & 1} l{data >> 4 & 1} af{data >> 3 & 1} on{data >> 2 & 1})"
    if code == 3:
        return f"FLIP->l{data & 1}@{ln:.0f}"
    if code == 4:
        return f"LW(l{data & 1})@{ln:.0f}"
    if code == 5:
        return f"LWend({data * 32}+)@{ln:.0f}"
    if code == 7:
        return f"PALend({data})@{ln:.0f}"
    if code == 8:
        return f"{QA.get(data & 7, data)}{'*' if data & 32 else ''}@{ln:.0f}"
    if code == 9:
        return f"{QB.get(data & 15, data)}@{ln:.0f}"
    return f"{name}@{ln:.0f}"


def stutter(fs):
    """Every place where the picture on the screen does not follow the game's rhythm, with its cause:
    the game hands over a list at FLIP; the core shows a new 3D picture at TAKEN. Normal: as many frames
    between two TAKENs as between the two FLIPs that delivered their lists. Reported:
      GAME   the game's own rhythm broke (FLIP interval differs from the usual one) - the game was late
      MISSED a picture was not ready at its deadline (READY work/budget says by how much)
      DROPPED a list the game handed over never became a picture
      SHOWN  the screen's rhythm differs from the game's although nothing was missed
    with the frames around it, one line a frame (as --frames)."""
    idx = {f["frame"]: i for i, f in enumerate(fs)}
    flips = [f["frame"] for f in fs if any(e[0] == 3 for e in f["ev"])]
    takes = [f["frame"] for f in fs if any(e[0] == 13 for e in f["ev"])]
    misses = [f["frame"] for f in fs if any(e[0] == 14 for e in f["ev"])]
    if len(flips) < 3:
        print(f"{len(fs)} frames, only {len(flips)} list hand-overs (FLIP) - no game rhythm to compare with")
        return 0
    fi = [b - a for a, b in zip(flips, flips[1:])]
    usual = max(set(fi), key=fi.count)
    ti = [b - a for a, b in zip(takes, takes[1:])]
    print(f"frames {fs[0]['frame']}..{fs[-1]['frame']} ({len(fs)}): {len(flips)} lists handed over (usual interval "
          f"{usual} frames), {len(takes)} pictures shown, {len(misses)} missed deadlines")
    found = []
    for a, d in zip(flips, fi):
        if d != usual:
            found.append((a + d, "GAME", f"the game handed over its next list after {d} frames instead of {usual}"))
    for m in misses:
        f = fs[idx[m]]
        w = [f"{100 * w // b}%" for _, w, b in f.get("pics", []) if b]
        found.append((m, "MISSED", "picture not ready at its deadline" + (f" (work {', '.join(w)} of budget)" if w else "")))
    # a list handed over that never became a picture (after the first 4 frames, which fill the pipeline)
    first, last = fs[0]["frame"], fs[-1]["frame"]
    for a in flips:
        if a >= first + 4 and a + 4 <= last and not any(a < t <= a + 4 for t in takes):
            found.append((a, "DROPPED", f"the list handed over at frame {a} never became a picture (none shown within 4 frames)"))
    gs = set(x[0] for x in found)
    for a, d in zip(takes, ti):
        if d != usual and not any(abs(a + d - g) <= 2 for g in gs):
            found.append((a + d, "SHOWN", f"new picture after {d} frames instead of {usual}, nothing missed"))
    found.sort()
    kinds = {k: sum(1 for x in found if x[1] == k) for k in ("GAME", "MISSED", "DROPPED", "SHOWN")}
    print(f"STUTTERS: {len(found)} (game late {kinds['GAME']}, picture missed {kinds['MISSED']}, list never shown "
          f"{kinds['DROPPED']}, shown out of rhythm {kinds['SHOWN']})")
    for fr, kind, why in found[:40]:
        print(f"\n== frame {fr}: {kind} - {why}")
        for f in fs[max(0, idx.get(fr, 0) - 3):idx.get(fr, 0) + 2]:
            v = f["val"]
            pics = " ".join(f"READY {100 * w // b if b else 0}%" for _, w, b in f.get("pics", []))
            evs = " ".join(ev_text(*e) for e in f["ev"] if e[0] != 10)
            print(f"   {f['frame']:6d} sd {100 * v.get('sd_busy', 0) / FRAME:3.0f}% | {evs} {pics}")
    if len(found) > 40:
        print(f"\n... {len(found) - 40} more")
    return 0


def main():
    args = sys.argv[1:]
    if not args:
        print(__doc__)
        return 1
    path = args[0]
    fs = frames(words(path))
    lo = int(args[args.index("--from") + 1]) if "--from" in args else None
    hi = int(args[args.index("--to") + 1]) if "--to" in args else None
    if "--last" in args:
        fs = fs[-int(args[args.index("--last") + 1]):]
    fs = [f for f in fs if f["frame"] is not None and (lo is None or f["frame"] >= lo) and (hi is None or f["frame"] <= hi)]
    if not fs:
        print("no frames")
        return 1
    if "--stutter" in args:
        return stutter(fs)
    if "--frames" in args:
        for f in fs:
            v = f["val"]
            pics = " ".join(f"READY {100 * w // b if b else 0}%({w / FRAME:.2f}/{b / FRAME:.2f}fr)" for _, w, b in f.get("pics", []))
            evs = " ".join(ev_text(*e) for e in f["ev"] if e[0] != 10)
            print(f"{f['frame']:6d} sd {100 * v.get('sd_busy', 0) / FRAME:3.0f}% 3dwait "
                  f"{v.get('3d_wait', 0) / max(1, v.get('3d_jobs', 0)):5.1f}/job ({v.get('3d_jobs', 0)} jobs) "
                  f"v60 {v.get('v60_jobs', 0)} late {v.get('late_rows', 0)} | {evs} {pics}")
        return 0
    # summary in stretches of 60 frames
    print(f"{path}: frames {fs[0]['frame']}..{fs[-1]['frame']} ({len(fs)})")
    for i in range(0, len(fs), 60):
        part = fs[i:i + 60]
        pics = [(w, b) for f in part for _, w, b in f.get("pics", []) if b]
        pct = [100 * w / b for w, b in pics]
        miss = sum(1 for f in part for e in f["ev"] if e[0] == 14)
        took = sum(1 for f in part for e in f["ev"] if e[0] == 13)
        rst = sum(1 for f in part for e in f["ev"] if e[0] == 8 and (e[1] & 7) == 4)
        vbr = sum(1 for f in part for e in f["ev"] if e[0] == 15)
        sd = sum(f["val"].get("sd_busy", 0) for f in part) / (len(part) * FRAME)
        jobs = sum(f["val"].get("3d_jobs", 0) for f in part)
        wait = sum(f["val"].get("3d_wait", 0) for f in part)
        v60 = sum(f["val"].get("v60_jobs", 0) for f in part) / len(part)
        late = sum(f["val"].get("late_rows", 0) for f in part)
        print(f"  frames {part[0]['frame']:6d}..{part[-1]['frame']:6d}: pictures {len(pics):3d}, budget "
              f"{min(pct) if pct else 0:4.0f}..{max(pct) if pct else 0:4.0f}% (avg {sum(pct) / len(pct) if pct else 0:4.0f}), "
              f"taken {took}, missed {miss}, A restarts {rst}, vb restarts {vbr}, late rows {late} | SDRAM busy "
              f"{100 * sd:3.0f}%, 3D jobs {jobs / len(part):6.0f}/frame waiting {wait / max(1, jobs):5.1f} clocks each, "
              f"V60 jobs {v60:7.0f}/frame")
    return 0


if __name__ == "__main__":
    sys.exit(main())
