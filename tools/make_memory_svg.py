#!/usr/bin/env python3
"""Draw docs/memory.svg: what lives in which of the Pocket's memories, who uses it, what is
built and what is planned, and the 3D chain that the planned parts serve.

    tools/make_memory_svg.py [out.svg]

The regions are listed below (byte addresses as tools/make_image.py and docs/stage4.md have
them); edit them when the layout changes and run this again. Colours are the groups of
tools/make_budget_svg.py.
"""
import os
import sys
from xml.sax.saxutils import escape

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from make_budget_svg import GROUPS  # noqa: E402

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
UPDATED = "30 Dec 2026"           # when the regions below were last brought to the core as built
WIDTH = 1120
X0, BW = 40, 1040
KB, MB = 1024, 1024 * 1024

# memory: (name, size in bytes, facts, regions); region: (start, length, content, group, users, state)
MEMORIES = [
    ("SDRAM", 64 * MB,
     "64 MB, shared by the whole system. A game is one image file (<game>.bin) that fills bytes 0 - 2BF FFFF: it holds "
     "only the 64 KB pages with data, the core fills the others; saves, settings and input rules come from files of their own and are never overwritten by it.", [
         (0x0000000, 0x1000000, "V60 address space: program, boot ROMs, work and backup RAM, display lists, "
          "character RAM, palette, colour table; in two holes of it (0A0 0000, 0C0 0000) the second halves of the "
          "samples of games with 4 MB a MultiPCM", "cpu",
          "V60; 2D layer (characters); sound board (the 3D layer reads its copies in PSRAM 1)", "built"),
         (0x1000000, 0x400000, "Banked data ROMs", "cpu", "V60", "built"),
         (0x1400000, 0x7000, "I/O board firmware, its EEPROM, the settings as loaded, the input rules", "io",
          "I/O board (Z80), EEPROM fix, input rules", "built"),
         (0x1410000, 0x10000, "TGP program (copied into the TGP at start) and the coprocessor's RAM", "tgp", "TGP", "built"),
         (0x1420000, 0x20000, "Sound program (68000)", "snd", "Sound board", "built"),
         (0x1440000, 0x40000, "TGP math tables", "tgp", "TGP", "built"),
         (0x1480000, 0x20000, "Second sound program ROM", "snd", "Sound board", "built"),
         (0x14A0000, 0x10000, "Music board: Z80 program and RAM (Star Wars Arcade)", "snd", "Music board", "built"),
         (0x1600000, 0x200000, "TGP data ROM", "tgp", "TGP", "built"),
         (0x1800000, 0x400000, "MultiPCM samples, two ROMs", "snd", "Sound board", "built"),
         (0x1C00000, 0x1000000, "Polygon ROM as the image brings it (copied to PSRAM 0 before the game starts); "
          "from 280 0000 the music board's MPEG stream", "v3d", "ROM copy; music board", "built"),
         (0x2C00000, 0x400000, "Free", None, "", "free"),
         (0x3000000, 0xFC0000, "Polygon RAM (list command 5)", "v3d", "3D walker writes, engines read", "built"),
         (0x3FC0000, 0x40000, "The game's description as loaded (the core takes its configuration word)", "frame",
          "Pocket side", "built"),
     ]),
    ("PSRAM 0", 16 * MB,
     "16 MB, synchronous burst mode at 74.25 MHz.", [
         (0, 12 * MB, "Polygon ROM, copied from the image in about a quarter of a second. Virtua Racing, Virtua "
          "Fighter, Wing War and Virtua Formula have 16 MB of it: there it fills the chip and the two areas below "
          "stay in PSRAM 1", "v3d", "both geometry engines", "built"),
         (12 * MB, 1 * MB, "Star Wars Arcade only (its polygon ROM is 12 MB; the game's description says so): the "
          "span blocks with an even number, one after another, so that the row fill reads a chunk's even and odd "
          "blocks from both chips at once", "v3d", "edge walk writes, row fill reads", "built"),
         (13 * MB, 1 * MB, "Free", None, "", "free"),
         (14 * MB, 2 * MB, "Star Wars Arcade only: the sort's work areas and the drawing order", "v3d",
          "sort writes and reads, edge walk reads", "built"),
     ]),
    ("PSRAM 1", 16 * MB, "16 MB, the 3D chain's working data.", [
         (0, 0x140000, "Records of the two engines, a record written as one line of 8 words; sort work and drawing "
          "order behind them, where PSRAM 0 has no room for those (first set)", "v3d",
          "engines write, sort and edge walk read", "built"),
         (0x140000, 0xC0000, "Free", None, "", "free"),
         (0x200000, 0x140000, "The same areas, second set (two pictures are in work at a time)", "v3d",
          "engines write, sort and edge walk read", "built"),
         (0x340000, 0xC0000, "Free", None, "", "free"),
         (0x400000, 0x100000, "Colour RAM (list command 4)", "v3d", "3D walker writes, engines read", "built"),
         (0x500000, 0x40000, "Copies of the display lists and the walker's copy of a list (since 2026-11-29: the "
          "3D layer no longer reads the SDRAM; every V60 write into the lists is repeated here)", "v3d",
          "the V60's writes (mirror), 3D walker reads", "built"),
         (0x540000, 0x10000, "Free", None, "", "free"),
         (0x550000, 0xC000, "Copy of the colour table (V60 910000), kept up to date the same way", "v3d",
          "the V60's writes (mirror), the engines' colour unit reads", "built"),
         (0x55C000, 0xA4000, "Free", None, "", "free"),
         (0x600000, 0x80000, "Light parameters (list command 6)", "v3d", "3D walker writes, engines read", "built"),
         (0x680000, 0x180000, "Free", None, "", "free"),
         (0x800000, 0x200000, "Span lists of two pictures (the one shown, the one being made): the blocks with an "
          "even number in the first MB (Star Wars Arcade: in PSRAM 0), the odd ones in the second, each one after "
          "another; the edge walk writes a row's block as one line, the row fill reads a chunk of 8 blocks with two "
          "bursts", "v3d", "edge walk writes, row fill reads while the rows are shown", "built"),
         (0xA00000, 16 * MB - 0xA00000, "Free", None, "", "free"),
     ]),
    ("SRAM", 256 * KB, "256 KB, on the sound board's 40 MHz clock.", [
         (0, 256 * KB, "The sound board's 68000 program (copied from the image at start)", "snd", "Sound board", "built"),
     ]),
]

