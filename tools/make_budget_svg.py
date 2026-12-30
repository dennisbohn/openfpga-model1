#!/usr/bin/env python3
"""Draw docs/resources.svg: what the core takes of the Pocket's FPGA, and what is still to come.

    tools/make_budget_svg.py [fit.rpt] [out.svg]

The built numbers come from the fitter report of the last Quartus build
(core/src/fpga/output_files/ap_core.fit.rpt, table "Fitter Resource Utilization by Entity").
The parts that are not built yet are estimates, listed in PLANNED below with where each
number comes from; a part drops out of the estimates as soon as the build contains it.
tools/build_pocket.sh runs this after every build.
"""
import datetime
import os
import re
import sys
from xml.sax.saxutils import escape

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
CAPACITY = {"alm": 18480, "m10k": 308, "dsp": 66}
RESOURCES = [("alm", "Logic", "18,480 ALMs"), ("m10k", "Block RAM", "308 M10K"), ("dsp", "DSP blocks", "66")]

# categorical slots 1-7 of the dataviz reference palette, in its fixed order (validated light and dark)
GROUPS = [
    ("frame", "Pocket frame, SDRAM", "#2a78d6", "#3987e5"),
    ("cpu", "V60 (microprogrammed)", "#eb6834", "#d95926"),
    ("io", "Bus, I/O board", "#1baf7a", "#199e70"),
    ("v2d", "2D layer", "#eda100", "#c98500"),
    ("tgp", "TGP", "#e87ba4", "#d55181"),
    ("snd", "Sound board", "#008300", "#0ca30c"),
    ("v3d", "3D layer", "#6250d6", "#9085e9"),
]

TOP = "|apf_top"
M1 = "|apf_top|core_top:ic|m1_pocket:m1"
SYS = M1 + "|m1_sys:sys"

# name, group, hierarchy nodes (a trailing * takes every node that starts so); missing nodes count 0
MEASURED = [
    ("V60", "cpu", [SYS + "|v60u:cpu"]),
    ("I/O board (Z80, firmware)", "io", [SYS + "|m1_ioz80_u:ioboard", SYS + "|m1_ioz80:ioboard", SYS + "|m1_ram:dpram"]),
    ("2D layer with tile RAM, palette", "v2d", [SYS + "|m1_video:video", SYS + "|m1_ram:lane*", SYS + "|m1_ram:tlq"]),
    ("TGP (MB86233)", "tgp", [SYS + "|m1_tgp:tgp"]),
    ("TGP registers, RAM, FIFOs", "tgp", [SYS + "|m1_copro_if:copro", SYS + "|m1_copro_ifx:copro"]),
    ("Sound board (68000, YM3438, 2 MultiPCM in one)", "snd", [SYS + "|m2_sound_board_m68u:snd.sound",
                                                                 SYS + "|m2_sound_board_pair:sound", SYS + "|m1_sound_usart:usart",
                                                                 SYS + "|m1_sndrom:sndrom.rom", SYS + "|m1_resamp:resamp"]),
    ("Music board (Star Wars: Z80 part, MPEG decoder)", "snd", [SYS + "|m1_dsb:music.dsb", SYS + "|m1_dsb:dsb"]),
    ("SDRAM controller", "frame", [M1 + "|sdram:ram"]),
    ("3D layer: walker, engines, sort, edges, row fill", "v3d", [SYS + "|g3d_top:g3d.chain"]),
    ("3D memory arbiter", "v3d", [SYS + "|g3d_mem:g3d.arb"]),
    # (the core's own ROM loader, m1_boot, went on 2026-11-28: a game comes as its memory image)
    ("Input rules (menu help, camera key), EEPROM fix", "frame", [M1 + "|m1_inlayer:inlayer", M1 + "|m1_stats:stats",
                                                                  M1 + "|m1_eefix:eefix"]),
    ("PSRAM controllers, ROM copy, image unpacking", "frame", [M1 + "|psram_burst:psram0", M1 + "|psram_burst:psram1",
                                              M1 + "|psram_copy:rom_copy", M1 + "|m1_image:image"]),
]
SYS_REST = ("Bus, interrupts, memory arbiter", "io")
FRAME_REST = ("Analogue frame (bridge, PLLs, video out)", "frame")

# what is not built yet: name, group, (ALMs, M10K, DSP), where the number comes from,
# and the hierarchy node whose presence in the build ends the estimate
PLANNED = [
    # (nothing at present; the music board was the last estimate and is built - MEASURED above)
]

