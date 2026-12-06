// MADE BY build/make_copro_ifx.py from the MiSTer core's rtl/tgp/m1_copro_if.sv: the RAM is outside. Do not edit.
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
// The coprocessor RAM, and the V60's window onto it — CPR, 0xd00000-0xdfffff.
//
// Transcribed from model1.cpp's memory map and model1_m.cpp's handlers; see
// docs/m2-tgp-integration.md. Four rules matter, and each reads as plausible
// the wrong way round:
//
//   1. THE RAM WINDOW COMMITS ON THE HIGH HALF. The word is
//      `latch[0] | (latch[1] << 16)`, so the high half is the data arriving on
//      the committing access and the low half comes from the previous access.
//      Getting this backwards is a silent half-swap on every word — it was
//      written backwards here first, and the directed test caught it.
//
//   2. THE V60's POST-INCREMENT is conditional on bit 15 of its address
//      register, applies to reads as well as writes, and steps by one.
//
//   3. THE TGP's RULE IS DIFFERENT: it has FOUR address registers, always
//      increments, and steps by 4 when bit 18 is set. Those registers live on
//      the TGP's side; this module only presents it a memory port.
//
//   4. THE FIFO WINDOW IS ASYMMETRIC. A read pops on the LOW access and the
//      high access returns the high half of that same popped word; a write
//      latches low and pushes on the HIGH one. Reversed, every transfer skews by
//      one word and surfaces as a geometry fault far from here.
//
// The FIFO status register at 0xdc0000 needs no logic: MAME's fifoin_status_r
// returns a constant 0xFFFF and m1_main's default read for undecoded space is
// already exactly that. Noted so nobody goes looking for it.
//
// WHY THERE IS A HANDSHAKE
//
// The RAM has ONE port — Quartus will not infer a second write port, measured at
// 192 ALM becoming 16,059 in rtl/m1_mainram.sv — and two masters. An earlier
// version of this file returned read data combinationally, on the reasoning that
// the read address could track the V60's address register continuously. That
// stops being true the moment the TGP shares the RAM. Keeping a second copy that
// goes stale for one cycle would be correct almost always, which is how this
// project has acquired its worst bugs, so instead the access is acknowledged
// when the data is really there.