# block RAM: (blocks, content, group, state), from the last build (the fit report's table by entity; build e24, 2026-12-30)
BRAM_TOTAL = 308
BRAM = [
    (17, "V60: register file, microprogram", "cpu", "built"),
    (13, "I/O board: Z80 RAM, dual-port RAM", "io", "built"),
    (72, "2D layer: tile RAM, line scroll tables, palette, line buffers", "v2d", "built"),
    (12, "TGP: program RAM, registers, FIFOs", "tgp", "built"),
    (73, "Sound board: 68000 microprogram, YM3438, MultiPCM voices and sample cache", "snd", "built"),
    (10, "Music board: MPEG decoder tables and buffers", "snd", "built"),
    (97, "3D layer: microprograms, registers, jobs, tables, 8 line buffers, the edge walk's span cache (21), "
          "small queues", "v3d", "built"),
    (9, "Pocket frame, PSRAM copy, image pages, input rules, cheats, settings table", "frame", "built"),
]

CHAIN = [
    ("A", "List walker,", "two float engines", "transform, light, colour, clip", "built", "built"),
    ("B", "Sort", "", "larger key first, ties in list order", "built", "built"),
    ("C", "Edge walk", "", "one span per quad and row", "built", "built"),
    ("D", "Row fill", "", "up to 7 rows ahead of the beam, both PSRAMs", "8 dots a clock", "built"),
    ("", "2D layer's mixer", "and the screen", "tiles over and under the 3D dots", "built", "built"),
]
LINKS = ["records", "order", "spans", "dots"]


def size_text(n):
    if n >= MB:
        v = n / MB
        return f"{v:.1f} MB".replace(".0 ", " ")
    if n >= KB:
        return f"{n // KB} KB"
    return f"{n} B"


def wrap(text, width):
    lines, cur = [], ""
    for word in text.split():
        if cur and len(cur) + 1 + len(word) > width:
            lines.append(cur)
            cur = word
        else:
            cur = (cur + " " + word).strip()
    if cur:
        lines.append(cur)
    return lines