TIMING_LIMIT = 0.80         # logic utilisation above which timing closure gets hard
WIDTH = 1120
X0, PW = 320, 620
GAP = 2
RADIUS = 4


def read_report(path):
    """{hierarchy name: (ALMs needed, M10K, DSP)} from the fitter's entity table."""
    nodes = {}
    inside = False
    with open(path, encoding="utf-8", errors="replace") as fh:
        for line in fh:
            if line.startswith("; Fitter Resource Utilization by Entity"):
                inside = True
                continue
            if not inside:
                continue
            if line.startswith(";") and "Compilation Hierarchy Node" not in line:
                f = [s.strip() for s in line.split(";")]
                if len(f) < 16:
                    if nodes:
                        break
                    continue
                alm = float(re.match(r"-?[\d.]+", f[2]).group())
                nodes[f[15]] = (alm, int(f[11]), int(f[12]))
            elif nodes and not line.startswith(("+", ";")):
                break
    if TOP not in nodes:
        sys.exit(f"{path}: no entity table")
    return nodes


def measure(nodes, names):
    total = [0.0, 0, 0]
    for name in names:
        if name.endswith("*"):
            hits = [v for k, v in nodes.items() if k.startswith(name[:-1]) and "|" not in k[len(name) - 1:]]
        else:
            hits = [nodes[name]] if name in nodes else []
        for v in hits:
            for i in range(3):
                total[i] += v[i]
    return total


def components(nodes):
    """[(name, group, ALMs, M10K, DSP)] of the build, summing to the whole design"""
    out = []
    in_sys = [0.0, 0, 0]
    in_m1 = [0.0, 0, 0]
    for name, group, names in MEASURED:
        t = measure(nodes, names)
        if t == [0.0, 0, 0]:
            continue
        out.append([name, group] + t)
        acc = in_sys if names[0].startswith(SYS + "|") else in_m1
        for i in range(3):
            acc[i] += t[i]
    s, m, top = nodes[SYS], nodes[M1], nodes[TOP]
    out.append([SYS_REST[0], SYS_REST[1]] + [s[i] - in_sys[i] for i in range(3)])
    out.append([FRAME_REST[0], FRAME_REST[1]] + [top[i] - s[i] - in_m1[i] for i in range(3)])
    return [(n, g, round(a), int(b), int(c)) for n, g, a, b, c in out]


def fmt(n):
    return f"{n:,}"


def pct(value, cap):
    return round(100 * value / cap)


class Svg:
    def __init__(self):
        self.parts = []

    def add(self, s):
        self.parts.append(s)

    def text(self, x, y, s, cls, anchor=None):
        a = f' text-anchor="{anchor}"' if anchor else ""
        self.add(f'<text x="{x:.1f}" y="{y:.1f}" class="{cls}"{a}>{escape(s)}</text>')

    def bar(self, x, y, w, h, cls, title, rounded):
        if w <= 0.5:
            return
        t = f"<title>{escape(title)}</title>"
        if not rounded or w < RADIUS * 2:
            self.add(f'<rect x="{x:.1f}" y="{y:.1f}" width="{w:.1f}" height="{h}" class="{cls}">{t}</rect>')
            return
        r = RADIUS
        d = (f"M{x:.1f},{y:.1f} H{x + w - r:.1f} A{r},{r} 0 0 1 {x + w:.1f},{y + r:.1f} "
             f"V{y + h - r:.1f} A{r},{r} 0 0 1 {x + w - r:.1f},{y + h:.1f} H{x:.1f} Z")
        self.add(f'<path d="{d}" class="{cls}">{t}</path>')


def stacked(svg, y, h, values, cap, row_label):
    """values = [(group, value, planned)] in drawing order; returns the end x"""
    x = X0
    shown = [v for v in values if v[1] > 0]
    for i, (g, v, planned) in enumerate(shown):
        w = PW * v / cap
        last = i == len(shown) - 1
        name = next(label for key, label, _, _ in GROUPS if key == g)
        kind = " (estimate)" if planned else ""
        svg.bar(x, y, w if last else w - GAP, h, f"p-{g}" if planned else f"f-{g}",
                f"{name}{kind}: {fmt(v)} ({pct(v, cap)} %) · {row_label}", last)
        x += w
    return x


