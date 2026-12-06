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
//   src/devices/cpu/mb86233/mb86233.cpp   (execute_run)
//   SPDX-License-Identifier: BSD-3-Clause
//   Copyright-holders: Olivier Galibert
//
// That BSD-3-Clause attribution must be retained. See THIRD-PARTY.md.
//
// Fujitsu MB86233 "TGP" — top level
//
// Ties together the ten verified blocks and adds the one thing none of them
// has: sequencing. Each instruction is fetched, then executed as a short
// sequence of memory accesses, then retired.
//
// TIMING IS NOT MAME'S. MAME executes an instruction atomically and charges
// cycles afterwards; this is a multi-cycle FSM. What must match is the
// architectural state after each instruction retires, not the cycle it happens
// on. The TGP retires ~5.3 M instructions/sec against a 50 MHz fabric, so a
// handful of cycles per instruction is free — docs/m0-mb86233-spike.md says
// explicitly not to pipeline for speed.
//
// STALLS. MAME models an incomplete external access as `m_stall` plus
// `goto do_stall`, which resets PC to ppc and re-executes the whole
// instruction. Here the FSM simply waits in the access state, which reaches the
// same architectural result without re-running the ALU. The distinction is
// invisible to the lockstep comparison because nothing is retired until the
// access completes.
//
// fdvd is the same problem in a different place: fp_div is a 29-cycle iterative
// block with a busy handshake while mb86233_alu is fixed-latency-2. The FSM
// waits for it in S_DIV rather than the ALU pretending to be variable-latency.

