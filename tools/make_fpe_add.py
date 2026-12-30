#!/usr/bin/env python3
"""Make rtl/fpe/fpe_add.sv from the MiSTer core's float adder.

    tools/make_fpe_add.py

third_party/sega-model1-mister/rtl/tgp/fp_add.sv orders its operands by magnitude and aligns the
smaller one in ONE stage. From registered operands that is 13.8 ns on the Pocket's
5CEBA4F23C8, more than a 74.25 MHz clock allows. The copy made here has a register stage
between the two, and its align shift is a multiplication (one of the FPGA's multiplier blocks in place of
a barrel shifter in logic cells, 2026-12-03); and the exponents' distance is worked out beside the
ordering, not behind it, and the ordering is one comparison (2026-12-30); nothing else is changed, so its results are the original's,
one clock later (sim/fpadd/tb_fpadd_eq.sv, tools/sim_fpadd.sh).
The source stays in ref/ (GPL-3.0, as this project); this script documents the change exactly.
"""
import os

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
SRC = os.path.join(ROOT, "third_party", "sega-model1-mister", "rtl", "tgp", "fp_add.sv")
DST = os.path.join(ROOT, "rtl", "fpe", "fpe_add.sv")

NEW = '''  // -------------------------------------------------- added: a stage after the ordering
  //
  // Not in the MiSTer core's fp_add: see tools/make_fpe_add.py.
  logic        s0_valid, s0_big_sign, s0_eff_sub, s0_saturated;
  logic        s0_invalid, s0_nan, s0_inf, s0_both_zero, s0_zero_sign;
  logic [23:0] s0_big_sig, s0_small_sig;
  logic [7:0]  s0_big_exp;
  logic [4:0]  s0_shamt;

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      s0_valid <= 1'b0;
    end else begin
      s0_valid     <= in_valid;
      s0_big_sig   <= big_sig;
      s0_small_sig <= small_sig;
      s0_big_exp   <= big_exp;
      s0_big_sign  <= big_sign;
      s0_eff_sub   <= big_sign ^ small_sign;
      s0_saturated <= shift_saturated;
      s0_shamt     <= shamt;
      s0_invalid   <= (a_is_nan | b_is_nan) | (a_is_inf & b_is_inf & (a_sign ^ b_sign));
      s0_nan       <= (a_is_nan | b_is_nan) | (a_is_inf & b_is_inf & (a_sign ^ b_sign));
      s0_inf       <= (a_is_inf | b_is_inf) & ~(a_is_inf & b_is_inf & (a_sign ^ b_sign));
      s0_both_zero <= a_is_zero & b_is_zero;
      // -0 + -0 = -0; every other zero pairing gives +0 under round-to-nearest.
      s0_zero_sign <= a_sign & b_sign;
    end
  end

  // 3 extra low bits: guard, round, sticky.
  //
  // THE ALIGN SHIFT IS A MULTIPLICATION (2026-12-03, to make room on the FPGA; not in the MiSTer core's
  // fp_add): s0_small_sig * 2^(26 - shamt) holds every bit of {small_sig, 3'b000} >> shamt - its bits from
  // 23 up are the shifted value, the 23 below are what the shift lost. So one of the FPGA's multiplier
  // blocks (two thirds of them were unused) does what a barrel shifter and a mask of 27 bits did in logic
  // cells; the values are the same (sim/fpadd/tb_fpadd_eq.sv compares the two adders).
  logic [26:0] small_ext, small_aligned;
  logic        sticky_lost;
  logic [26:0] al_pow;
  (* multstyle = "dsp" *) logic [50:0] al_prod;

  always_comb begin
    al_pow = 27'd0;
    al_pow[5'd26 - s0_shamt] = 1'b1;
  end
  assign al_prod       = s0_small_sig * al_pow;
  assign small_ext     = {s0_small_sig, 3'b000};
  assign small_aligned = al_prod[49:23];
  assign sticky_lost   = s0_saturated ? (|small_ext) : (|al_prod[22:0]);

  logic [26:0] big_ext;
  assign big_ext = {s0_big_sig, 3'b000};

  // ------------------------------------------------- stage A: align only

  logic        sA_valid, sA_sign, sA_nan, sA_inf, sA_invalid, sA_both_zero;
  logic        sA_zero_sign, sA_eff_sub, sA_sticky;
  logic [7:0]  sA_exp;
  logic [26:0] sA_big, sA_small;

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      sA_valid <= 1'b0;
    end else begin
      sA_valid     <= s0_valid;
      sA_sign      <= s0_big_sign;
      sA_exp       <= s0_big_exp;
      sA_big       <= big_ext;
      sA_small     <= small_aligned;
      sA_sticky    <= sticky_lost;
      sA_eff_sub   <= s0_eff_sub;
      sA_invalid   <= s0_invalid;
      sA_nan       <= s0_nan;
      sA_inf       <= s0_inf;
      sA_both_zero <= s0_both_zero;
      sA_zero_sign <= s0_zero_sign;
    end
  end

'''