def main():
    report = sys.argv[1] if len(sys.argv) > 1 else os.path.join(ROOT, "core/src/fpga/output_files/ap_core.fit.rpt")
    out = sys.argv[2] if len(sys.argv) > 2 else os.path.join(ROOT, "docs/resources.svg")
    nodes = read_report(report)
    comps = components(nodes)
    planned = [p for p in PLANNED if p[4] not in nodes]
    idx = {"alm": 2, "m10k": 3, "dsp": 4}
    stamp = datetime.date.fromtimestamp(os.path.getmtime(report)).isoformat()
    svg = Svg()

    svg.text(40, 40, "FPGA resource budget", "h")
    svg.text(40, 62, f"Sega Model 1 on the Analogue Pocket · Cyclone V 5CEBA4 · Quartus build of {stamp}", "s")
    lx, ly = 40, 84
    for key, label, _, _ in GROUPS:
        if lx + 18 + 6.4 * len(label) > WIDTH - 40:
            lx, ly = 40, ly + 20
        svg.add(f'<rect x="{lx}" y="{ly}" width="12" height="12" rx="3" class="f-{key}"/>')
        svg.text(lx + 18, ly + 10.5, label, "s")
        lx += 18 + 6.4 * len(label) + 26
    svg.add(f'<rect x="{lx}" y="{ly}" width="12" height="12" rx="3" class="p-v3d"/>')
    svg.text(lx + 18, ly + 10.5, "hatched: not built yet, estimate", "s")

    # section 1: share of the FPGA per resource
    y = ly + 50
    svg.text(40, y, "Share of capacity", "t")
    y += 22
    for p in (0, 25, 50, 75, 100):
        svg.text(X0 + PW * p / 100, y, f"{p} %", "m", "middle")
    y += 12
    grid_top = y
    totals = {}
    for res, name, cap_label in RESOURCES:
        cap = CAPACITY[res]
        i = idx[res]
        y += 8
        svg.text(40, y + 13, name, "t")
        svg.text(40 + 7.6 * len(name) + 10, y + 13, cap_label, "m")
        y += 22
        group_top = y
        built = [(key, sum(c[i] for c in comps if c[1] == key), False) for key, *_ in GROUPS]
        b = sum(v for _, v, _ in built)
        svg.text(X0 - 12, y + 13, "built", "s", "end")
        end = stacked(svg, y, 18, built, cap, "built")
        svg.text(end + 8, y + 13, f"{fmt(b)} · {pct(b, cap)} %", "v")
        y += 26
        est = [(p[1], p[2][i - 2], True) for p in planned]
        e = sum(v for _, v, _ in est)
        svg.text(X0 - 12, y + 13, "with what is still to come", "s", "end")
        end = stacked(svg, y, 18, built + est, cap, "built and planned")
        svg.text(min(end, X0 + PW) + 8, y + 13, f"{fmt(b + e)} · {pct(b + e, cap)} %", "v")
        totals[res] = (b, e)
        y += 28
        if res == "alm":
            lx = X0 + PW * TIMING_LIMIT
            svg.add(f'<line x1="{lx:.1f}" y1="{group_top - 4}" x2="{lx:.1f}" y2="{y - 6}" class="limit"/>')
            svg.text(lx - 6, y + 8, f"above ~{round(TIMING_LIMIT * 100)} % timing closure gets hard", "m", "end")
            y += 14
    grid_bottom = y
    for p in (0, 25, 50, 75, 100):
        x = X0 + PW * p / 100
        svg.parts.insert(0, f'<line x1="{x:.1f}" y1="{grid_top}" x2="{x:.1f}" y2="{grid_bottom}" class="{"base" if p == 0 else "grid"}"/>')

    # section 2: logic per component
    y += 34
    svg.text(40, y, "Logic per component", "t")
    svg.text(40 + 7.4 * len("Logic per component") + 10, y, "ALMs", "m")
    y += 22
    rows = [(c[0], c[1], c[2], None) for c in comps if c[2] > 0] + [(p[0], p[1], p[2][0], p[3]) for p in planned]
    scale_max = max(4000, 1000 * -(-max(r[2] for r in rows) // 1000))
    for v in range(0, scale_max + 1, 1000):
        svg.text(X0 + PW * v / scale_max, y, fmt(v), "m", "middle")
    y += 12
    grid2_top = y
    for name, g, alm, source in sorted(rows, key=lambda r: -r[2]):
        y += 5
        svg.text(X0 - 12, y + 12, name, "s", "end")
        svg.bar(X0, y, PW * alm / scale_max, 16, f"p-{g}" if source else f"f-{g}",
                f"{name}: {fmt(alm)} ALMs" + (f" (estimate: {source})" if source else ""), True)
        svg.text(X0 + PW * alm / scale_max + 8, y + 12, fmt(alm) + (f"  estimate: {source}" if source else ""), "v")
        y += 21
    grid2_bottom = y + 4
    for v in range(0, scale_max + 1, 1000):
        x = X0 + PW * v / scale_max
        svg.parts.insert(0, f'<line x1="{x:.1f}" y1="{grid2_top}" x2="{x:.1f}" y2="{grid2_bottom}" class="{"base" if v == 0 else "grid"}"/>')

    y += 36
    svg.text(40, y, "Built numbers read by tools/make_budget_svg.py from the fitter report; estimates are listed in that file.", "s")
    height = y + 24

    a = totals["alm"]
    aria = (f"FPGA resource budget: logic {pct(a[0], CAPACITY['alm'])} percent built, "
            f"{pct(a[0] + a[1], CAPACITY['alm'])} percent with the parts still to come; block RAM "
            f"{pct(totals['m10k'][0], CAPACITY['m10k'])} percent built; DSP {pct(totals['dsp'][0], CAPACITY['dsp'])} percent built.")
    light = "\n".join(f"    --{k}: {lc};" for k, _, lc, _ in GROUPS)
    dark = "\n".join(f"      --{k}: {dc};" for k, _, _, dc in GROUPS)
    fills = "\n".join(f"  .f-{k} {{ fill: var(--{k}); }}\n  .p-{k} {{ fill: url(#h-{k}); stroke: var(--{k}); stroke-width: 1; }}"
                      for k, *_ in GROUPS)
    hatches = "\n".join(
        f'  <pattern id="h-{k}" width="6" height="6" patternUnits="userSpaceOnUse" patternTransform="rotate(45)">'
        f'<rect width="6" height="6" fill="var(--surface)"/><rect width="3" height="6" fill="var(--{k})"/></pattern>'
        for k, *_ in GROUPS)
    style = f"""<style>
  svg {{
    --surface: #fcfcfb; --ink: #0b0b0b; --ink2: #52514e; --muted: #898781;
    --grid: #e1e0d9; --base: #c3c2b7;
{light}
  }}
  @media (prefers-color-scheme: dark) {{
    svg {{
      --surface: #1a1a19; --ink: #f0efec; --ink2: #c3c2b7; --muted: #898781;
      --grid: #2c2c2a; --base: #383835;
{dark}
    }}
  }}
  text {{ font-family: system-ui, -apple-system, "Segoe UI", sans-serif; }}
  .h {{ font-size: 20px; font-weight: 700; fill: var(--ink); }}
  .t {{ font-size: 13px; font-weight: 600; fill: var(--ink); }}
  .s {{ font-size: 12px; fill: var(--ink2); }}
  .v {{ font-size: 12px; fill: var(--ink); font-variant-numeric: tabular-nums; }}
  .m {{ font-size: 11px; fill: var(--muted); font-variant-numeric: tabular-nums; }}
{fills}
  .grid {{ stroke: var(--grid); stroke-width: 1; }}
  .base {{ stroke: var(--base); stroke-width: 1; }}
  .limit {{ stroke: var(--ink2); stroke-width: 1.5; stroke-dasharray: 5 4; }}
</style>"""
    doc = [
        f'<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 {WIDTH} {height:.0f}" width="{WIDTH}" height="{height:.0f}" '
        f'role="img" aria-label="{escape(aria)}">',
        "<title>FPGA resource budget</title>",
        style,
        "<defs>", hatches, "</defs>",
        f'<rect width="{WIDTH}" height="{height:.0f}" fill="var(--surface)"/>',
    ] + svg.parts + ["</svg>", ""]
    os.makedirs(os.path.dirname(out), exist_ok=True)
    with open(out, "w", encoding="utf-8", newline="\n") as fh:
        fh.write("\n".join(doc))
    print(f"{out}: {WIDTH} x {height:.0f}")
    for name, group, alm, m10k, dsp in comps:
        print(f"  {name:42s} {fmt(alm):>8s} {m10k:>5d} {dsp:>4d}")
    for p in planned:
        print(f"  {p[0] + ' (estimate)':42s} {fmt(p[2][0]):>8s} {p[2][1]:>5d} {p[2][2]:>4d}")
    for res, name, _ in RESOURCES:
        b, e = totals[res]
        print(f"  {name}: built {fmt(b)} ({pct(b, CAPACITY[res])} %), with estimates {fmt(b + e)} ({pct(b + e, CAPACITY[res])} %)")


if __name__ == "__main__":
    main()
