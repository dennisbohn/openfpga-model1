#!/usr/bin/env python3
"""Derive the sound board for a 40 MHz clock from the MiSTer core's module.

    tools/mister_sound.py      writes rtl/m1/m2_sound_board.sv, rtl/m1/m2_sound_board_pair.sv and
                               rtl/m1/m2_sound_board_m68u.sv

third_party/sega-model1-mister/rtl/sound/m2_sound_board.sv divides its clock by ten for the YM3438's
8 MHz, because that core runs it at 80 MHz; its other rates come from the parameters
TICK_NUM/TICK_DEN. Here the board runs at 40 MHz (its logic does not make more on the
Pocket's FPGA), so the one divider becomes five. Nothing else is changed; the file written
is otherwise the original (GPL-3.0, alphanu1/sega-model1-mister).

The second file is the same board as module m2_sound_board_pair with its two m2_multipcm
replaced by one m1_mpcm_pair (rtl/m1/m1_mpcm_pair.sv), which does the work of both with one
datapath and is equal to them at their ports on every clock (tools/sim_mpcm2.sh). It still
needs the original m2_multipcm.sv in the build, for the envelope's two ROM modules.

The third file is the pair board as module m2_sound_board_m68u with m68u (rtl/m68u/m68u.sv, a
microprogrammed 68000 with fx68k's pins and bus timing) in place of fx68k, and a parameter
IACK_DTACK: 1 (default) keeps the board's DTACK in the interrupt acknowledge, 0 leaves it to VPA
and the E clock, as MAME models the autovector (tools/sim_board2.sh compares the boards).
"""
import os

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
SRC = os.path.join(ROOT, "third_party", "sega-model1-mister", "rtl", "sound", "m2_sound_board.sv")
DST = os.path.join(ROOT, "rtl", "m1", "m2_sound_board.sv")
OLD = "ym_div   <= (ym_div == 4'd9) ? 4'd0 : ym_div + 4'd1;"
NEW = "ym_div   <= (ym_div == 4'd4) ? 4'd0 : ym_div + 4'd1;   // 40 MHz / 5 (tools/mister_sound.py)"
DST_PAIR = os.path.join(ROOT, "rtl", "m1", "m2_sound_board_pair.sv")
DST_M68U = os.path.join(ROOT, "rtl", "m1", "m2_sound_board_m68u.sv")

# the third board: its 68000 and the acknowledge's DTACK
CPU = "  fx68k u_cpu ("
ACK = "          if (as && ds) begin"
ACK_M68U = "          if (as && ds && (IACK_DTACK || !iack)) begin"
IACK_PARAM = ("  // 1: the interrupt acknowledge gets DTACK as every other cycle (the board as it was);\n"
              "  // 0: VPA alone ends it, synchronised to the E clock (MAME's autovector model)\n"
              "  parameter bit IACK_DTACK = 1'b1,")

# the two chips as the board instantiates them, and the one module in their place
PCM1 = """  m2_multipcm u_pcm1 (
    .clk(clk), .ce(ce_pcm1), .rst(!rst_n),
    .cs(sel_pcm1 && ds), .we(we), .addr(addr[2:1]), .wdata(oedb[7:0]), .rdata(),
    .rom_req(p1_creq), .rom_slot(p1_cslot), .rom_addr(p1_caddr),
    .rom_data(p1_cdata), .rom_ack(p1_cack),
    .bank_sel(bank1), .sample_stb(p1_stb),
    .out_l(p1_raw_l), .out_r(p1_raw_r)
  );
"""
PCM2 = """  m2_multipcm u_pcm2 (
    .clk(clk), .ce(ce_pcm2), .rst(!rst_n),
    .cs(sel_pcm2 && ds), .we(we), .addr(addr[2:1]), .wdata(oedb[7:0]), .rdata(),
    .rom_req(p2_creq), .rom_slot(p2_cslot), .rom_addr(p2_caddr),
    .rom_data(p2_cdata), .rom_ack(p2_cack),
    .bank_sel(bank2), .sample_stb(p2_stb),
    .out_l(p2_raw_l), .out_r(p2_raw_r)
  );
"""
PAIR = """  // both MultiPCM chips, one datapath (tools/mister_sound.py; rtl/m1/m1_mpcm_pair.sv)
  m1_mpcm_pair u_pcm (
    .clk(clk), .rst(!rst_n),
    .ce1(ce_pcm1), .cs1(sel_pcm1 && ds), .we1(we), .addr1(addr[2:1]), .wdata1(oedb[7:0]), .rdata1(),
    .rom_req1(p1_creq), .rom_slot1(p1_cslot), .rom_addr1(p1_caddr),
    .rom_data1(p1_cdata), .rom_ack1(p1_cack),
    .bank_sel1(bank1), .sample_stb1(p1_stb),
    .out_l1(p1_raw_l), .out_r1(p1_raw_r),
    .ce2(ce_pcm2), .cs2(sel_pcm2 && ds), .we2(we), .addr2(addr[2:1]), .wdata2(oedb[7:0]), .rdata2(),
    .rom_req2(p2_creq), .rom_slot2(p2_cslot), .rom_addr2(p2_caddr),
    .rom_data2(p2_cdata), .rom_ack2(p2_cack),
    .bank_sel2(bank2), .sample_stb2(p2_stb),
    .out_l2(p2_raw_l), .out_r2(p2_raw_r),
    .dbg_overlap()
  );
"""


