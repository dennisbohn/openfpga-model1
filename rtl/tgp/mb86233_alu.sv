// SPDX-License-Identifier: GPL-3.0-or-later
//
// Sega Model 1 core for MiSTer FPGA
// Copyright (C) 2026 alphanu1
//
// This program is free software: you can redistribute it and/or modify it
// under the terms of the GNU General Public License as published by the Free
// Software Foundation, either version 3 of the License, or (at your option)
// any later version. See LICENSE for the full text.
//
// Behaviour transcribed from MAME's MB86233 device model:
//
//   src/devices/cpu/mb86233/mb86233.cpp   (alu_pre / alu_post_1 / alu_post_2)
//   SPDX-License-Identifier: BSD-3-Clause
//   Copyright-holders: Olivier Galibert
//
// That BSD-3-Clause attribution must be retained. See THIRD-PARTY.md.
//
// Fujitsu MB86233 "TGP" — ALU
//
// One FP multiplier and one FP adder, live in the same cycle. That structure
// is not a choice: ops 0x09/0x0a/0x0d specify `A*B -> P` concurrent with
// `D +/- P -> D`, so both units must exist and both must run together.
//
// Uniform latency 5: the FP units are 4, plus one for the registered operand
// mux in front of them. Integer results are computed combinationally and pushed
// through five stages to line up, so the consumer sees one timing regardless of op.
// The depth is not free to choose: it must equal the FP units' latency exactly,
// or FP and non-FP results retire on different cycles. The TGP retires ~5.3 M instructions/sec
// against a 50 MHz fabric clock; spending two cycles everywhere costs nothing
// and removes a whole class of alignment bug.
//
// fdvd (0x10) breaks the uniform latency. fp_mul and fp_add are fixed-latency-2
// and everything else is pushed through two stages to line up with them, but a
// radix-2 divider is 29 cycles. Rather than pipeline the divider — far more area
// than one opcode is worth — the ALU asserts `busy` and the caller waits.
//
// The divide runs beside the normal pipeline: its result is latched with the ST
// captured at issue, and the ordinary two-stage path is suppressed for this op
// so it cannot retire the instruction early with a stale result.