`timescale 1ns/1ps

module m1_copro_ifx #(
  // AN EMPTY RESULT-FIFO READ STALLS. THIS WAS CHANGED TO RETURN ZERO ON
  // 2026-08-30 AND REVERTED THE SAME DAY, and the reason is worth keeping.
  //
  // gen_fifo.h says a pop on an empty fifo "returns zero" - and ALSO asks the
  // destination to retry, and halts it after a sync if the fifo is still empty.
  // The retry means the zero is never consumed: the V60 re-executes the read
  // and gets the real word. Returning zero AND completing lets the V60 consume
  // the zero, and this is what that did, measured with tools/copro_stream_diff:
  //
  //   the V60 reads twelve results into a matrix at 72[R20]..9E[R20] (FF850C),
  //   and later pushes that matrix back as operands (FEB5F7..FEB63D). Our TGP
  //   runs at 1:1 with the V60 where the board runs 2.5:1, so the V60 reaches
  //   the read before the results exist, gets zeros, stores zeros, and at
  //   command 673 pushes 00000000 x4 where the reference pushes four floats.
  //   The real results then land in fout with nobody coming back for them:
  //   fout fills, the TGP halts, fin fills, the V60 halts - the deadlock at
  //   ff8504.
  //
  // So both FIFO directions stall on empty, which is MAME's effective behaviour
  // in both. The inbound side learned the same lesson first - see
  // EMPTY_FIFO_READS_ZERO in m1_tgp.sv.
  // 8192 32-bit words: `copro_ram_data[adr & 0x1fff]` on both sides.
  parameter int unsigned RAM_WORDS = 8192,

  // DEPTH 16, from the hardware rather than from convenience.
  //
  // model1_m.cpp calls `m_copro_fifo_in->setup(16, ...)` and the same for the
  // outbound one. An earlier version of this file guessed 64 and called it
  // "several command blocks of slack", which was inventing headroom the board
  // does not have.
  //
  // The depth matters because FLOW CONTROL IS BY HALTING A CPU, not by a status
  // register — which is why fifoin_status_r can be a constant 0xFFFF that
  // nothing polls. Mapping the call site onto gen_fifo.h's setup() signature:
  //
  //   on_fifo_empty_pre_sync   -> the TGP stalls on reading an empty FIFO
  //   on_fifo_empty_post_sync  -> the TGP is HALTED while it stays empty
  //   on_fifo_unempty          -> the TGP is released
  //   on_fifo_full_post_sync   -> the V60 is HALTED while the FIFO is full
  //   on_fifo_unfull           -> the V60 is released
  //
  // So a full inbound FIFO must stop the V60 rather than drop the write, and a
  // full outbound FIFO must stop the TGP. Dropping instead loses geometry
  // silently, which is the worst available failure: the picture is wrong and
  // nothing anywhere reports it.
  parameter int unsigned FIFO_DEPTH = 16
) (
  input  logic        clk,
  input  logic        rst_n,

  // ------------------------------------------------------------- V60 side
  // Region selects from m1_decode, already mirror-aware. `req` is HELD until
  // `ack`, like the SDRAM path in m1_main. The action fires once, on the cycle
  // the access completes, so a held request cannot double-pop a FIFO or
  // triple-increment the address.
  input  logic        sel_adr,
  input  logic        sel_ram,
  input  logic        sel_fifo,
  input  logic        req,
  input  logic        we,
  input  logic        a1,          // word offset: 0 = low half, 1 = high half
  input  logic [1:0]  be,          // byte enables; they apply to the LATCHES
  input  logic [15:0] wdata,
  output logic [15:0] q,
  output logic        ack,

  // ------------------------------------------- the RAM, outside (m1_copro_ifx)
  // xr_req stays high until xr_ack has been seen high, then low until xr_ack is low again; a read's word
  // is in xr_rdata while xr_ack is high. xr_ack comes from another clock: synchronised here.
  output logic        xr_req,
  output logic        xr_we,
  output logic [12:0] xr_addr,
  output logic [31:0] xr_wdata,
  input  logic        xr_ack,
  input  logic [31:0] xr_rdata,

  // --------------------------------------------------------- TGP RAM port
  input  logic        tgp_req,
  // Instruments for the FED5A4 deadlock - see the note beside ram_we below.
  output logic [11:0] dbg_tgp_ram_writes,
  output logic [15:0] dbg_sync_word,
  input  logic        tgp_we,
  input  logic [12:0] tgp_addr,
  input  logic [31:0] tgp_wdata,
  output logic [31:0] tgp_rdata,
  output logic        tgp_ack,

  // ------------------------------------------------------------ the FIFOs
  output logic [31:0] fifo_in_data,   // V60 -> TGP
  output logic        fifo_in_valid,
  input  logic        fifo_in_pop,

  input  logic [31:0] fifo_out_data,  // TGP -> V60
  input  logic        fifo_out_push,
  output logic        fifo_out_full,

  // Backpressure onto the V60. Asserted while the inbound FIFO is full: the bus
  // must stall rather than accept a write that would be dropped. See the depth
  // note above — this is the board's flow control, not an optimisation.
  output logic        v60_stall,

  // The interlock's state in one word, for the board overlay: inbound and
  // outbound FIFO occupancy, and whether the V60 is held right now on a push
  // into a full inbound FIFO (bit 1) or a read of an empty outbound one
  // (bit 0). Both FIFOs full with the V60 held is the mutual deadlock of
  // docs/findings.md 2026-08-29; the TGP's PC says which side it is on.
  output logic [11:0] dbg_fifo_state,

  // Telemetry. A count that never moves separates "the V60 is not talking to
  // us" from "we are not answering", which has been the difference between two
  // very different days on this project.
  output logic [15:0] dbg_ram_writes,
  output logic [15:0] dbg_fifo_pushes,   // V60 -> TGP
  // TGP -> V60, and the V60's reads of them. Without these there is no way to
  // tell "the coprocessor is not answering" from "the coprocessor answered and
  // the V60 did not like it", which are completely different problems.
  output logic [15:0] dbg_fifo_returns,
  output logic [15:0] dbg_fifo_pops,

  // THE TGP TAKING A COMMAND. Counted because nothing counted it, and the gap
  // produced a confident wrong diagnosis: dbg_fifo_pops above counts the V60
  // reading RESULTS out of the output FIFO, and its zero was read as "the
  // coprocessor never drains its input". The two are opposite ends of the
  // interface and only one of them was instrumented.
  //
  // THE JUSTIFICATION THAT USED TO SIT HERE WAS WRONG. It said dbg_fifo_pops's
  // zero "is correct behaviour" because findings.md had measured the V60 as never
  // reading the coprocessor back — 0 in 2,500 accesses. That census was of the
  // PROGRAM space; the game uses in.w, so the traffic is in the V60's I/O space,
  // where the reference reads 0xd80000 710,722 times per 600 frames. It agreed
  // with our own faked IN, which returned a constant and made zero accesses, so
  // the wrong conclusion looked confirmed from two directions at once.
  //
  // A ZERO HERE IS A GAP TO CLOSE, NOT A PROPERTY TO PRESERVE. See findings.md,
  // "CORRECTED: the V60 never reads the coprocessor back".
  output logic [15:0] dbg_fifo_drains
);

  localparam int AW = $clog2(RAM_WORDS);
  localparam int FW = $clog2(FIFO_DEPTH);

  // ------------------------------------------------------------------ the RAM
  // (m1_copro_ifx: outside. It must start as zeros, as MAME's device_reset leaves it: the V60 waits at
  // FED5A4 for word 0's low byte to be zero and nothing ever writes that word; the loader fills the area.)
  logic [1:0] xa_s;
  always_ff @(posedge clk) xa_s <= {xa_s[0], xr_ack};
  wire xa = xa_s[1];
  assign dbg_tgp_ram_writes = '0;
  assign dbg_sync_word = '0;

  // --------------------------------------------------------- V60 registers
  logic [15:0] adr;      // all sixteen bits: bit 15 is the increment enable
  logic [15:0] lat_lo;   // only the low half needs latching
  logic [31:0] pop_r;    // the word the last low FIFO access popped

  // ------------------------------------------------------------------- FIFOs
  // DO NOT TAG THIS `ramstyle = "logic"` TO RECLAIM ITS M10K BLOCK. Measured
  // 2026-09-12: tagging this and m1_copro_if's `fin` together cost **+795 ALM**
  // (41,534 -> 42,329) and the M10K count went UP, 555 -> 563. The storage is
  // cheap; the READ MUX is not -- 64 deep by 8 wide is a 64:1 mux, and that is
  // the same thing that made every V60 mux experiment fail the same day.
  // `ramstyle = "MLAB"` is worse still at this density: an MLAB is a LAB used
  // as memory, and the fit dies with "Error (170012): Fitter requires 4236
  // LABs ... device contains only 4191".
  // (2026-12-01) fin AND fout ARE BLOCK RAMS READ A CLOCK AHEAD - at the read pointer as it is after
  // this clock. fin was inferred as a block RAM before, but from its unregistered read: Quartus moved
  // the read pointer into the RAM and added pass-through logic (a register and a multiplexer a bit)
  // for the word written in the clock before; fout was an MLAB, a whole LAB each 20 bits, and the
  // Pocket build is short of LABs. fin's word of the clock before is held back a clock (fin_fresh),
  // fout's is bypassed as it was (fo_bw_*).
  (* ramstyle = "M10K, no_rw_check" *) logic [31:0] fin  [FIFO_DEPTH];
  logic [31:0]   fin_q;
  logic          fin_fresh;    // fin's head was pushed last clock: the RAM does not have it yet
  // fout IS AN MLAB AS OF 2026-10-28, at 16 deep - not the 64 the warning
  // above was written against. It was flip-flops because its read is
  // asynchronous (Quartus: "uninferred due to asynchronous read logic"): 512
  // registers and a 16:1 32-bit mux. The TGP's push of the previous clock is
  // bypassed, because the V60 can pop the word the very next cycle (the FIFO
  // was empty and the push is what released it) and an MLAB cell is only
  // written during that cycle.
  (* ramstyle = "M10K, no_rw_check" *) logic [31:0] fout [FIFO_DEPTH];
  logic [31:0]   fout_r;
  logic          fo_bw_v;      // fout was pushed last clock...
  logic [FW-1:0] fo_bw_a;      // ...into this slot...
  logic [31:0]   fo_bw_d;      // ...with this word
  logic [FW:0] fin_wr, fin_rd, fout_wr, fout_rd;

  wire fin_empty  = (fin_wr  == fin_rd);
  wire fin_full   = (fin_wr[FW-1:0] == fin_rd[FW-1:0]) && (fin_wr[FW] != fin_rd[FW]);
  wire fout_empty = (fout_wr == fout_rd);
  wire fout_full  = (fout_wr[FW-1:0] == fout_rd[FW-1:0]) && (fout_wr[FW] != fout_rd[FW]);

  assign fifo_in_data  = fin_q;
  assign fifo_in_valid = !fin_empty && !fin_fresh;
  assign fifo_out_full = fout_full;

  // What the next low access will pop.
  wire [31:0] fout_q    = (fo_bw_v && fo_bw_a == fout_rd[FW-1:0]) ? fo_bw_d
                                                                  : fout_r;
  wire [31:0] fout_head = fout_empty ? pop_r : fout_q;

  // Hold the V60 off while there is nowhere to put its next command word. MAME
  // halts the CPU outright; stalling the access is the bus-level equivalent and
  // keeps the effect local to this interface.
  assign v60_stall = fin_full;

  // ---------------------------------------------------------------- arbiter
  // The V60 wins. Its accesses are rare — the boot trace shows none at all to
  // the data window over 700 M cycles — and it is the side whose CPU stalls,
  // whereas a coprocessor can be held a cycle.
  //
  // A RAM access takes two cycles: present the address, then act on the
  // registered data. Register and FIFO accesses touch no RAM and finish in one.
  typedef enum logic [2:0] { S_IDLE, S_V60_RAM, S_V60_WAIT, S_TGP, S_TGP_WAIT } state_t;
  state_t st;

  // ONE ACCESS PER REQUEST, however long the request is held.
  //
  // m1_main holds m_req until it sees ack, and the region selects come from the
  // held address, so without this the state machine returns to S_IDLE, sees the
  // same request still asserted, and runs the access again — incrementing the
  // address once per pass. That is the complement of this project's other
  // handshake lesson ("acknowledges must be held, not pulsed"): here the
  // request is held and the ACTION must be a one-shot.
  // A REAL CLOCK-DOMAIN CROSSING, so the SDC's asynchronous cut is LEGITIMATE
  // for this module rather than a lie about it.
  //
  // This interface assumed clk_cpu and clk_3d were synchronous. They are - 2:1
  // from one PLL - but the SDC cuts them apart, so with the coprocessor on
  // clk_3d every V60-side signal was UNCONSTRAINED and the board went black:
  // CPU running at 82-90% of hardware, coprocessor receiving nothing, P=0000 in
  // 397 consecutive telemetry samples. Timing them instead overflows the device
  // outright - "Can't fit design in device".
  //
  // So the request is synchronised in. Only the CONTROL signal needs it: req is
  // a level held until ack, and addr, wdata, be and the selects are stable for
  // the whole transaction by construction. That is the standard
  // data-stable-during-handshake pattern, and it is what lets the data cross
  // without synchronisers of its own.
  //
  // COSTS TWO CYCLES OF LATENCY, which is why the directed test had to learn to
  // wait: it drove both sides on one clock and expected service in a fixed
  // window.
  logic [1:0] req_sync;
  always_ff @(posedge clk) begin
    if (!rst_n) req_sync <= 2'b00;
    else        req_sync <= {req_sync[0], req};
  end
  wire req_s = req_sync[1];

  logic served;

  wire v60_acc = req_s && !served && (sel_adr || sel_ram || sel_fifo);
  assign dbg_fifo_state = {5'(fin_wr - fin_rd), 5'(fout_wr - fout_rd),
                           v60_acc && we && sel_fifo && a1 && fin_full,
                           v60_acc && !we && sel_fifo && !a1 && fout_empty};
  wire v60_ram = req_s && !served && sel_ram;

  // Post-increment: on the completing cycle of a HIGH-half RAM access, read or
  // write, and only when the register asks for it. The `a1` term is not
  // optional — MAME increments inside `if (offset)` in both handlers, so a
  // low-half access must leave the address alone. Dropping it here made every
  // access advance the pointer and the directed test caught it immediately.
  wire ram_step = (st == S_V60_WAIT) && a1 && adr[15];

  // fout's cells and the bypass word: no reset, as before (only the pointers
  // and fo_bw_v are reset). rst_n gates the push exactly as the reset branch
  // of the block below pre-empted it.
  // the V60's push and pop and the TGP's pop, as the state machine below takes them (checked in
  // simulation, at the end of the module)
  wire          v60_fifo  = (st == S_IDLE) && !v60_ram && v60_acc && sel_fifo;
  wire          fin_we    = v60_fifo && we && a1 && !fin_full;
  wire          fout_pop  = v60_fifo && !we && !a1 && !fout_empty;
  wire          fin_pop   = fifo_in_pop && fifo_in_valid;
  wire [FW-1:0] fin_rd_n  = fin_rd[FW-1:0]  + FW'(fin_pop);
  wire [FW-1:0] fout_rd_n = fout_rd[FW-1:0] + FW'(fout_pop);
  always_ff @(posedge clk) begin
    if (rst_n && fifo_out_push && !fout_full) fout[fout_wr[FW-1:0]] <= fifo_out_data;
    fout_r  <= fout[fout_rd_n];
    fo_bw_a <= fout_wr[FW-1:0];
    fo_bw_d <= fifo_out_data;
    if (rst_n && fin_we) fin[fin_wr[FW-1:0]] <= {wdata, lat_lo};
    fin_q     <= fin[fin_rd_n];
    fin_fresh <= rst_n && fin_we && fin_wr[FW-1:0] == fin_rd_n;
  end

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      st <= S_IDLE;
      adr <= '0; lat_lo <= '0; pop_r <= '0;
      fin_wr <= '0; fin_rd <= '0; fout_wr <= '0; fout_rd <= '0;
      fo_bw_v <= 1'b0;
      q <= 16'hffff; ack <= 1'b0; served <= 1'b0;
      tgp_rdata <= '0; tgp_ack <= 1'b0; xr_req <= 1'b0;
      dbg_ram_writes <= '0; dbg_fifo_pushes <= '0;
      dbg_fifo_returns <= '0; dbg_fifo_pops <= '0; dbg_fifo_drains <= '0;
    end else begin
      // HELD UNTIL THE REQUEST DROPS. Required at 2:1: this runs on clk_3d at
      // 47 MHz against a 23.5 MHz requester, so a one-cycle ack is high for half
      // a clk_cpu period and m1_main never sees it - the bus waits forever and
      // it presents as a dead coprocessor. `served` already gates re-service, so
      // holding costs nothing: one access per request however long it is held.
      // NOTE this is ratio-dependent. At 1:1 the held form lets m1_main see an
      // acknowledge left over from the previous transaction and take it as a
      // completion - measured, TGP retires 684 instead of ~6,000,000.
      if (!req_s) ack <= 1'b0;
      tgp_ack <= 1'b0;
      if (!req_s) served <= 1'b0;

      // The TGP's FIFO ends are independent of the RAM arbiter.
      fo_bw_v <= fifo_out_push && !fout_full;
      if (fifo_out_push && !fout_full) begin
        fout_wr <= fout_wr + 1'd1;
        if (dbg_fifo_returns != 16'hffff)
          dbg_fifo_returns <= dbg_fifo_returns + 16'd1;
      end
      if (fin_pop) begin
        fin_rd <= fin_rd + 1'd1;
        if (dbg_fifo_drains != 16'hffff)
          dbg_fifo_drains <= dbg_fifo_drains + 16'd1;
      end

      case (st)
        S_IDLE: begin
          if (v60_ram) begin
            st <= S_V60_RAM;               // address presented this cycle
          end else if (v60_acc && !(we && sel_fifo && a1 && fin_full)
                                 && !(!we && sel_fifo && !a1 && fout_empty)) begin
            // Register or FIFO: no RAM, so complete now — EXCEPT the two ends of
            // the interlock, neither of which may be acknowledged.
            //
            // THE FIFOS ARE A MUTUAL HARDWARE INTERLOCK. model1_m.cpp:29-44 wires
            // both of them symmetrically:
            //
            //   copro_fifo_in ->setup(16, TGP stalls on empty, TGP HALTED on
            //                             empty, V60 HALTED on full)
            //   copro_fifo_out->setup(16, V60 stalls on empty, V60 HALTED on
            //                             empty, TGP HALTED on full)
            //
            // Each processor is halted when the FIFO it reads is empty and
            // released when the other side fills it. Withholding the acknowledge
            // is the bus equivalent: the access retries until the data is there.
            //
            // A PUSH INTO A FULL FIFO was already handled. A READ OF AN EMPTY ONE
            // WAS NOT — it acknowledged and returned `fout_head`, which on an
            // empty FIFO is stale. The V60 took that for a result, branched on it
            // and span at `fed5a4` forever while the TGP sat at pc 0x0492 waiting
            // for a command that was never going to come. Confirmed on hardware
            // 2026-08-18: row 10 = 000492, row 00 parked in the poll loop.
            //
            // Only offset 0 stalls. Offset 1 returns the HIGH half of the word
            // offset 0 already latched (`v60_copro_fifo_r`: offset 0 pops and
            // returns the low half, offset 1 returns `m_v60_copro_fifo_r >> 16`
            // without touching the FIFO), so it must always complete.
            //
            // If the coprocessor never produces, the V60 now hangs rather than
            // spinning on stale data. That is the correct failure: MAME hangs it
            // too, and a hung CPU with a stuck counter is diagnosable, whereas
            // reading rubbish gives a wrong picture and no counter moves at all.
            if (we && sel_adr) begin
              if (be[0]) adr[7:0]  <= wdata[7:0];
              if (be[1]) adr[15:8] <= wdata[15:8];
            end
            if (we && sel_fifo && !a1) lat_lo <= wdata;
            if (we && sel_fifo && a1 && !fin_full) begin      // (the word goes into fin: fin_we)
              fin_wr <= fin_wr + 1'd1;
              if (dbg_fifo_pushes != 16'hffff)
                dbg_fifo_pushes <= dbg_fifo_pushes + 16'd1;
            end
            if (!we && sel_fifo && !a1) begin
              pop_r <= fout_head;
              if (!fout_empty) begin
                fout_rd <= fout_rd + 1'd1;
                if (dbg_fifo_pops != 16'hffff)
                  dbg_fifo_pops <= dbg_fifo_pops + 16'd1;
              end
            end
            q <= sel_adr  ? adr
               : sel_fifo ? (a1 ? pop_r[31:16] : fout_head[15:0])
               :            16'hffff;
            ack    <= 1'b1;
            served <= 1'b1;
          end else if (tgp_req && !tgp_ack) begin
            st <= S_TGP;
          end
        end

        // A V60 access of the RAM. The low half of a write only fills the latch; everything else asks
        // the RAM outside: a read of the word at adr, or the write of {this half, the latch}.
        S_V60_RAM: begin
          if (we && !a1) begin
            if (be[0]) lat_lo[7:0]  <= wdata[7:0];
            if (be[1]) lat_lo[15:8] <= wdata[15:8];
            ack <= 1'b1; served <= 1'b1; st <= S_IDLE;
          end else if (!xa) begin
            xr_req <= 1'b1; xr_we <= we; xr_addr <= adr[12:0]; xr_wdata <= {wdata, lat_lo};
            st <= S_V60_WAIT;
          end
        end
        S_V60_WAIT: if (xa) begin
          xr_req <= 1'b0;
          if (!we) q <= a1 ? xr_rdata[31:16] : xr_rdata[15:0];
          if (we && a1 && dbg_ram_writes != 16'hffff)
            dbg_ram_writes <= dbg_ram_writes + 16'd1;
          if (ram_step) adr <= adr + 16'd1;
          ack    <= 1'b1;
          served <= 1'b1;
          st     <= S_IDLE;
        end

        // (the coprocessor holds its request through the clock of the acknowledge: that clock must not
        // start a second access - with the RAM on the chip it was a harmless extra read, with the RAM
        // outside its late answer was taken for the next access's, 2026-11-23)
        S_TGP: if (!tgp_req) st <= S_IDLE;
        else if (!xa) begin
          xr_req <= 1'b1; xr_we <= tgp_we; xr_addr <= tgp_addr[12:0]; xr_wdata <= tgp_wdata;
          st <= S_TGP_WAIT;
        end
        S_TGP_WAIT: if (xa) begin
          xr_req    <= 1'b0;
          tgp_rdata <= xr_rdata;
          tgp_ack   <= 1'b1;
          st        <= S_IDLE;
        end

        default: st <= S_IDLE;
      endcase
    end
  end

`ifndef ALTERA_RESERVED_QIS
  // fin_we and fout_pop are the state machine's own push and pop
  logic [FW:0] chk_fw, chk_fr;
  logic        chk_v = 1'b0;
  always @(posedge clk) begin
    if (rst_n && chk_v && (fin_wr != chk_fw || fout_rd != chk_fr)) begin
      $display("m1_copro_ifx: fin_we or fout_pop is not what the state machine did"); $stop;
    end
    chk_fw <= fin_wr + (FW+1)'(fin_we);
    chk_fr <= fout_rd + (FW+1)'(fout_pop);
    chk_v  <= rst_n;
  end
`endif

endmodule
