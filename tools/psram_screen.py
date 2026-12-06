"""Write rtl/psram/psram_screen_rom.sv, the ROMs of the PSRAM test build's screen.

The screen (rtl/psram/psram_test.sv) is 31 x 24 cells of 16 x 16 dots (an 8 x 8 cell drawn
twice as large), 496 x 384 dots. Each cell holds a template code:
    00 cccccc     a fixed character (code below)
    01 iiiiiiii   hex digit: nibble i of the status vector (slot s = i / 8, nibble i % 8)
    10 wwww pppp  character p of the word that word slot w shows
    11 iiiiiiii   decimal digit i of the digit vector
The layout below uses {H<slot>:<count>[@<first nibble>]}, {W<slot>:<count>} and
{D<first digit>:<count>}; psram_test.sv fills the slots (see its STATUS section).
Also a 5 x 7 font in 8 x 8 cells, the word table and, for the phase display, the phase of each
of the 80 PLL phase steps in ns (step * 1/8 of the 742.5 MHz VCO period).

    python tools/psram_screen.py
"""
import os
import re

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
OUT = os.path.join(ROOT, "rtl", "psram", "psram_screen_rom.sv")

COLS, ROWS = 31, 24

LAYOUT = [
    "PSRAM BURST TEST 74.25MHZ LC 5",
    "{W2:9}  CELL {D16:3}  PARKS {H10:2@2}",
    "WRITE LATENCY ADJUST {W5:2}",
    "{W3:1}CHIP 0  {W0:9}",
    " ERRORS {H0:8}  PASSES {H2:6}",
    " PHASE {D0:2} {D4:2}.{D6:2}NS CAP {H10:1@0} WIN {D12:2}",
    " FIRST BAD WORD {H4:6}",
    "  WANT {H5:8} GOT {H6:8}",
    "RST {W6:4} PLL {W7:7} CLK74 {H12:2}",
    "{W4:1}CHIP 1  {W1:9}",
    " ERRORS {H1:8}  PASSES {H3:6}",
    " PHASE {D2:2} {D8:2}.{D10:2}NS CAP {H10:1@1} WIN {D14:2}",
    " FIRST BAD WORD {H7:6}",
    "  WANT {H8:8} GOT {H9:8}",
    "VIDEO FRAME {H11:4}",
    "SWEEP 0: CAP 0-4 DOWN, PHASE ->",
    "",
    "",
    "SWEEP 1: CAP 0-4 DOWN, PHASE ->",
    "",
    "",
    "LEFT/RIGHT PHASE  UP/DOWN CAP",
    "SELECT CHIP  START SWEEP AGAIN",
    "A RESTART  B PARK  L/R WR LAT",
]

WORDS = ["", "SWEEP", "PASS", "FAIL", "INIT", "PARKED", "TESTING", "LONG TEST",
         "MOVING", ">", "SELECTING", "MANUAL", "-1", "+0", "+1", "HIGH",
         "LOW", "LOCKED", "NO LOCK"] + [""] * 13

CHARS = "0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZ .:-+/=><,()"