`timescale 1ns/1ps

module mb86233_alu #(
  parameter bit FLUSH_DENORM_IN = 1'b0
) (
  input  logic        clk,
  input  logic        rst_n,

  input  logic        in_valid,
  input  logic [4:0]  op,

  input  logic [31:0] reg_a,
  input  logic [31:0] reg_b,
  input  logic [31:0] reg_d,
  input  logic [31:0] reg_p,
  input  logic [7:0]  sft,      // SFT is a u8 in MAME; only [4:0] are used
  input  logic [15:0] m,        // cfxd rounding mode lives in M[2:1]
  input  logic [31:0] st_in,

  // A transfer to D (register 0x19) in the same instruction: with an integer op the transfer's value is D's
  // (MAME writes the integer result before the transfer), so the ALU does not write D then.
  input  logic        xfer_d_valid,

  // Whether this instruction reaches alu_post_2, the floating-point post path.
  // MAME's case 0x0f (rep/clr0/clr1/set) calls alu_pre and alu_post_1 and then
  // STOPS — it never calls alu_post_2 — so an FP op encoded there computes its
  // result and discards it. Types 0x00 and 0x07 do call it. Applying the FP
  // writeback unconditionally makes every FP op in the 0x0f group write D or P
  // when the hardware does not.
  input  logic        fp_post_en,

  // (2026-11-29) out_valid: the result is there (one clock after in_valid; a divide when it is done). From then on
  // the outputs HOLD until the next in_valid: the core writes them when the instruction retires. d_wr, p_wr, st_wr
  // say what the op writes.
  output logic        out_valid,
  output logic [31:0] d_out,
  output logic        d_wr,
  output logic [31:0] p_out,
  output logic        p_wr,
  output logic [31:0] st_out,
  output logic        st_wr
);

  // ==================================================================
  // Stage 0 — decode and operand routing
  // ==================================================================

  // fp_add operand mux. Every FP add/sub form in the table reduces to one of
  // three operand pairs, and the subtract flag carries the rest.
  logic [31:0] add_a, add_b;
  logic        add_sub;

  always_comb begin
    unique case (op)
      mb86233_pkg::ALU_FCPD: begin add_a = reg_d; add_b = reg_a; add_sub = 1'b1; end
      mb86233_pkg::ALU_FADD: begin add_a = reg_d; add_b = reg_a; add_sub = 1'b0; end
      mb86233_pkg::ALU_FSBD: begin add_a = reg_d; add_b = reg_a; add_sub = 1'b1; end
      mb86233_pkg::ALU_FMSD: begin add_a = reg_d; add_b = reg_p; add_sub = 1'b0; end
      mb86233_pkg::ALU_FMRD: begin add_a = reg_d; add_b = reg_p; add_sub = 1'b1; end
      mb86233_pkg::ALU_FSMD: begin add_a = reg_d; add_b = reg_p; add_sub = 1'b0; end
      mb86233_pkg::ALU_BAPA: begin add_a = reg_b; add_b = reg_a; add_sub = 1'b0; end
      mb86233_pkg::ALU_BSPA: begin add_a = reg_b; add_b = reg_a; add_sub = 1'b1; end
      default:  begin add_a = reg_d; add_b = reg_a; add_sub = 1'b0; end
    endcase
  end

  // (openfpga-model1, 2026-11-29) The operand mux is NOT registered any more: at the coprocessor's 40 MHz the mux
  // and the adder's align stage fit one clock together (the register was for the MiSTer core's 80 MHz gate).
  // The multiplier only ever computes A*B. No mux needed.
  logic [31:0] mul_result, add_result;

  // ------------------------------------------------------------- divider

  logic        div_start, div_busy_i, div_done;
  logic [31:0] div_result;
  logic        div_ovf, div_unf, div_dvz, div_inv;

  logic        div_inflight;
  logic [31:0] div_st_hold;      // ST as it was when the divide was issued

  // Numerator is D, denominator is A: MAME evaluates f2u(u2f(m_d) / u2f(m_a)).
  fp_div #(.FLUSH_DENORM_IN(FLUSH_DENORM_IN)) u_div (
    .clk(clk), .rst_n(rst_n),
    .in_valid(div_start), .a(reg_d), .b(reg_a),
    .busy(div_busy_i), .out_valid(div_done), .result(div_result),
    .overflow(div_ovf), .underflow(div_unf),
    .div_by_zero(div_dvz), .invalid(div_inv)
  );

  assign div_start = in_valid & (op == mb86233_pkg::ALU_FDVD) & ~div_inflight & ~div_busy_i;

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      div_inflight <= 1'b0;
      div_st_hold  <= 32'd0;
    end else begin
      if (div_start) begin
        div_inflight <= 1'b1;
        div_st_hold  <= st_in;
      end else if (div_done) begin
        div_inflight <= 1'b0;
      end
    end
  end

  // (MAME's flag model never sets OVD, UND or DVZD: the units' exception outputs had no destination and are gone.)
  tgp_fp_mul #(.FLUSH_DENORM_IN(FLUSH_DENORM_IN)) u_mul (
    .clk(clk), .rst_n(rst_n), .in_valid(in_valid), .a(reg_a), .b(reg_b), .result(mul_result)
  );

  tgp_fp_add #(.FLUSH_DENORM_IN(FLUSH_DENORM_IN)) u_add (
    .clk(clk), .rst_n(rst_n), .in_valid(in_valid), .a(add_a), .b(add_b), .sub(add_sub), .result(add_result)
  );

  // ------------------------------------------------------------------
  // cxfd — float(int32(D))
  // ------------------------------------------------------------------

  // (openfpga-model1, 2026-11-26) ONE shifter for the four that stood here (int to float, float to fixed,
  // shift left, shift right): 64 bits to the left by up to 63; what each takes of it is said where it is used.
  logic [63:0] sh_in, sh_out;
  logic [5:0]  sh_amt;
  logic [31:0] cxf_mag;
  logic        cxf_sign;

  // Negating 0x80000000 in 32 bits yields 0x80000000, which is the correct
  // magnitude 2^31. No special case needed.
  assign cxf_sign = reg_d[31];
  assign cxf_mag  = reg_d[31] ? (~reg_d + 32'd1) : reg_d;

  logic [5:0] cxf_lzc;
  always_comb begin
    cxf_lzc = 6'd32;
    for (int i = 0; i < 32; i++)
      if (cxf_mag[i]) cxf_lzc = 6'(31 - i);
  end

  logic [31:0] cxf_norm;
  logic [7:0]  cxf_exp;
  logic [22:0] cxf_frac;
  logic        cxf_g, cxf_s, cxf_up;
  logic [23:0] cxf_frac_rnd;
  logic [31:0] cxf_result;

  always_comb begin
    // Leading one to bit 31, so the fraction lands at [30:8].
    cxf_norm = sh_out[31:0];                    // cxf_mag << cxf_lzc
    cxf_exp  = 8'd127 + 8'd31 - 8'(cxf_lzc);
    cxf_frac = cxf_norm[30:8];
    cxf_g    = cxf_norm[7];
    cxf_s    = |cxf_norm[6:0];
    // Round to nearest, ties to even — the host FPU default that MAME's
    // f2u(s32) inherits.
    cxf_up       = cxf_g & (cxf_s | cxf_frac[0]);
    cxf_frac_rnd = {1'b0, cxf_frac} + {23'd0, cxf_up};

    if (cxf_mag == 32'd0)
      cxf_result = 32'd0;                       // float(0) is +0, never -0
    else if (cxf_frac_rnd[23])
      cxf_result = {cxf_sign, cxf_exp + 8'd1, 23'd0};
    else
      cxf_result = {cxf_sign, cxf_exp, cxf_frac_rnd[22:0]};
  end

  // ------------------------------------------------------------------
  // cfxd — int32(D), rounding per M[2:1]
  // ------------------------------------------------------------------
  //
  // Modes are MAME's, and mode 0 is C's roundf: half away from zero, NOT the
  // half-to-even the FP units use for their own rounding. Getting these two
  // confused is the obvious way to be off by one ULP on .5 boundaries.
  //
  //   0 roundf   1 ceilf   2 floorf   3 C cast (truncate toward zero)

  logic [1:0]  cfx_mode;
  logic        cfx_sign;
  logic [7:0]  cfx_exp;
  logic [23:0] cfx_sig;
  logic signed [9:0] cfx_e;

  assign cfx_mode = m[2:1];
  assign cfx_sign = reg_d[31];
  assign cfx_exp  = reg_d[30:23];
  assign cfx_sig  = {1'b1, reg_d[22:0]};
  assign cfx_e    = $signed({2'b00, cfx_exp}) - 10'sd127;

  // Q32.32: q = sig << (e + 9) puts the integer part in q[63:32] and the
  // fraction in q[31:0]. e+9 spans 0..40 for every input that can produce an
  // in-range int32, so one 64-bit left shift covers the whole domain.
  logic signed [9:0] cfx_shl;
  logic [63:0]       cfx_q;
  logic              cfx_tiny;      // |D| < 2^-9: integer part 0, fraction set

  assign cfx_shl  = cfx_e + 10'sd9;
  assign cfx_tiny = (cfx_shl < 10'sd0);

  always_comb begin
    if (cfx_tiny) cfx_q = 64'd0;
    else          cfx_q = sh_out;               // {40'd0, cfx_sig} << cfx_shl[5:0]
  end

  logic [31:0] cfx_int;
  logic        cfx_half, cfx_freq;

  assign cfx_int  = cfx_q[63:32];
  assign cfx_half = cfx_q[31];                       // fraction >= 0.5
  assign cfx_freq = (|cfx_q[31:0]) | cfx_tiny;       // fraction != 0

  logic cfx_bump;
  always_comb begin
    unique case (cfx_mode)
      2'd0: cfx_bump = cfx_half;                     // half away from zero
      2'd1: cfx_bump = cfx_freq & ~cfx_sign;         // ceil: up only if +ve
      2'd2: cfx_bump = cfx_freq &  cfx_sign;         // floor: away only if -ve
      2'd3: cfx_bump = 1'b0;                         // truncate toward zero
    endcase
  end

  logic [31:0] cfx_mag, cfx_result;
  assign cfx_mag = cfx_int + {31'd0, cfx_bump};

  // exp==0 covers zero and denormals. Denormals are out of scope for the same
  // reason they are in fp_add/fp_mul, and are skipped by the harness.
  always_comb begin
    if (cfx_exp == 8'd0) cfx_result = 32'd0;
    else                 cfx_result = cfx_sign ? (~cfx_mag + 32'd1) : cfx_mag;
  end

  // ------------------------------------------------------------------
  // integer / logical / shift
  // ------------------------------------------------------------------
  //
  // SFT is a u8 but MAME evaluates `m_d >> m_sft` directly, which is undefined
  // in C++ above 31 and masks to 5 bits on x86. Model the x86 behaviour; the
  // harness constrains SFT to 0-31 rather than chase undefined behaviour.
  logic [4:0] shamt;
  assign shamt = sft[4:0];

  // ONE LEFT SHIFTER AND ONE RIGHT SHIFTER FOR ALL FOUR SHIFT OPCODES.
  //
  // They were four separate expressions in four case arms -- and two of them,
  // LSLD and ASLD, were BYTE-IDENTICAL. Quartus does not share logic across
  // case arms, so that built four 32-bit barrel shifters where one pair does.
  // 1,019 combinational ALUTs against 194 registers is what that looks like.
  //
  // The arithmetic right shift is the logical one plus a sign fill, which is a
  // MASK and not a shifter: `32'hffffffff >> shamt` has a constant operand and
  // reduces to a decoder. MAME keeps LSLD and ASLD as separate cases computing
  // identical expressions, and the RESULT is still identical -- this changes
  // how it is built, not what it produces. tb_mb86233_alu's 2,170,388 cases
  // against MAME say so.
  wire [31:0] shl_res  = sh_out[31:0];          // reg_d << shamt
  // a shift to the right by s is the upper half of the (sign-)extended word shifted left by 32 - s
  wire [31:0] shr_res  = sh_out[63:32];
  always_comb begin
    unique case (op)
      mb86233_pkg::ALU_CXFD: begin sh_in = {32'd0, cxf_mag};          sh_amt = cxf_lzc; end
      mb86233_pkg::ALU_CFXD: begin sh_in = {40'd0, cfx_sig};          sh_amt = cfx_shl[5:0]; end
      mb86233_pkg::ALU_LSRD: begin sh_in = {32'd0, reg_d};            sh_amt = 6'd32 - {1'b0, shamt}; end
      mb86233_pkg::ALU_ASRD: begin sh_in = {{32{reg_d[31]}}, reg_d};  sh_amt = 6'd32 - {1'b0, shamt}; end
      default:               begin sh_in = {32'd0, reg_d};            sh_amt = {1'b0, shamt}; end
    endcase
  end
  assign sh_out = sh_in << sh_amt;

  // ONE ADDER FOR ADDD AND SUBD: d + (a or ~a) + carry, where two 32-bit
  // adders were built. The Model 2 core's R952 (sega-model2-mister e68e238)
  // on its copy of this ALU; the shifters here were already shared.
  wire        i_sub = (op == mb86233_pkg::ALU_SUBD);
  wire [31:0] i_sum = reg_d + (i_sub ? ~reg_a : reg_a) + {31'd0, i_sub};

  logic [31:0] int_result;
  always_comb begin
    unique case (op)
      mb86233_pkg::ALU_ANDD: int_result = reg_d & reg_a;
      mb86233_pkg::ALU_ORAD: int_result = reg_d | reg_a;
      mb86233_pkg::ALU_EORD: int_result = reg_d ^ reg_a;
      mb86233_pkg::ALU_NOTD: int_result = ~reg_d;
      mb86233_pkg::ALU_ADDD: int_result = i_sum;    // reg_d + reg_a
      mb86233_pkg::ALU_SUBD: int_result = i_sum;    // reg_d - reg_a
      mb86233_pkg::ALU_LSRD: int_result = shr_res;
      // asld and lsld are the same operation on the bit pattern -- MAME keeps
      // them as separate cases computing identical expressions, and now they
      // share the one shifter instead of building two.
      mb86233_pkg::ALU_LSLD: int_result = shl_res;
      mb86233_pkg::ALU_ASLD: int_result = shl_res;
      mb86233_pkg::ALU_ASRD: int_result = shr_res;
      mb86233_pkg::ALU_CXFD: int_result = cxf_result;
      mb86233_pkg::ALU_CFXD: int_result = cfx_result;
      // Results that need no arithmetic unit at all - the bit ops. They had a
      // 32-bit lane of their own (pbit) through the five-stage pipe beside
      // pint; r1 read pbit only for SRC_BIT ops and pint only for SRC_INT ops,
      // and the two op sets are disjoint, so one lane carries both. 160
      // registers fewer, every result the same: the Model 2 core's R952
      // (sega-model2-mister f92030c) on its copy of this ALU.
      mb86233_pkg::ALU_FABD: int_result = reg_d & 32'h7fffffff;
      // fned leaves +0 alone rather than producing -0: MAME writes
      // `m_d ? m_d ^ 0x80000000 : 0`, so the test is on the whole word.
      mb86233_pkg::ALU_FNED: int_result = (reg_d != 32'd0) ? (reg_d ^ 32'h80000000) : 32'd0;
      mb86233_pkg::ALU_FSPD: int_result = reg_p;
      default:  int_result = 32'd0;
    endcase
  end

  // Which source supplies r1 (the D-bound result) for this op.
  typedef enum logic [1:0] { SRC_INT, SRC_BIT, SRC_ADD, SRC_NONE } r1_src_e;
  r1_src_e r1_src;

  always_comb begin
    unique case (op)
      mb86233_pkg::ALU_FCPD, mb86233_pkg::ALU_FADD, mb86233_pkg::ALU_FSBD,
      mb86233_pkg::ALU_FMSD, mb86233_pkg::ALU_FMRD, mb86233_pkg::ALU_FSMD,
      mb86233_pkg::ALU_BAPA, mb86233_pkg::ALU_BSPA:            r1_src = SRC_ADD;
      mb86233_pkg::ALU_FABD, mb86233_pkg::ALU_FNED, mb86233_pkg::ALU_FSPD:  r1_src = SRC_BIT;
      mb86233_pkg::ALU_ANDD, mb86233_pkg::ALU_ORAD, mb86233_pkg::ALU_EORD, mb86233_pkg::ALU_NOTD,
      mb86233_pkg::ALU_ADDD, mb86233_pkg::ALU_SUBD,
      mb86233_pkg::ALU_LSRD, mb86233_pkg::ALU_LSLD, mb86233_pkg::ALU_ASRD, mb86233_pkg::ALU_ASLD,
      mb86233_pkg::ALU_CXFD, mb86233_pkg::ALU_CFXD:            r1_src = SRC_INT;
      default:                       r1_src = SRC_NONE;
    endcase
  end

  // ==================================================================
  // Stage 1 — the non-FP results registered once, to meet tgp_fp_add / tgp_fp_mul
  // ==================================================================

  // (openfpga-model1, 2026-11-29) ONE stage, for every op: the FP units answer in the clock after in_valid, so the
  // integer results and what the final stage needs are registered once (it was a five-deep line, with R774's jump
  // for the short ops, built for the 4-stage FP units).
  logic        s2_valid, s2_xv;
  logic [4:0]  s2_op;
  logic [31:0] s2_int, s2_st;
  r1_src_e     s2_src;
  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      s2_valid <= 1'b0; s2_op <= 5'd0; s2_xv <= 1'b0;
    end else begin
      s2_valid <= in_valid;
      if (in_valid) begin                      // held until the next op
        s2_op  <= op;            s2_int <= int_result;
        s2_st  <= st_in;         s2_src <= r1_src;
        s2_xv  <= xfer_d_valid;
      end
    end
  end

  // ==================================================================
  // Stage 2 — result select, flags, write arbitration
  // ==================================================================

  logic [31:0] r1;
  always_comb begin
    unique case (s2_src)
      SRC_ADD:  r1 = add_result;
      SRC_BIT:  r1 = s2_int;               // the bit ops ride pint (R952)
      SRC_INT:  r1 = s2_int;
      SRC_NONE: r1 = 32'd0;
    endcase
  end

  // Flags. Only ZRD and SGD are ever set; CPD/OVD/DVZD sit in the mask so they
  // are cleared and never restored. stset_set_sz_int and _fp differ only in
  // whether the sign bit alone counts as nonzero.
  // Divide result flags. Computed from the ST captured when the divide was
  // issued, not the current one: ST can move on during the ~29 cycles it runs.
  // fdvd is an FP op, so this is stset_set_sz_fp.
  logic        div_flag_zero;
  logic [31:0] div_st_set, div_st_next;
  always_comb begin
    div_flag_zero = ((div_result & 32'h7fffffff) == 32'd0);
    if (div_flag_zero)       div_st_set = 32'd1 << mb86233_pkg::F_ZRD;
    else if (div_result[31]) div_st_set = 32'd1 << mb86233_pkg::F_SGD;
    else                     div_st_set = 32'd0;
    div_st_next = (div_st_hold
                   & ~mb86233_pkg::alu_st_mask(mb86233_pkg::ALU_FDVD))
                | div_st_set;
  end

  logic        flag_zero;
  logic [31:0] st_set, st_mask, st_next;

  always_comb begin
    if (mb86233_pkg::alu_flags_int(s2_op)) flag_zero = (r1 == 32'd0);
    else                      flag_zero = ((r1 & 32'h7fffffff) == 32'd0);

    // Both the mask and the set value must be suppressed for ops that never
    // reach alu_update_st. Gating only the mask still ORs ZRD in — a zeroed r1
    // reads as "result was zero" — so nop, fml and every undecoded opcode
    // would set ZRD on an instruction MAME leaves ST completely alone for.
    if (!mb86233_pkg::alu_touches_st(s2_op)) st_set = 32'd0;
    else if (flag_zero)         st_set = 32'd1 << mb86233_pkg::F_ZRD;
    else if (r1[31])            st_set = 32'd1 << mb86233_pkg::F_SGD;
    else                        st_set = 32'd0;

    st_mask = mb86233_pkg::alu_st_mask(s2_op);
    st_next = (s2_st & ~st_mask) | st_set;
  end

  // Write-priority arbitration, from MAME's own comment: with two writes to
  // one register in a single instruction, transfers beat integer ops but FP
  // ops beat transfers. Attributed to the FP ALU taking more than one cycle.
  // Software depends on it; do not simplify it into a single priority.
  logic alu_d_fp, alu_d_int, alu_d_any;
  assign alu_d_fp  = mb86233_pkg::alu_is_fp_d(s2_op);
  assign alu_d_int = mb86233_pkg::alu_is_int_d(s2_op);
  assign alu_d_any = alu_d_fp | alu_d_int;

  logic fdvd;
  assign fdvd = (s2_op == mb86233_pkg::ALU_FDVD);

  // (2026-11-29) what the op writes; the core writes it when the instruction retires (after the transfer, MAME's
  // order for the floating-point results; an integer result loses D to a transfer to D). A divide's result and ST
  // come from the divider, which holds them.
  assign d_out     = fdvd ? div_result : r1;
  assign d_wr      = alu_d_fp ? fp_post_en : (alu_d_int & ~s2_xv);
  assign p_out     = mul_result;
  assign p_wr      = mb86233_pkg::alu_writes_p(s2_op) & fp_post_en;
  assign st_out    = fdvd ? div_st_next : st_next;
  // ST: alu_post_1 for the integer ops, alu_post_2 (only for lab and ld/mov) for the others
  assign st_wr     = mb86233_pkg::alu_touches_st(s2_op) & (alu_d_int | fp_post_en);
  assign out_valid = div_done | (s2_valid & ~fdvd);

endmodule