`timescale 1ns/1ps

module mb86233_core (
  input  logic        clk,
  input  logic        rst_n,

  // Program space: 32-bit words, synchronous read, data valid the cycle after
  // addr. Model 1 maps 0x000-0x7ff of microcode ROM here.
  output logic [15:0] prog_addr,
  input  logic [31:0] prog_rdata,

  // IO space (copro_io_map): the board's sincos/atan/inv/isqrt accelerators.
  // Not memory, and not internal — always external, always able to stall.
  output logic [15:0] io_addr,
  output logic        io_rd,
  output logic        io_wr,
  output logic [31:0] io_wdata,
  input  logic [31:0] io_rdata,
  input  logic        io_ack,

  // Data-space external endpoints, forwarded from mb86233_mem: the input FIFO
  // at 0x0100 and the output FIFO at 0x0400.
  output logic        fifo_rd,
  output logic        fifo_wr,
  output logic [31:0] fifo_wdata,
  input  logic [31:0] fifo_rdata,
  input  logic        fifo_ack,
  output logic        fifo_done,      // (2026-11-29) a FIFO access completes in this clock (m1_tgp: the next is new)

  input  logic [3:0]  gpio,

  // Retire strobe and PC, for the lockstep harness and for tracing.
  output logic        retire,
  output logic [15:0] retire_pc,
  output logic        unimplemented,

  // Architectural state, exposed for the lockstep bridge. M0 exit criterion 2
  // compares every architecturally visible register every instruction, so this
  // is not debug scaffolding — it is the interface that criterion is checked
  // through.
  output logic [31:0] dbg_a,
  output logic [31:0] dbg_b,
  output logic [31:0] dbg_d,
  output logic [31:0] dbg_p,
  output logic [31:0] dbg_st,
  output logic [15:0] dbg_m,
  // Data-memory write port, for the lockstep bridge. Registers alone cannot
  // localise a store/load divergence — you see the wrong value arrive without
  // seeing where it was written.
  output logic [16:0] dbg_mem_addr,
  output logic [31:0] dbg_mem_wdata,
  output logic        dbg_mem_we,
  output logic        dbg_mem_re,
  output logic [31:0] dbg_mem_rdata,
  output logic [7:0]  dbg_c0,
  output logic [7:0]  dbg_c1,
  output logic [7:0]  dbg_rep
);

  // ==================================================================
  // Decode
  // ==================================================================

  logic [31:0] ir;                 // latched instruction

  logic        d_lab, d_ldmov, d_stm, d_lipl, d_repgrp, d_ldi, d_branch, d_unimpl;
  // The Model 2 core's R771-R774 (sega-model2-mister 757ede8b) and R778
  // (e75a2cd0), ported 2026-10-29: see findings, "the crawl".
  logic        d_noalu;            // R771: the op writes no D, no P, no ST
  logic        ret_now;            // R773: an instruction retires this cycle
  logic        pf_load;            // R772: load ir and the decode from the prefetch
  logic [8:0]  d_r1, d_r2;
  logic [4:0]  d_alu;
  logic [2:0]  d_sub, d_op7;
  logic [4:0]  d_cond;
  logic [2:0]  d_bsub;
  logic [15:0] d_bdata;
  logic        d_binv;
  logic [5:0]  d_ldireg;
  logic [31:0] d_ldival;
  logic [1:0]  d_lsel;
  logic [31:0] d_lval;
  logic [23:0] d_lpimm;
  logic [2:0]  d_fsub;
  logic        d_clra, d_clrb, d_clrd, d_repreg;
  logic [7:0]  d_repimm;
  logic [2:0]  d_stmsub;
  logic [15:0] d_stmm;

  // THE DECODE IS REGISTERED, AND IT DECODES prog_rdata NOT ir.
  //
  // ir fans out through this combinational decoder into the state machine, the
  // register file, the AGU and the ALU, and at clk_3d 57.143 every one of those
  // destinations sits at about the same delay. Fixing them one at a time moves
  // the violation sideways rather than closing it -- measured twice:
  //   ir[20] -> state.S_LABB            -0.305   fixed by registering d_lab
  //   ir[20] -> mb86233_regs|x...       -0.343   the very next destination
  // Same source, same delay, different endpoint. So the fix belongs at the
  // source.
  //
  // IT COSTS NO EXTRA CYCLE. ir is latched in S_FETCH_W and first used in
  // S_DECODE, so decoding prog_rdata -- the value about to become ir -- and
  // registering the result on the same edge puts the decode in a cycle that was
  // already just waiting for the fetch. Every consumer sees a registered decode
  // from S_DECODE onward, and `ir -> decode -> anything` leaves every path at
  // once.
  logic c_lab;
  logic c_ldmov;
  logic c_stm;
  logic c_lipl;
  logic c_repgrp;
  logic c_ldi;
  logic c_branch;
  logic c_unimpl;
  logic [8:0] c_r1;
  logic [8:0] c_r2;
  logic [4:0] c_alu;
  logic [2:0] c_sub;
  logic [2:0] c_op7;
  logic [4:0] c_cond;
  logic [2:0] c_bsub;
  logic [15:0] c_bdata;
  logic c_binv;
  logic [5:0] c_ldireg;
  logic [31:0] c_ldival;
  logic [1:0] c_lsel;
  logic [31:0] c_lval;
  logic [23:0] c_lpimm;
  logic [2:0] c_fsub;
  logic c_clra;
  logic c_clrb;
  logic c_clrd;
  logic c_repreg;
  logic [7:0] c_repimm;
  logic [2:0] c_stmsub;
  logic [15:0] c_stmm;

  mb86233_dec u_dec (
    .opcode(prog_rdata),
    .is_lab(c_lab), .is_ldmov(c_ldmov), .is_stm(c_stm), .is_lipl(c_lipl),
    .is_rep_grp(c_repgrp), .is_ldi(c_ldi), .is_branch(c_branch),
    .unimplemented(c_unimpl),
    .r1(c_r1), .r2(c_r2), .alu(c_alu), .sub_op(c_sub), .op7_sub(c_op7),
    .br_cond(c_cond), .br_subtype(c_bsub), .br_data(c_bdata), .br_invert(c_binv),
    .ldi_reg(c_ldireg), .ldi_val(c_ldival),
    .lipl_sel(c_lsel), .lipl_val(c_lval), .lipl_p_imm(c_lpimm),
    .f_sub(c_fsub), .f_clr_a(c_clra), .f_clr_b(c_clrb), .f_clr_d(c_clrd),
    .f_rep_from_reg(c_repreg), .f_rep_imm(c_repimm),
    .stm_sub(c_stmsub), .stm_m(c_stmm)
  );

  logic [1:0] x_src_sp, x_dst_sp, x_lab_b_sp;
  logic       x_src_reg, x_dst_reg, x_src_bank, x_dst_bank;
  logic       x_src_200, x_dst_200, x_src_r2, x_dst_r2;
  logic       x_lab2, x_lab_a200, x_lab_b200, x_unimpl;

  mb86233_xfer u_xfer (
    .is_lab(d_lab), .is_ldmov(d_ldmov), .sub_op(d_sub), .op7_sub(d_op7),
    .src_space(x_src_sp), .src_is_reg(x_src_reg), .src_bank(x_src_bank),
    .src_add200(x_src_200), .src_use_r2(x_src_r2),
    .dst_space(x_dst_sp), .dst_is_reg(x_dst_reg), .dst_bank(x_dst_bank),
    .dst_add200(x_dst_200), .dst_use_r2(x_dst_r2),
    .lab_two_reads(x_lab2), .lab_b_space(x_lab_b_sp),
    .lab_a_add200(x_lab_a200), .lab_b_add200(x_lab_b200),
    .unimplemented(x_unimpl)
  );

  // ==================================================================
  // Register file, sequencer, AGU
  // ==================================================================

  logic [31:0] reg_a, reg_b, reg_d, reg_p;
  logic [15:0] b0, b1, x0, x1, i0, i1, vsmr, mask;
  logic [7:0]  sft;
  logic [7:0]  seq_c0, seq_c1, seq_rep;
  logic        seq_zc0, seq_zc1;

  logic        rf_wr_en;
  logic [5:0]  rf_wr_addr;
  logic [31:0] rf_wr_data;
  logic [5:0]  rf_rd_addr;
  logic [31:0] rf_rd_data;
  logic        rf_rd_unimpl, rf_wr_unimpl;
  logic        c0_we, c1_we;
  logic [7:0]  c0_wd, c1_wd;

  logic        clr_a_now, clr_b_now, clr_d_now;
  logic        alu_d_we, alu_p_we;
  logic [31:0] alu_d_val, alu_p_val;
  logic        agu_x0_we, agu_x1_we;
  logic [15:0] agu_x_next;

  mb86233_regs u_regs (
    .clk(clk), .rst_n(rst_n),
    .rd_addr(rf_rd_addr), .rd_data(rf_rd_data), .rd_unimpl(rf_rd_unimpl),
    .wr_en(rf_wr_en), .wr_addr(rf_wr_addr), .wr_data(rf_wr_data),
    .wr_unimpl(rf_wr_unimpl),
    .alu_d_we(alu_d_we), .alu_d(alu_d_val),
    .alu_p_we(alu_p_we), .alu_p(alu_p_val),
    .agu_x0_we(agu_x0_we), .agu_x0(agu_x_next),
    .agu_x1_we(agu_x1_we), .agu_x1(agu_x_next),
    .clr_a(clr_a_now), .clr_b(clr_b_now), .clr_d(clr_d_now),
    .c0_we(c0_we), .c0_wd(c0_wd), .c1_we(c1_we), .c1_wd(c1_wd),
    .c0(seq_c0), .c1(seq_c1),
    .reg_a(reg_a), .reg_b(reg_b), .reg_d(reg_d), .reg_p(reg_p),
    .b0(b0), .b1(b1), .x0(x0), .x1(x1), .i0(i0), .i1(i1),
    .vsmr(vsmr), .sft(sft), .mask(mask)
  );

  // M is NOT the MASK register. write_reg(0x3c) sets m_mask; m_m is written
  // only by the stm instruction (0x0d sub-op 5), and cfxd reads its rounding
  // mode from (m_m >> 1) & 3. Wiring MASK here instead makes every cfxd use
  // whatever an unrelated register write last left behind.
  logic [15:0] reg_m;

  // The status word. Only ZRD/SGD come from the ALU and only ZC0/ZC1 from the
  // sequencer, so ST is assembled here rather than owned by either.
  logic [31:0] st;
  logic [31:0] alu_st_out;

  logic        seq_valid, seq_stall;
  logic [15:0] seq_next_pc;        // where the sequencer goes when this instruction retires
  logic [15:0] seq_pc;
  logic        seq_cond_passed, seq_unimpl;
  logic [15:0] seq_branch_val;
  logic        seq_is_rep;
  logic [7:0]  seq_rep_count;

  mb86233_seq u_seq (
    .clk(clk), .rst_n(rst_n),
    .in_valid(seq_valid),
    .is_branch(d_branch), .cond(d_cond), .subtype(d_bsub),
    .data(d_bdata), .invert(d_binv),
    .branch_val(seq_branch_val),
    .is_rep(seq_is_rep), .rep_count(seq_rep_count),
    .stall(seq_stall),
    .gpio(gpio), .st_in(st),
    .c0_we(c0_we), .c0_wd(c0_wd), .c1_we(c1_we), .c1_wd(c1_wd),
    .pc(seq_pc), .c0(seq_c0), .c1(seq_c1), .rep(seq_rep),
    .zc0(seq_zc0), .zc1(seq_zc1),
    .cond_passed(seq_cond_passed), .unimplemented(seq_unimpl),
    .next_pc_o(seq_next_pc)
  );

  // ST IS AN ARCHITECTURAL REGISTER, NOT A COMBINATIONAL VIEW OF THE ALU.
  //
  // This used to be `assign st = {seq_zc1, seq_zc0, alu_st_out[29:0]}`, and
  // alu_st_out is combinational — `(s2_st & ~st_mask) | st_set`, where s2_st is
  // st_in pipelined through ALU_LAT stages. So ST was carried in the ALU's
  // pipeline registers and RECOMPUTED for whatever instruction happened to be in
  // the ALU. A conditional branch immediately after an ALU op therefore read a
  // corrupted ST.
  //
  // Found by `make tgp_trace` in the coprocessor's command-dispatch loop:
  //
  //   0048: subd       d=00000000  st=c0000002  zrd=1    correct
  //   0049: brif !zrd  d=00000000  st=c0000008  zrd=0    ST changed under it
  //
  // subd sets ZRD on its zero result; the branch then cleared ZRD and set SGD
  // before the condition was evaluated, so `!zrd` read true and the TGP spun in
  // the loop forever — 41 iterations against the reference's one, which is why
  // the coprocessor never got past dispatch and never wrote a result.
  //
  // MAME keeps m_st as state and updates it exactly once per instruction:
  //   mb86233.cpp:201  m_st = F_ZRC|F_ZRD|F_ZX0|F_ZX1|F_ZX2|F_ZC0|F_ZC1;
  //   mb86233.cpp:499  m_st = (m_st & ~m_alu_stmask) | m_alu_stset;
  // That is what this now is. alu_out_valid marks the one cycle an ALU result
  // retires, so flags update then and hold otherwise.
  //
  // ZC0/ZC1 (bits 31/30) stay with the sequencer, which owns the loop counters —
  // see its header. Only bits 29:0 live here.
  //
  // Reset value is MAME's, minus the two the sequencer owns:
  //   F_ZRC(0) | F_ZRD(1) | F_ZX0(27) | F_ZX1(28) | F_ZX2(29) = 0x38000003
  // ST's bits 29:0 (written with the ALU's result when an instruction retires - see the ALU below); ZC0/ZC1
  // (bits 31/30) stay with the sequencer, which owns the loop counters. Reset value: MAME's, minus those two.
  logic [29:0] st_hold;
  assign st = {seq_zc1, seq_zc0, st_hold};

  // The AGU is shared between the two transfer sides, so it is driven from the
  // FSM's current step rather than hardwired to one of them.
  logic [8:0]  agu_r;
  logic        agu_bank;
  logic [16:0] agu_ea;
  logic        agu_x0_we_raw, agu_x1_we_raw;
  logic        agu_post_en;      // only apply the post-increment once, on use

  mb86233_agu u_agu (
    .r(agu_r), .bank(agu_bank),
    .b0(b0), .x0(x0), .i0(i0), .b1(b1), .x1(x1), .i1(i1),
    .vsmr(vsmr), .add_0x200(1'b0), .wrap16(1'b0),
    .ea(agu_ea), .x_next(agu_x_next),
    .x0_we(agu_x0_we_raw), .x1_we(agu_x1_we_raw)
  );

  // (2026-11-29) MAME does ea_post and then write_reg (mov mem,reg), so a move into the index register that the
  // same access steps keeps the moved value: the step is dropped then. (mb86233_regs lets the step win; the two
  // meet only since the new sequencing, when a FIFO or io read completes into x0/x1.)
  // Decided from the instruction, not from the clock's register write: a mov into the source's own index register
  // (x0 for bank 0, x1 for bank 1) never steps it - the moved value is the result either way.
  wire no_step = d_ldmov && x_dst_reg && (d_r2[5:0] == (x_src_bank ? 6'h03 : 6'h02));
  assign agu_x0_we = agu_post_en & agu_x0_we_raw & ~no_step;
  assign agu_x1_we = agu_post_en & agu_x1_we_raw & ~no_step;

  // ==================================================================
  // Data memory
  // ==================================================================

  logic        mem_sel_ram0, mem_sel_ram1, mem_sel_fin, mem_sel_fout, mem_unmapped;
  logic        mem_req, mem_we;
  logic [16:0] mem_addr;
  logic [31:0] mem_wdata, mem_rdata;
  logic        mem_stall;

  mb86233_mem u_mem (
    .clk(clk), .rst_n(rst_n),
    .req(mem_req), .we(mem_we), .addr(mem_addr), .wdata(mem_wdata),
    .rdata(mem_rdata), .stall(mem_stall),
    .ext_rd(fifo_rd), .ext_wr(fifo_wr), .ext_wdata(fifo_wdata),
    .ext_rdata(fifo_rdata), .ext_ack(fifo_ack),
    // Decode visibility, unused here but named rather than left empty: an
    // unmapped data access is a real condition the lockstep harness watches for.
    .sel_ram0(mem_sel_ram0), .sel_ram1(mem_sel_ram1),
    .sel_fifo_in(mem_sel_fin), .sel_fifo_out(mem_sel_fout),
    .unmapped(mem_unmapped)
  );

  // ==================================================================
  // ALU
  // ==================================================================

  // (openfpga-model1, 2026-11-29) THE ALU STARTS IN THE INSTRUCTION'S FIRST CLOCK, FROM THE LIVE REGISTERS, and
  // its result is WRITTEN WHEN THE INSTRUCTION RETIRES. In the first clock nothing of this instruction has been
  // written yet, so the operands are what MAME's alu_pre sees (the pre_a/pre_b/pre_d/pre_p snapshot of S_DECODE is
  // gone with S_DECODE). mb86233_alu holds its result from the clock after the start until the next start, and
  // writing it at the retire puts it after every write of the transfer, which is MAME's order for the floating-point
  // results (alu_post_2 after the transfer). The integer results come before the transfer in MAME (alu_post_1):
  // where that matters - a transfer to D with an integer op - the ALU does not write D (xfer_d_valid) and the
  // transfer's value stays. ST takes the ALU's flags at the retire too; nothing else writes its bits 29:0.
  logic        alu_in_valid, alu_out_valid;
  logic        alu_d_wr, alu_p_wr, alu_st_wr;
  logic        xfer_d_valid;
  logic        alu_wb;                 // the retire writes the ALU's result

  mb86233_alu u_alu (
    .clk(clk), .rst_n(rst_n),
    .in_valid(alu_in_valid), .op(d_alu),
    .reg_a(reg_a), .reg_b(reg_b), .reg_d(reg_d), .reg_p(reg_p),
    .sft(sft), .m(reg_m), .st_in(st),
    .xfer_d_valid(xfer_d_valid),
    // lab and ld/mov reach alu_post_2; the 0x0f group does not.
    .fp_post_en(d_lab | d_ldmov),
    .out_valid(alu_out_valid),
    .d_out(alu_d_val), .d_wr(alu_d_wr),
    .p_out(alu_p_val), .p_wr(alu_p_wr),
    .st_out(alu_st_out), .st_wr(alu_st_wr)
  );
  assign alu_d_we = alu_wb & alu_d_wr;
  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n)                   st_hold <= 30'h3800_0003;
    else if (alu_wb && alu_st_wr) st_hold <= alu_st_out[29:0];
  end
  assign alu_p_we = alu_wb & alu_p_wr;
  // A transfer to D: with an integer op the transfer's value is D's (MAME writes the integer result first).
  assign xfer_d_valid = d_ldmov & x_dst_reg & (d_r2[5:0] == 6'h19);

  // The ALU runs for lab and ld/mov with an op (MAME's alu_pre and alu_post_1/2 of cases 0x00 and 0x07), and for
  // the 0x0f group's INTEGER ops only: that group never calls alu_post_2, so its floating-point ops change
  // nothing, and its rep jumps past alu_post_1 (`goto rep_start`), so a rep's op changes nothing either.
  logic alu_active;
  assign alu_active = ((d_lab | d_ldmov) & ~d_noalu)
                    | (d_repgrp & (d_fsub != 3'd2) & mb86233_pkg::alu_is_int_d(d_alu));

  // ==================================================================
  // FSM
  // ==================================================================

  // (openfpga-model1, 2026-11-29) NEW SEQUENCING, for speed: the MiSTer core's FSM needed 6.8 clocks an instruction
  // (5.9 M instructions a second at 40 MHz; MAME runs the chip at one instruction a clock of 40 MHz, and the V60
  // waited for the coprocessor far longer than on the board - Virtua Racing's test entry fell into a race of the
  // game's own code). Now:
  //   - no S_DECODE: the instruction is dispatched from the decode of prog_rdata in the clock that loads it;
  //   - the ALU runs beside the transfer (above);
  //   - a transfer ends in the clock its data arrives: mov reg,reg in 1 clock, mov mem,reg and a RAM-to-RAM move
  //     in 2, lab in 3 (it was 12.8);
  //   - an access of the internal RAM or of the program space post-increments its index register when it is
  //     issued (it cannot stall), which frees the one AGU for the other side in the next clock; a FIFO or io
  //     access still does it when it completes (its address must hold until then);
  //   - an instruction retires in the clock it finishes in, and the program word after the next one is read
  //     while it retires (prog_addr = next pc + 1), so a 1-clock instruction finds its successor waiting;
  //   - a taken branch reads its target in the clock it retires (no S_FETCH).
  typedef enum logic [3:0] {
    S_FETCH, S_FETCH_W,
    S_SRC, S_SRC_W, S_LABA, S_LABB_W, S_DST, S_DST_W,
    S_ALU, S_RETIRE, S_BRUL_RD, S_BRUL_W
  } state_e;

  (* syn_encoding = "one-hot" *) state_e state;
  logic   first;                       // the instruction's first clock: the ALU starts here
  logic   alu_fl;                      // the ALU's result is not there yet
  logic   alu_had;                     // the ALU ran for this instruction (its result is written at the retire)
  logic   src_pi;                      // S_SRC_W: the source's post-increment was done when it was issued
  logic   b_pi;                        // S_LABB_W: the same for lab's B read
  logic   labq;                        // S_LABA: A's word arrives now (it is written here)

  logic [31:0] src_val;                // the transfer's word, for a write that waits (FIFO, io)

  // the ALU is done for this instruction's retire
  wire alu_ready = !(first && alu_active) && !(alu_fl && !alu_out_valid);

  // Which side the AGU serves: the source (lab: A), the destination, or lab's B.
  typedef enum logic [1:0] { SD_SRC, SD_DST, SD_B } side_e;
  side_e side;
  always_comb begin
    unique case (state)
      S_SRC:            side = (x_src_reg && !d_lab) ? SD_DST : SD_SRC;
      S_SRC_W:          side = src_pi ? SD_DST : SD_SRC;
      S_LABA, S_LABB_W: side = SD_B;
      default:          side = SD_DST;
    endcase
  end
  // lab's B side reads with ea_pre_1(r2): its own field and bank 1.
  assign agu_r    = (side == SD_B)   ? d_r2
                  : (side == SD_DST) ? (x_dst_r2 ? d_r2 : d_r1)
                                     : (x_src_r2 ? d_r2 : d_r1);
  assign agu_bank = (side == SD_B)   ? 1'b1
                  : (side == SD_DST) ? x_dst_bank : x_src_bank;

  // +0x200 is applied outside the AGU because it is per-instruction-form, not an addressing mode. lab's A side
  // carries its own flag (`lab (x0+6)+0x200, $0x74` is 0x306, not 0x106 - the command FIFO).
  // (one adder: each side's address is used only while the AGU serves that side)
  wire         a200 = (side == SD_B) ? x_lab_b200 : (side == SD_DST) ? x_dst_200 : (x_src_200 || x_lab_a200);
  logic [16:0] ea_src, ea_dst, ea_b;
  assign ea_src = agu_ea + (a200 ? 17'h200 : 17'd0);
  assign ea_dst = ea_src;
  assign ea_b   = ea_src;
  // the FIFOs are the data accesses that can stall (in at 0x100 for a read, out at 0x400 for a write)
  wire src_fifo = (ea_src == 17'h00100);
  wire dst_fifo = (ea_src == 17'h00400);
  wire b_fifo   = src_fifo;

  wire src_prog = (x_src_sp == mb86233_pkg::EP_PROG) && !x_src_reg;
  wire src_none = !x_src_reg && (x_src_sp == mb86233_pkg::EP_NONE) && !d_lab;   // an unimplemented form

  // The sequencer's choice: a rep goes to pc + 1; otherwise an active repeat holds pc (the same instruction again,
  // decode kept); otherwise pc + 1 unless a branch of subtype 0-3 or 5 passed its condition (a jump).
  wire seq_rep_now = d_repgrp & (d_fsub == 3'd2);
  wire seq_taken   = d_branch & seq_cond_passed
                   & (d_bsub != 3'd4) & (d_bsub != 3'd6) & (d_bsub != 3'd7);
  wire pf_same     = !seq_rep_now && (seq_rep != 8'd1);

  // brul/bsul: bit 14 of the low half selects register over memory (MAME's `opcode & 0x4000`).
  logic brul_regform, brul_memform, brul_ea_simple;
  always_comb begin
    brul_regform   = d_branch & ((d_bsub == 3'd1) | (d_bsub == 3'd3)) &  d_bdata[14];
    brul_memform   = d_branch & ((d_bsub == 3'd1) | (d_bsub == 3'd3)) & ~d_bdata[14];
    // MAME's ea_pre_0 mode 0 (`r & 0x7f`); the microcode's two sites (0x04c5, 0x04da) use it.
    brul_ea_simple = (d_bdata[8:7] == 2'b00);
  end
  logic [15:0] brul_target;            // the target word of the memory form, read before the branch resolves

  // Where an instruction starts, from its decode: lab and ld/mov read first; the 0x0f group's integer op waits in
  // S_ALU; brul's memory form reads its target; everything else does all it does in S_RETIRE, in one clock.
  function automatic state_e dispatch(input logic lab, input logic ldmov, input logic repgrp, input logic [2:0] fsub,
                                      input logic [4:0] alu, input logic branch, input logic [2:0] bsub,
                                      input logic [15:0] bdata);
    if (branch && (bsub == 3'd1 || bsub == 3'd3) && !bdata[14] && bdata[8:7] == 2'b00) return S_BRUL_RD;
    if (lab || ldmov)                                                                  return S_SRC;
    if (repgrp && fsub != 3'd2 && mb86233_pkg::alu_is_int_d(alu))                      return S_ALU;
    return S_RETIRE;
  endfunction
  state_e disp_c, disp_d;
  assign disp_c = dispatch(c_lab, c_ldmov, c_repgrp, c_fsub, c_alu, c_branch, c_bsub, c_bdata);
  assign disp_d = dispatch(d_lab, d_ldmov, d_repgrp, d_fsub, d_alu, d_branch, d_bsub, d_bdata);

  // the transfer is over in this clock (set by the datapath below), and whether it must retire in S_RETIRE
  // instead (after a program-space source the next program word is read one clock late)
  logic mv_done;
  assign ret_now = ((state == S_RETIRE || state == S_ALU) && alu_ready)
                || (mv_done && alu_ready && !src_prog);
  assign pf_load = ret_now && !pf_same && !seq_taken;
  wire   jump    = ret_now && !pf_same && seq_taken;
  assign alu_wb  = ret_now && alu_had;

  // The program port: the fetch, a program-space source, and otherwise the word after this instruction - or, as it
  // retires, the word after the next one (or a jump's target).
  // (next_pc + 1 = pc + 2 when the next instruction is pc + 1, pc + 1 when it is this one again)
  wire [15:0] pc_p1 = seq_pc + 16'd1, pc_p2 = seq_pc + 16'd2;    // (made before the choice: ret_now only selects)
  assign prog_addr = (state == S_FETCH)          ? seq_pc
                   : (state == S_SRC && src_prog) ? agu_ea[15:0]
                   : jump                         ? seq_next_pc
                   : (ret_now && !pf_same)        ? pc_p2
                                                  : pc_p1;

  assign clr_a_now = ret_now & d_repgrp & (d_fsub == 3'd0) & d_clra;
  assign clr_b_now = ret_now & d_repgrp & (d_fsub == 3'd0) & d_clrb;
  // (MAME's 0x0f group clears and then writes its integer result: a clear of D gives way to the ALU's D)
  assign clr_d_now = ret_now & d_repgrp & (d_fsub == 3'd0) & d_clrd & ~alu_active;   // (its op is an integer op on D)

  assign dbg_a  = reg_a;  assign dbg_b  = reg_b;
  assign dbg_d  = reg_d;  assign dbg_p  = reg_p;
  assign dbg_st = st;  assign dbg_m = reg_m;
  assign dbg_mem_addr  = mem_addr;
  assign dbg_mem_wdata = mem_wdata;
  assign dbg_mem_we    = mem_req & mem_we;
  assign dbg_mem_re    = mem_req & ~mem_we;
  assign dbg_mem_rdata = mem_rdata;
  assign dbg_c0 = seq_c0; assign dbg_c1 = seq_c1; assign dbg_rep = seq_rep;

  // THE MEMORY FORM OF brul/bsul WITH ANOTHER ADDRESSING MODE IS NOT IMPLEMENTED, and says so in simulation.
  always @(posedge clk) begin
    if ((state == S_RETIRE) && brul_memform && !brul_ea_simple)
      $display("TGP: brul/bsul memory form with addressing mode %02h at pc %04h is not implemented (op %08h)",
               d_bdata[8:7], seq_pc, ir);
  end

  assign retire    = ret_now;
  assign retire_pc = seq_pc;
  assign unimplemented = d_unimpl | x_unimpl | rf_rd_unimpl | rf_wr_unimpl
                       | seq_unimpl;

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      state   <= S_FETCH;
      first   <= 1'b0;
      alu_fl  <= 1'b0;
      alu_had <= 1'b0;
      src_pi  <= 1'b0;
      b_pi    <= 1'b0;
      labq    <= 1'b0;
      reg_m   <= 16'd0;
      ir      <= 32'd0;
      d_lab <= '0; d_ldmov <= '0; d_stm <= '0; d_lipl <= '0; d_repgrp <= '0; d_ldi <= '0; d_branch <= '0;
      d_unimpl <= '0; d_r1 <= '0; d_r2 <= '0; d_alu <= '0; d_sub <= '0; d_op7 <= '0; d_cond <= '0; d_bsub <= '0;
      d_bdata <= '0; d_binv <= '0; d_ldireg <= '0; d_ldival <= '0; d_lsel <= '0; d_lval <= '0; d_lpimm <= '0;
      d_fsub <= '0; d_clra <= '0; d_clrb <= '0; d_clrd <= '0; d_repreg <= '0; d_repimm <= '0; d_stmsub <= '0;
      d_stmm <= '0; d_noalu <= '0;
      src_val     <= 32'd0;
      brul_target <= 16'd0;
    end else begin
      // ir and the decode load in S_FETCH_W, or as an instruction retires into pc + 1 (the prefetched word).
      if ((state == S_FETCH_W) || pf_load) begin
        ir <= prog_rdata;
        d_noalu <= mb86233_pkg::alu_is_none(c_alu);
        d_lab <= c_lab; d_ldmov <= c_ldmov; d_stm <= c_stm; d_lipl <= c_lipl; d_repgrp <= c_repgrp; d_ldi <= c_ldi;
        d_branch <= c_branch; d_unimpl <= c_unimpl; d_r1 <= c_r1; d_r2 <= c_r2; d_alu <= c_alu; d_sub <= c_sub;
        d_op7 <= c_op7; d_cond <= c_cond; d_bsub <= c_bsub; d_bdata <= c_bdata; d_binv <= c_binv;
        d_ldireg <= c_ldireg; d_ldival <= c_ldival; d_lsel <= c_lsel; d_lval <= c_lval; d_lpimm <= c_lpimm;
        d_fsub <= c_fsub; d_clra <= c_clra; d_clrb <= c_clrb; d_clrd <= c_clrd; d_repreg <= c_repreg;
        d_repimm <= c_repimm; d_stmsub <= c_stmsub; d_stmm <= c_stmm;
      end

      // the ALU of this instruction
      if (alu_in_valid) begin alu_fl <= 1'b1; alu_had <= 1'b1; end
      else if (alu_fl && alu_out_valid) alu_fl <= 1'b0;
      if (ret_now) alu_had <= 1'b0;

      // stm/stmh: bit 0 selects floating point, bits 2:1 the cfxd rounding mode (only sub-op 5 is MAME's)
      if (ret_now && d_stm && d_stmsub == 3'd5) reg_m <= d_stmm;

      first <= 1'b0;
      if (ret_now) begin
        if (pf_same)        begin state <= disp_d; first <= 1'b1; end
        else if (seq_taken) state <= S_FETCH_W;
        else                begin state <= disp_c; first <= 1'b1; end
      end else begin
        unique case (state)
          S_FETCH:   state <= S_FETCH_W;
          S_FETCH_W: begin state <= disp_c; first <= 1'b1; end

          S_SRC: begin
            if (x_src_reg && !d_lab) src_val <= rf_rd_data;
            src_pi <= src_prog || (x_src_sp == mb86233_pkg::EP_DATA && !src_fifo);
            labq   <= 1'b1;
            if (mv_done)                                         state <= (src_prog ? S_RETIRE : S_ALU);
            else if (d_lab)                                      state <= src_fifo ? S_SRC_W : S_LABA;
            else if (x_src_reg)                                  state <= S_DST_W;     // a FIFO or io write that waits
            else                                                 state <= S_SRC_W;
          end

          S_SRC_W: begin
            if (src_done) begin
              src_val <= (x_src_sp == mb86233_pkg::EP_IO) ? io_rdata : src_prog ? prog_rdata : mem_rdata;
              if (mv_done)          state <= (src_prog ? S_RETIRE : S_ALU);
              else if (d_lab)       begin state <= S_LABA; labq <= 1'b0; end         // A was written here
              else if (!src_pi)     state <= S_DST;                                  // the AGU was the source's
              else                  state <= S_DST_W;                                // the write was issued, waits
            end
          end

          S_LABA: begin
            b_pi  <= (x_lab_b_sp == mb86233_pkg::EP_DATA) && !b_fifo;
            state <= S_LABB_W;
          end

          S_LABB_W: if (mv_done) state <= S_ALU;

          S_DST:   state <= mv_done ? (src_prog ? S_RETIRE : S_ALU) : S_DST_W;
          S_DST_W: if (mv_done) state <= (src_prog ? S_RETIRE : S_ALU);

          S_ALU: ;                                      // waits for the ALU (the retire is ret_now's)

          S_BRUL_RD: state <= S_BRUL_W;
          S_BRUL_W: begin
            if (!mem_stall) begin
              brul_target <= mem_rdata[15:0];
              state       <= S_RETIRE;
            end
          end

          S_RETIRE: ;                                   // (always retires)
          default: state <= S_FETCH;
        endcase
      end
    end
  end

  // ------------------------------------------------------------ datapath

  // THE REGISTER FILE IS READ AT ONE ADDRESS FOR EVERY INSTRUCTION (2026-11-29): read_reg masks its argument to six
  // bits, and the register a transfer, a rep count or a brul target names is the opcode's bits 5:0 (r1, the count,
  // the branch data) - except mov reg,mem, which reads r2. No state decides it (the decode of brul sat in front of
  // the read and lengthened the path read -> write of mov reg,reg).
  assign rf_rd_addr = x_src_r2 ? d_r2[5:0] : d_r1[5:0];

  // An access is complete when the data space does not stall and an io access is answered. A FIFO access that
  // completes tells m1_tgp (fifo_done), so that a FIFO access in the very next clock is a new one.
  wire src_done  = !mem_stall && !(x_src_sp   == mb86233_pkg::EP_IO && !io_ack);
  wire dst_done  = !mem_stall && !(x_dst_sp   == mb86233_pkg::EP_IO && !io_ack);
  wire labb_done = !mem_stall && !(x_lab_b_sp == mb86233_pkg::EP_IO && !io_ack);
  wire [31:0] src_word = (x_src_sp == mb86233_pkg::EP_IO) ? io_rdata : src_prog ? prog_rdata : mem_rdata;
  wire [31:0] src_word_m = src_prog ? prog_rdata : mem_rdata;      // a source that is not io (src_pi's)

  always_comb begin
    mem_req   = 1'b0; mem_we = 1'b0; mem_addr = 17'd0; mem_wdata = 32'd0;
    io_rd     = 1'b0; io_wr  = 1'b0; io_addr  = 16'd0; io_wdata  = 32'd0;
    rf_wr_en = 1'b0; rf_wr_addr = 6'd0; rf_wr_data = 32'd0;
    alu_in_valid = first && alu_active;
    agu_post_en = 1'b0;
    mv_done     = 1'b0;
    fifo_done   = 1'b0;
    seq_valid = 1'b0; seq_stall = 1'b0;
    seq_branch_val = 16'd0; seq_is_rep = 1'b0; seq_rep_count = 8'd0;

    unique case (state)
      S_BRUL_RD, S_BRUL_W: begin
        // EA = opcode & 0x7f, MAME's ea_pre_0 mode 0: a direct data address, no AGU state involved.
        mem_req  = 1'b1;
        mem_addr = {10'd0, d_bdata[6:0]};
      end

      S_SRC: begin
        if (d_lab) begin
          // lab's A read; from the internal RAM it post-increments now and A arrives in S_LABA
          mem_req = 1'b1; mem_addr = ea_src;
          agu_post_en = !src_fifo;
        end else if (src_none) begin
          mv_done = 1'b1;                                   // MAME: no transfer for an unhandled form
        end else if (x_src_reg) begin
          if (x_dst_reg) begin
            rf_wr_en = 1'b1; rf_wr_addr = d_r2[5:0]; rf_wr_data = rf_rd_data;
            mv_done = 1'b1;
          end else if (x_dst_sp == mb86233_pkg::EP_DATA) begin
            mem_req = 1'b1; mem_we = 1'b1; mem_addr = ea_dst; mem_wdata = rf_rd_data;
            agu_post_en = !dst_fifo;
            mv_done     = !dst_fifo;
          end else begin
            io_wr = 1'b1; io_addr = ea_dst[15:0]; io_wdata = rf_rd_data;
            agu_post_en = io_ack;
            mv_done     = io_ack;
          end
        end else if (x_src_sp == mb86233_pkg::EP_DATA) begin
          mem_req = 1'b1; mem_addr = ea_src;
          agu_post_en = !src_fifo;
        end else if (x_src_sp == mb86233_pkg::EP_IO) begin
          io_rd = 1'b1; io_addr = ea_src[15:0];
        end else begin
          agu_post_en = 1'b1;                               // the program space (prog_addr = agu_ea)
        end
      end

      S_SRC_W: begin
        // a FIFO or io read holds its request until it is answered
        if (!src_pi && x_src_sp == mb86233_pkg::EP_DATA) begin mem_req = 1'b1; mem_addr = ea_src; end
        if (x_src_sp == mb86233_pkg::EP_IO)               begin io_rd = 1'b1; io_addr = ea_src[15:0]; end
        if (src_done) begin
          if (!src_pi) agu_post_en = 1'b1;                  // (side: the source)
          fifo_done = !src_pi && (x_src_sp == mb86233_pkg::EP_DATA);
          if (d_lab) begin
            rf_wr_en = 1'b1; rf_wr_addr = 6'h10; rf_wr_data = src_word;       // A (from the FIFO)
          end else if (x_dst_reg) begin
            rf_wr_en = 1'b1; rf_wr_addr = d_r2[5:0]; rf_wr_data = src_word;
            mv_done = 1'b1;
          end
        end
        // src_pi: the source - the program, or the internal RAM, never io or a FIFO - was read in S_SRC and its word
        // is here: nothing to wait for. The AGU is free, the write goes out now; its own answer decides whether the
        // move is done here or waits in S_DST_W (the state logic above). NOT under src_done (until 2026-11-30): the
        // stall and io_ack in src_done are this very write's answers, so the request depended on its own answer -
        // a combinational loop of 159 nodes through m1_tgp's FIFO and io decodes. The timing analysis could only
        // estimate it (builds failed the 40 MHz clock by up to 3.5 ns), and with the output FIFO full it could ring.
        if (src_pi && !d_lab && !x_dst_reg) begin
          if (x_dst_sp == mb86233_pkg::EP_DATA) begin
            mem_req = 1'b1; mem_we = 1'b1; mem_addr = ea_dst; mem_wdata = src_word_m;
            agu_post_en = !dst_fifo;
            mv_done     = !dst_fifo;
          end else begin
            io_wr = 1'b1; io_addr = ea_dst[15:0]; io_wdata = src_word_m;
            agu_post_en = io_ack;
            mv_done     = io_ack;
          end
        end
      end

      S_LABA: begin
        if (labq) begin rf_wr_en = 1'b1; rf_wr_addr = 6'h10; rf_wr_data = mem_rdata; end   // A
        if (x_lab_b_sp == mb86233_pkg::EP_DATA) begin
          mem_req = 1'b1; mem_addr = ea_b;
          agu_post_en = !b_fifo;
        end else begin
          io_rd = 1'b1; io_addr = ea_b[15:0];
        end
      end

      S_LABB_W: begin
        if (!b_pi && x_lab_b_sp == mb86233_pkg::EP_DATA) begin mem_req = 1'b1; mem_addr = ea_b; end
        if (x_lab_b_sp == mb86233_pkg::EP_IO)               begin io_rd = 1'b1; io_addr = ea_b[15:0]; end
        if (labb_done) begin
          rf_wr_en = 1'b1; rf_wr_addr = 6'h13;                                                  // B
          rf_wr_data = (x_lab_b_sp == mb86233_pkg::EP_IO) ? io_rdata : mem_rdata;
          if (!b_pi) agu_post_en = 1'b1;
          fifo_done = !b_pi && (x_lab_b_sp == mb86233_pkg::EP_DATA);
          mv_done = 1'b1;
        end
      end

      S_DST, S_DST_W: begin
        if (x_dst_sp == mb86233_pkg::EP_DATA) begin
          mem_req = 1'b1; mem_we = 1'b1; mem_addr = ea_dst; mem_wdata = src_val;
          // the internal RAM takes the write in S_DST; the FIFO answers in S_DST_W
          if (state == S_DST ? !dst_fifo : dst_done) begin
            agu_post_en = 1'b1;
            mv_done     = 1'b1;
            fifo_done   = dst_fifo;
          end
        end else begin
          io_wr = 1'b1; io_addr = ea_dst[15:0]; io_wdata = src_val;
          if (io_ack) begin agu_post_en = 1'b1; mv_done = 1'b1; end
        end
      end

      S_RETIRE: begin
        seq_is_rep = seq_rep_now;
        // a rep with a register count names the register by the opcode's low six bits (RPC, 0x34, so far)
        seq_rep_count = d_repreg ? rf_rd_data[7:0] : d_repimm;
        // brul/bsul take their target from a register (read_reg masks to six bits) or from data memory
        if (brul_regform) begin
          seq_branch_val = rf_rd_data[15:0];
        end else if (brul_memform && brul_ea_simple) begin
          seq_branch_val = brul_target;
        end else begin
          seq_branch_val = d_bdata;
        end
        // the immediate forms
        if (d_ldi) begin
          rf_wr_en = 1'b1; rf_wr_addr = d_ldireg; rf_wr_data = d_ldival;
        end else if (d_lipl) begin
          rf_wr_en = 1'b1;
          unique case (d_lsel)
            2'd0: begin rf_wr_addr = 6'h1c;        // P: top byte preserved
                        rf_wr_data = {reg_p[31:24], d_lpimm}; end
            2'd1: begin rf_wr_addr = 6'h10; rf_wr_data = d_lval; end
            2'd2: begin rf_wr_addr = 6'h13; rf_wr_data = d_lval; end
            2'd3: begin rf_wr_addr = 6'h19; rf_wr_data = d_lval; end
          endcase
        end
      end

      default: ;
    endcase
    seq_valid = ret_now;
  end

endmodule