FONT = {
    "0": [".###.", "#...#", "#..##", "#.#.#", "##..#", "#...#", ".###."],
    "1": ["..#..", ".##..", "..#..", "..#..", "..#..", "..#..", ".###."],
    "2": [".###.", "#...#", "....#", "...#.", "..#..", ".#...", "#####"],
    "3": ["#####", "...#.", "..#..", "...#.", "....#", "#...#", ".###."],
    "4": ["...#.", "..##.", ".#.#.", "#..#.", "#####", "...#.", "...#."],
    "5": ["#####", "#....", "####.", "....#", "....#", "#...#", ".###."],
    "6": ["..##.", ".#...", "#....", "####.", "#...#", "#...#", ".###."],
    "7": ["#####", "....#", "...#.", "..#..", ".#...", ".#...", ".#..."],
    "8": [".###.", "#...#", "#...#", ".###.", "#...#", "#...#", ".###."],
    "9": [".###.", "#...#", "#...#", ".####", "....#", "...#.", ".##.."],
    "A": [".###.", "#...#", "#...#", "#####", "#...#", "#...#", "#...#"],
    "B": ["####.", "#...#", "#...#", "####.", "#...#", "#...#", "####."],
    "C": [".###.", "#...#", "#....", "#....", "#....", "#...#", ".###."],
    "D": ["###..", "#..#.", "#...#", "#...#", "#...#", "#..#.", "###.."],
    "E": ["#####", "#....", "#....", "####.", "#....", "#....", "#####"],
    "F": ["#####", "#....", "#....", "####.", "#....", "#....", "#...."],
    "G": [".###.", "#...#", "#....", "#.###", "#...#", "#...#", ".####"],
    "H": ["#...#", "#...#", "#...#", "#####", "#...#", "#...#", "#...#"],
    "I": [".###.", "..#..", "..#..", "..#..", "..#..", "..#..", ".###."],
    "J": ["..###", "...#.", "...#.", "...#.", "...#.", "#..#.", ".##.."],
    "K": ["#...#", "#..#.", "#.#..", "##...", "#.#..", "#..#.", "#...#"],
    "L": ["#....", "#....", "#....", "#....", "#....", "#....", "#####"],
    "M": ["#...#", "##.##", "#.#.#", "#.#.#", "#...#", "#...#", "#...#"],
    "N": ["#...#", "#...#", "##..#", "#.#.#", "#..##", "#...#", "#...#"],
    "O": [".###.", "#...#", "#...#", "#...#", "#...#", "#...#", ".###."],
    "P": ["####.", "#...#", "#...#", "####.", "#....", "#....", "#...."],
    "Q": [".###.", "#...#", "#...#", "#...#", "#.#.#", "#..#.", ".##.#"],
    "R": ["####.", "#...#", "#...#", "####.", "#.#..", "#..#.", "#...#"],
    "S": [".####", "#....", "#....", ".###.", "....#", "....#", "####."],
    "T": ["#####", "..#..", "..#..", "..#..", "..#..", "..#..", "..#.."],
    "U": ["#...#", "#...#", "#...#", "#...#", "#...#", "#...#", ".###."],
    "V": ["#...#", "#...#", "#...#", "#...#", "#...#", ".#.#.", "..#.."],
    "W": ["#...#", "#...#", "#...#", "#.#.#", "#.#.#", "#.#.#", ".#.#."],
    "X": ["#...#", "#...#", ".#.#.", "..#..", ".#.#.", "#...#", "#...#"],
    "Y": ["#...#", "#...#", ".#.#.", "..#..", "..#..", "..#..", "..#.."],
    "Z": ["#####", "....#", "...#.", "..#..", ".#...", "#....", "#####"],
    " ": ["....."] * 7,
    ".": [".....", ".....", ".....", ".....", ".....", ".##..", ".##.."],
    ":": [".....", ".##..", ".##..", ".....", ".##..", ".##..", "....."],
    "-": [".....", ".....", ".....", "#####", ".....", ".....", "....."],
    "+": [".....", "..#..", "..#..", "#####", "..#..", "..#..", "....."],
    "/": [".....", "....#", "...#.", "..#..", ".#...", "#....", "....."],
    "=": [".....", ".....", "#####", ".....", "#####", ".....", "....."],
    ">": [".#...", "..#..", "...#.", "....#", "...#.", "..#..", ".#..."],
    "<": ["...#.", "..#..", ".#...", "#....", ".#...", "..#..", "...#."],
    ",": [".....", ".....", ".....", ".....", ".##..", "..#..", ".#..."],
    "(": ["...#.", "..#..", ".#...", ".#...", ".#...", "..#..", "...#."],
    ")": [".#...", "..#..", "...#.", "...#.", "...#.", "..#..", ".#..."],
}

VCO_PS = 1e6 / 742.5          # one VCO period
STEP_PS = VCO_PS / 8          # one dynamic phase step