NORM = '''  // THE NORMALISE SHIFT IS A MULTIPLICATION TOO (2026-12-03; not in the MiSTer core's fp_add):
  // s1_sum[26:0] * 2^(lzc - 1). That power of two is the sum's leading one with the bits in reverse order -
  // the lowest one of the reversed sum, r & -r - so it does not wait for the count. The leading one comes to
  // bit 26 and nothing lies above it: the product's low 27 bits are the shifted sum.
  logic [26:0] nm_rev, nm_pow;
  (* multstyle = "dsp" *) logic [53:0] nm_prod;

  always_comb for (int i = 0; i < 27; i++) nm_rev[i] = s1_sum[26 - i];
  assign nm_pow  = nm_rev & (~nm_rev + 27'd1);
  assign nm_prod = s1_sum[26:0] * nm_pow;

'''

# The exponents' distance, not behind the comparison of the whole magnitudes (2026-12-30, for the Pocket build's
# timing: comparison -> choice -> subtraction -> limit was a build's slowest path, e26n, seed 17). Where the exponents
# differ they alone decide which operand is the bigger one; where they are equal the distance is 0 either way.
DIFF_OLD = '''  assign exp_diff_full   = {1'b0, a_ge ? a_e_eff : b_e_eff}
                         - {1'b0, a_ge ? b_e_eff : a_e_eff};
'''
DIFF_NEW = '''  // (both differences beside the ordering, not behind it: see tools/make_fpe_add.py)
  logic [8:0] diff_ab, diff_ba;
  assign diff_ab         = {1'b0, a_e_eff} - {1'b0, b_e_eff};
  assign diff_ba         = {1'b0, b_e_eff} - {1'b0, a_e_eff};
  assign exp_diff_full   = diff_ab[8] ? diff_ba : diff_ab;
'''

# The ordering as one comparison of the operands' bits (2026-12-30, the same reason: e27n, seed 3): the bits of two
# magnitudes compare as the magnitudes do, denormals included, so the effective exponents are not needed for it.
GE_OLD = '''  assign a_ge = (a_e_eff > b_e_eff) ||
                ((a_e_eff == b_e_eff) && (a_sig >= b_sig));
'''
GE_NEW = '''  assign a_ge = a[30:0] >= b[30:0];              // (see tools/make_fpe_add.py)
'''

# The normalise shift as a multiplication as well (NORM, FPE_ADD_NORM=1): a reserve, not used. Measured alone
# (MEASURE_PERF=1 MEASURE_TECH=AREA tools/measure.sh fpe_add), 2026-12-03:
#     both shifts in logic cells (before)   379 ALM   100.6 MHz
#     the align shift a multiplication      325 ALM    98.2 MHz   <- this
#     both shifts multiplications           296 ALM    89.8 MHz
# The second 29 ALMs cost 8 MHz of the 74.25 MHz clock's margin, in the part of the design that has missed
# timing most often; sim/fpadd/tb_fpadd_eq.sv passes with either.
NORM_AS_MUL = os.environ.get("FPE_ADD_NORM", "0") == "1"


def main():
    s = open(SRC, encoding="utf-8").read()
    start = s.index("  // 3 extra low bits: guard, round, sticky.")
    end = s.index("  // ------------------------------------------------- stage B")
    assert "sA_small   <= small_aligned;" in s[start:end]
    s = s[:start] + NEW + s[end:]
    assert s.count(DIFF_OLD) == 1
    s = s.replace(DIFF_OLD, DIFF_NEW)
    assert s.count(GE_OLD) == 1
    s = s.replace(GE_OLD, GE_NEW)
    if NORM_AS_MUL:
        old = "      shifted  = s1_sum << (lzc - 5'd1);\n"
        assert s.count(old) == 1
        s = s.replace(old, "      shifted  = {1'b0, nm_prod[26:0]};\n")
        old = "  always_comb begin\n    if (s1_sum[27]) begin\n"
        assert s.count(old) == 1
        s = s.replace(old, NORM + old)
    assert s.count("module fp_add") == 1
    s = s.replace("module fp_add", "module fpe_add")
    head = ("// MADE BY tools/make_fpe_add.py from the MiSTer core's rtl/tgp/fp_add.sv: one register stage\n"
            "// added between the ordering of the operands and the align shifter, and the align shift as a\n"
            "// multiplication (one of the FPGA's multiplier blocks). Do not edit.\n//\n")
    with open(DST, "w", encoding="utf-8", newline="\n") as f:
        f.write(head + s)
    print(DST)


if __name__ == "__main__":
    main()