def main():
    out = sys.argv[1] if len(sys.argv) > 1 else os.path.join(ROOT, "docs", "memory.svg")
    p = []

    def text(x, y, s, cls, anchor=None):
        a = f' text-anchor="{anchor}"' if anchor else ""
        p.append(f'<text x="{x}" y="{y}" class="{cls}"{a}>{escape(s)}</text>')

    def block(x, y, w, h, group, state, tip):
        if state == "free" or group is None:
            body = f'<rect x="{x}" y="{y}" width="{w}" height="{h}" class="free"/>'
        elif state == "planned":
            body = (f'<rect x="{x}" y="{y}" width="{w}" height="{h}" fill="url(#h-{group})" '
                    f'stroke="var(--{group})" stroke-width="1"/>')
        else:
            body = f'<rect x="{x}" y="{y}" width="{w}" height="{h}" fill="var(--{group})"/>'
        p.append(f'<g><title>{escape(tip)}</title>{body}</g>')

    text(40, 40, "Where things live", "h")
    text(40, 62, "The Pocket's memories: what is in them, who uses them, what is built and what is planned "
             f"· {UPDATED}", "s")

    # ---------------------------------------------------------------- the 3D chain
    y = 100
    text(40, y, "The 3D chain (stage 4)", "t")
    y += 14
    bw, bh, gap = 160, 96, 60
    bx = [40 + k * (bw + gap) for k in range(len(CHAIN))]
    text(bx[0], y + 12, "in: display list, colour RAM, colour table (SDRAM); polygon ROM (PSRAM 0)", "s")
    by = y + 26
    for k, (tag, l1, l2, what, time, state) in enumerate(CHAIN):
        group = "v3d" if state == "planned" else "v2d"
        cls = "box-plan" if state == "planned" else "box-built"
        p.append(f'<rect x="{bx[k]}" y="{by}" width="{bw}" height="{bh}" rx="6" class="{cls}" '
                 f'style="stroke: var(--{group})"/>')
        head = f"{tag} · {l1}" if tag else l1
        text(bx[k] + 12, by + 20, head, "bt")
        if l2:
            text(bx[k] + 12, by + 36, l2, "bt")
        for j, line in enumerate(wrap(what, 23)):
            text(bx[k] + 12, by + (56 if l2 else 40) + 15 * j, line, "s")
        if time:
            text(bx[k] + 12, by + bh - 10, time, "v")
        if k < len(LINKS):
            ax = bx[k] + bw
            p.append(f'<line x1="{ax + 4}" y1="{by + bh / 2}" x2="{ax + gap - 6}" y2="{by + bh / 2}" class="arrow"/>')
            p.append(f'<path d="M{ax + gap - 6},{by + bh / 2 - 4} l6,4 l-6,4 Z" class="head"/>')
            text(ax + gap / 2, by + bh / 2 - 8, LINKS[k], "m", "middle")
    y = by + bh + 30
    for line in wrap("Timing: at the end of frame f, when MAME draws the list, A starts on it; A, B and C have "
                     "just under three frames. The picture is shown from the third frame start after the list. Records, "
                     "drawing order and span lists live in PSRAM 1 (Star Wars Arcade: partly in PSRAM 0), in two sets: "
                     "two pictures are in work at a time.", 150):
        text(40, y, line, "s")
        y += 17
    y += 14
    p.append(f'<line x1="40" y1="{y}" x2="{WIDTH - 40}" y2="{y}" class="base"/>')

    # ---------------------------------------------------------------- the memories
    for name, size, facts, regions in MEMORIES:
        y += 30
        text(40, y, name, "t")
        fy = y
        for line in wrap(facts, 128):
            text(130, fy, line, "s")
            fy += 17
        y = max(y, fy - 17) + 14
        p.append(f'<rect x="{X0}" y="{y}" width="{BW}" height="26" class="bar"/>')
        for start, length, content, group, users, state in regions:
            x = X0 + BW * start / size
            w = max(3, BW * length / size)
            block(round(x, 1), y, round(w, 1), 26, group, state,
                  f"{start:07X}, {size_text(length)}: {content}" + (f" ({users})" if users else ""))
        y += 26 + 20
        for start, length, content, group, users, state in regions:
            if state == "free" and length < size / 20:
                continue
            sw = f'<rect x="{X0}" y="{y - 10}" width="12" height="12" rx="2" '
            if state == "free" or group is None:
                sw += 'class="free"/>'
            elif state == "planned":
                sw += f'fill="url(#h-{group})" stroke="var(--{group})"/>'
            else:
                sw += f'fill="var(--{group})"/>'
            p.append(sw)
            text(X0 + 20, y, f"{start:07X}", "mono")
            text(X0 + 104, y, size_text(length), "v")
            lines = wrap(content, 62)
            for j, line in enumerate(lines):
                text(X0 + 176, y + 16 * j, line, "v" if state != "free" else "m")
            ulines = wrap(users, 42)
            for j, line in enumerate(ulines):
                text(X0 + 680, y + 16 * j, line, "s")
            text(WIDTH - 40, y, state, "m" if state != "built" else "v", "end")
            y += 16 * max(len(lines), len(ulines), 1) + 4
        p.append(f'<line x1="40" y1="{y + 6}" x2="{WIDTH - 40}" y2="{y + 6}" class="grid"/>')

    # ---------------------------------------------------------------- block RAM
    y += 36
    built = sum(b for b, _, _, s in BRAM if s == "built")
    planned = sum(b for b, _, _, s in BRAM if s == "planned")
    text(40, y, "Block RAM", "t")
    text(130, y, f"{BRAM_TOTAL} blocks of 10 Kbit on the FPGA: {built} used ({round(100 * built / BRAM_TOTAL)} %)"
                 + (f", with estimates {built + planned} ({round(100 * (built + planned) / BRAM_TOTAL)} %)." if planned else "."), "s")
    y += 14
    p.append(f'<rect x="{X0}" y="{y}" width="{BW}" height="26" class="bar"/>')
    at = 0
    for blocks, content, group, state in BRAM:
        block(round(X0 + BW * at / BRAM_TOTAL, 1), y, round(BW * blocks / BRAM_TOTAL, 1), 26, group, state,
              f"{blocks} blocks: {content}")
        at += blocks
    y += 26 + 20
    for blocks, content, group, state in BRAM:
        sw = f'<rect x="{X0}" y="{y - 10}" width="12" height="12" rx="2" '
        sw += (f'fill="url(#h-{group})" stroke="var(--{group})"/>' if state == "planned" else f'fill="var(--{group})"/>')
        p.append(sw)
        text(X0 + 20, y, f"{blocks}", "v")
        text(X0 + 104, y, content, "v")
        text(WIDTH - 40, y, state, "m" if state != "built" else "v", "end")
        y += 20

    # ---------------------------------------------------------------- legend
    y += 24
    lx = 40
    for key, label, _, _ in GROUPS:
        p.append(f'<rect x="{lx}" y="{y - 10}" width="12" height="12" rx="2" fill="var(--{key})"/>')
        text(lx + 18, y, label, "s")
        lx += 18 + 7 * len(label) + 22
    y += 24
    p.append(f'<rect x="40" y="{y - 10}" width="12" height="12" rx="2" fill="var(--v3d)"/>')
    text(58, y, "built", "s")
    p.append(f'<rect x="110" y="{y - 10}" width="12" height="12" rx="2" fill="url(#h-v3d)" stroke="var(--v3d)"/>')
    text(128, y, "planned", "s")
    p.append(f'<rect x="196" y="{y - 10}" width="12" height="12" rx="2" class="free"/>')
    text(214, y, "free", "s")
    text(270, y, "Addresses are byte addresses (hexadecimal). Regions listed in tools/make_memory_svg.py.", "s")
    height = y + 28

    light = "\n".join(f"    --{k}: {lc};" for k, _, lc, _ in GROUPS)
    dark = "\n".join(f"      --{k}: {dc};" for k, _, _, dc in GROUPS)
    patterns = "\n".join(
        f'<pattern id="h-{k}" width="6" height="6" patternUnits="userSpaceOnUse" patternTransform="rotate(45)">'
        f'<rect width="6" height="6" fill="var(--surface)"/><line x1="0" y1="0" x2="0" y2="6" '
        f'stroke="var(--{k})" stroke-width="2.5"/></pattern>' for k, *_ in GROUPS)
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
  .t {{ font-size: 14px; font-weight: 600; fill: var(--ink); }}
  .bt {{ font-size: 13px; font-weight: 600; fill: var(--ink); }}
  .s {{ font-size: 12px; fill: var(--ink2); }}
  .v {{ font-size: 12px; fill: var(--ink); }}
  .m {{ font-size: 12px; fill: var(--muted); }}
  .mono {{ font-size: 12px; fill: var(--ink2); font-family: ui-monospace, Consolas, monospace; }}
  .bar {{ fill: none; stroke: var(--base); stroke-width: 1; }}
  .free {{ fill: var(--surface); stroke: var(--base); stroke-width: 1; }}
  .box-plan {{ fill: var(--surface); stroke-width: 1.5; stroke-dasharray: 5 3; }}
  .box-built {{ fill: var(--surface); stroke-width: 1.5; }}
  .arrow {{ stroke: var(--ink2); stroke-width: 1.5; }}
  .head {{ fill: var(--ink2); }}
  .grid {{ stroke: var(--grid); stroke-width: 1; }}
  .base {{ stroke: var(--base); stroke-width: 1; }}
</style>"""
    doc = [
        f'<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 {WIDTH} {height}" width="{WIDTH}" height="{height}" '
        f'role="img" aria-label="Where things live: the Pocket\'s memories, their contents and users, built and planned, '
        f'and the planned 3D chain">',
        "<title>Where things live</title>",
        style,
        f"<defs>{patterns}</defs>",
        f'<rect width="{WIDTH}" height="{height}" fill="var(--surface)"/>',
    ] + p + ["</svg>", ""]
    with open(out, "w", encoding="utf-8", newline="\n") as fh:
        fh.write("\n".join(doc))
    print(f"{out}: {WIDTH} x {height}")


if __name__ == "__main__":
    main()