def parse_row(text):
    """Template codes of one row."""
    cells = []
    pos = 0
    for m in re.finditer(r"\{([HWD])(\d+):(\d+)(?:@(\d+))?\}", text):
        for ch in text[pos:m.start()]:
            cells.append(CHARS.index(ch))
        kind, a, n, first = m.group(1), int(m.group(2)), int(m.group(3)), m.group(4)
        if kind == "H":
            f = int(first) if first else 0
            for k in range(n):                      # most significant nibble first
                cells.append(0x100 | (a * 8 + f + n - 1 - k))
        elif kind == "W":
            for k in range(n):
                cells.append(0x200 | (a << 4) | k)
        else:
            for k in range(n):
                cells.append(0x300 | (a + k))
        pos = m.end()
    for ch in text[pos:]:
        cells.append(CHARS.index(ch))
    if len(cells) > COLS:
        raise SystemExit(f"row too long ({len(cells)}): {text}")
    return cells + [CHARS.index(" ")] * (32 - len(cells))


def main():
    out = []
    out.append("// SPDX-License-Identifier: GPL-3.0-or-later")
    out.append("//")
    out.append("// psram_screen_rom: the ROMs of the PSRAM test build's screen, written by")
    out.append("// tools/psram_screen.py (edit the layout there). All outputs registered.")
    out.append("`default_nettype none")
    out.append("")
    out.append("module psram_screen_rom (")
    out.append("    input  wire         clk,")
    out.append("    input  wire  [9:0]  tpl_a,      // {row, column}")
    out.append("    output reg   [9:0]  tpl_q,")
    out.append("    input  wire  [5:0]  font_c,     // character code")
    out.append("    input  wire  [2:0]  font_y,     // line of the 8 x 8 cell")
    out.append("    output reg   [7:0]  font_q,     // bit 7 the leftmost dot")
    out.append("    input  wire  [4:0]  word_id,")
    out.append("    input  wire  [3:0]  word_pos,")
    out.append("    output reg   [5:0]  word_q,")
    out.append("    input  wire  [6:0]  ns_a,       // absolute phase step 0..79")
    out.append("    output reg   [15:0] ns_q        // its phase in ns, four BCD digits dd.dd")
    out.append(");")
    out.append("    always @(posedge clk) begin")
    out.append("        case (tpl_a)")
    blank = CHARS.index(" ")
    for r, text in enumerate(LAYOUT):
        cells = parse_row(text)
        for c, v in enumerate(cells):
            if v != blank:
                out.append(f"        10'd{r * 32 + c}: tpl_q <= 10'h{v:03x};")
    out.append(f"        default: tpl_q <= 10'h{blank:03x};")
    out.append("        endcase")
    out.append("")
    out.append("        case ({font_c, font_y})")
    for code, ch in enumerate(CHARS):
        rows = FONT[ch] + ["....."]
        for y, line in enumerate(rows):
            bits = 0
            for x, d in enumerate(line):
                if d == "#":
                    bits |= 0x40 >> x
            if bits:
                out.append(f"        9'd{code * 8 + y}: font_q <= 8'h{bits:02x};")
    out.append("        default: font_q <= 8'h00;")
    out.append("        endcase")
    out.append("")
    out.append("        case ({word_id, word_pos})")
    for w, text in enumerate(WORDS):
        for p, ch in enumerate(text):
            if ch != " ":
                out.append(f"        9'd{w * 16 + p}: word_q <= 6'd{CHARS.index(ch)};")
    out.append(f"        default: word_q <= 6'd{blank};")
    out.append("        endcase")
    out.append("")
    out.append("        case (ns_a)")
    for s in range(80):
        cs = int(round(s * STEP_PS / 10.0))        # hundredths of a ns
        d = f"{cs:04d}"
        out.append(f"        7'd{s}: ns_q <= 16'h{d};")
    out.append("        default: ns_q <= 16'h0000;")
    out.append("        endcase")
    out.append("    end")
    out.append("endmodule")
    out.append("")
    out.append("`default_nettype wire")
    with open(OUT, "w", newline="\n") as f:
        f.write("\n".join(out) + "\n")
    print(f"wrote {OUT}")


if __name__ == "__main__":
    main()