UNMAPPED = "    else               iedb = 16'hffff;\n"
UNMAPPED_NEW = ("    else if (addr[23:16] == 8'hC0) iedb = 16'h0000;   // (openfpga-model1, tools/mister_sound.py)\n"
                "    else               iedb = 16'hffff;\n")


def main():
    s = open(SRC, encoding="utf-8").read()
    assert s.count(OLD) == 1, "the YM3438 divider is not where it was"
    # C00000-C0FFFF reads as zero, as in MAME (nothing is mapped there): Virtua Fighter's sound
    # program tests bit 0 of C00001 before it does anything with a command (000007D4), and with
    # the board's FFFF for undecoded addresses it never played a note.
    assert s.count(UNMAPPED) == 1, "the read mux's default is not where it was"
    s = s.replace(UNMAPPED, UNMAPPED_NEW)
    # the sources singly, with the moments their values change (rtl/m1/m1_resamp.sv brings them to the
    # output's rate; the board's own mix snd_l, snd_r stays)
    for old, new in (
        ("  output logic signed [15:0] snd_r,\n",
         "  output logic signed [15:0] snd_r,\n"
         "  // (openfpga-model1, tools/mister_sound.py) the sources singly: the YM3438 and both sample chips' sum,\n"
         "  // each with a pulse when its value may be new\n"
         "  output logic signed [15:0] x_ym_l,\n  output logic signed [15:0] x_ym_r,\n  output logic        x_ym_stb,\n"
         "  output logic signed [16:0] x_pcm_l,\n  output logic signed [16:0] x_pcm_r,\n  output logic        x_pcm_stb,\n"),
        ("    .o_l(p1_l), .o_r(p1_r),\n", "    .o_l(p1_l), .o_r(p1_r), .o_stb(x_pcm_stb),\n"),
        ("    .o_l(p2_l), .o_r(p2_r),\n", "    .o_l(p2_l), .o_r(p2_r), .o_stb(),\n"),
        ("  localparam signed [17:0] SAT_HI =  18'sd32767;\n",
         "  logic ym_sample_d;\n"
         "  always_ff @(posedge clk) begin ym_sample_d <= ym_sample; x_ym_stb <= ym_sample && !ym_sample_d; end\n"
         "  assign x_ym_l  = ym_l;\n  assign x_ym_r  = ym_r;\n"
         "  assign x_pcm_l = 17'(p1_l) + 17'(p2_l);\n  assign x_pcm_r = 17'(p1_r) + 17'(p2_r);\n"
         "  localparam signed [17:0] SAT_HI =  18'sd32767;\n"),
    ):
        assert s.count(old) == 1, "the board is not as it was: " + old
        s = s.replace(old, new)
    note = ("// DERIVED FILE, made by tools/mister_sound.py from the MiSTer core's m2_sound_board.sv:\n"
            "// the YM3438's clock divider is five instead of ten, for a 40 MHz clock. Do not edit.\n")
    with open(DST, "w", encoding="utf-8", newline="\n") as f:
        f.write(note + s.replace(OLD, NEW))
    print(DST)

    p = s.replace(OLD, NEW)
    for old in ("module m2_sound_board #(", PCM1, PCM2):
        assert p.count(old) == 1, "the board is not as it was: " + old.splitlines()[0]
    p = p.replace("module m2_sound_board #(", "module m2_sound_board_pair #(").replace(PCM1, PAIR).replace(PCM2, "")
    note = ("// DERIVED FILE, made by tools/mister_sound.py from the MiSTer core's m2_sound_board.sv:\n"
            "// the YM3438's clock divider is five instead of ten, for a 40 MHz clock, and the two\n"
            "// m2_multipcm are one m1_mpcm_pair. Do not edit.\n")
    with open(DST_PAIR, "w", encoding="utf-8", newline="\n") as f:
        f.write(note + p)
    print(DST_PAIR)

    # the third: the pair board with m68u (rtl/m68u/m68u.sv) for its 68000. It takes the same
    # pins and is bus-cycle-exact to fx68k (tools/sim_board2.sh). IACK_DTACK 0 leaves DTACK out of
    # the interrupt acknowledge, so that VPA ends it with the E clock as in MAME's model.
    for old in ("module m2_sound_board_pair #(", CPU, ACK):
        assert p.count(old) == 1, "the board is not as it was: " + old.splitlines()[0]
    m = p.replace("module m2_sound_board_pair #(", "module m2_sound_board_m68u #(\n" + IACK_PARAM)
    m = m.replace(CPU, "  m68u u_cpu (").replace(ACK, ACK_M68U)
    note = ("// DERIVED FILE, made by tools/mister_sound.py from the MiSTer core's m2_sound_board.sv:\n"
            "// the YM3438's clock divider is five instead of ten, for a 40 MHz clock, the two\n"
            "// m2_multipcm are one m1_mpcm_pair, and the 68000 is m68u (rtl/m68u) instead of fx68k.\n"
            "// Do not edit.\n")
    with open(DST_M68U, "w", encoding="utf-8", newline="\n") as f:
        f.write(note + m)
    print(DST_M68U)


if __name__ == "__main__":
    main()
