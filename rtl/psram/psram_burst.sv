// SPDX-License-Identifier: GPL-3.0-or-later
//
// psram_burst: one of the Analogue Pocket's two PSRAM chips (AS1C8M16PL-70BIN: two dies of
// 4M x 16, address and data on the same pins) in synchronous burst mode with fixed latency,
// for the 3D layer of the Model 1 core (docs/stage4.md, Memory). 32-bit words.
//
// The configuration sequences in both forms, the park sequence, the row and CE# rules and the
// full-rate pin scheme follow psx_vram_psram.sv of GuardianSoul's openfpga-PlayStation core
// (ref/psx-psram/psx_vram_psram.sv), which carries this notice:
//     SPDX-License-Identifier: MIT
//     Copyright (c) 2026 PSX Pocket contributors
//     Permission is hereby granted, free of charge, to any person obtaining a copy of this
//     software and associated documentation files (the "Software"), to deal in the Software
//     without restriction, including without limitation the rights to use, copy, modify,
//     merge, publish, distribute, sublicense, and/or sell copies of the Software, and to
//     permit persons to whom the Software is furnished to do so, subject to the following
//     conditions: The above copyright notice and this permission notice shall be included in
//     all copies or substantial portions of the Software. THE SOFTWARE IS PROVIDED "AS IS",
//     WITHOUT WARRANTY OF ANY KIND, EXPRESS OR IMPLIED.
// The code here is written anew for one chip, a 32-bit word port and the 74.25 MHz clock.
//
// REQUESTS. A request is taken in a clock where req_valid and req_ready are both high:
// req_addr is a 32-bit word address over the chip's 16 MB ([21] the die, [20:0] the word in
// it), req_len 1..64 words that stay inside one 64-word row (128 halfwords, the chip's row:
// a burst that crossed it would get wait states the controller does not watch). The low
// halfword of a word is the even chip address. A write pulls its words one by one: in a clock
// with wd_take high the word on wdata is taken, and the next one must be there in the clock
// after (two clocks at least lie between takes; a show-ahead FIFO fits). A read delivers its
// words in order, one with each rd_valid. Requests are carried out in the order taken.
//
// CLOCKS. Everything runs on clk (74.25 MHz). The chip clock is a phase-shifted copy of clk
// made by a PLL output and a DDIO output register in the top (datain_h = ck_en, datain_l = 0),
// so ck_en starts and stops it without a glitch. All pins are registers that change at clk
// edges ("slots"); the chip samples the pins of slot k at its own edge k, the phase shift
// later. The phase must lie inside the chip's setup/hold window (tSP 3 ns, tHD 2 ns) and is
// tuned on the device. The clock runs only while both dies are synchronous: it is stopped
// through the wake, the power-up wait, the asynchronous register writes and while parked.
//
// A BURST of N halfwords (LC = LATENCY, the fixed latency code 5):
//   slot 0          CE# of the die, ADV# low, the address on A[21:16] and A/DQ, WE# low for a
//                   write; LB#/UB# low for a read, high for a write
//   slot 1          ADV# and WE# high; a read lets go of A/DQ
//   slot 2          a read takes OE# low
//   slots LC+1..LC+N  the data: a write drives halfword i at slot LC+1+i (LB#/UB# low); a read
//                   gets halfword i from the chip's edge LC+i, transferred at edge LC+1+i
//   slot LC+N+1     CE#, OE#, LB#/UB# high, A/DQ let go (a read with a late capture keeps the
//                   chip selected a little longer, see below)
// The next burst can start one slot later: LC + N + 2 clocks a burst (135 for 64 words, 9 for
// one word). CE# high for one clocked edge between bursts gives the chip its refresh
// opportunity; CE# is low at most LC + 128 + 4 clocks (1.8 us, tCEM is 4 us).
//
// READ CAPTURE. The top feeds the A/DQ pins into a DDIO input register on clk: dq_h is the pin
// at the last rising edge, dq_l the pin at the falling edge before it. The halfword of data
// slot s is taken from the pin sample half clocks after slot s's edge given by cap:
//   cap 0: rising edge s     cap 1: falling edge s+1/2     cap 2: rising edge s+1
//   cap 3: falling edge s+1 1/2   ...   cap 7: falling edge s+3 1/2
// Which one sees the data depends on the board and the phase, so cap is an input (a constant in
// the final core, cycled through on the device by the test build). With cap 3 or more the
// chip stays selected (cap - 1) / 2 slots past the last data, so the last halfword is still
// driven when it is sampled. For cap 3 and 4 that is one slot: CE# is seen high at the second
// edge after the last data, the latest the datasheet allows when a burst ends at a row end;
// cap 5..7 keep it longer and break that rule there: keep cap <= 4.
// WRITE LATENCY. A write drives halfword i at slot LC+1+i (the datasheet's "latency code 5 (6
// clocks)", as the PlayStation core does it). wr_adj moves the write data a slot earlier or
// later, in case the chips differ; the read side needs no such input, cap covers it.
//
// CONFIGURATION (after rst): each die is woken in turn (CE# low 12 us: leaves deep power-down,
// if a core before left it there), then 150 us pass (tPU), then RCR 0x0010 and BCR 0x6D1F
// (synchronous, fixed latency, code 5, WAIT active high, one clock before data, half drive,
// no wrap, continuous) are written to each die in the asynchronous form (CRE, clock stopped),
// the clock starts, and both are written again in the synchronous form (CRE with ADV#, the
// value sampled at a clock edge). A die that a core before left in synchronous mode may
// ignore the asynchronous form; one in asynchronous mode takes it and is synchronous after it.
// PARK (park high): accepted work finishes, BCR 0x9D1F (the power-on value: asynchronous) is
// written to each die synchronously, the clock stops, and it is written again asynchronously;
// then parked is high. When park falls, RCR and BCR are written again (asynchronous form,
// clock on, synchronous form) and init_done rises; the wake and power-up wait are not repeated.
`default_nettype none

module psram_burst #(
    parameter int CLK_KHZ = 74250,      // clk frequency, for the waits
    parameter int LATENCY = 5,          // fixed latency code (BCR[13:11]); 5 is rated to 75 MHz
    parameter int INIT_US = 150,        // tPU after waking
    parameter int WAKE_US = 12,         // CE# low per die to leave deep power-down (tDPDX 10 us)
    parameter int ASTEP   = 4           // clocks per step of an asynchronous register write (power of 2)
) (
    input  wire         clk,
    input  wire         rst,            // synchronous; starts the whole power-up sequence
    input  wire         park,           // synchronous to clk
    output reg          init_done = 1'b0,
    output reg          parked = 1'b0,
    input  wire  [2:0]  cap,            // read capture, see above
    input  wire  [1:0]  wr_adj,         // write data one slot earlier (2'b11) or later (2'b01): for
                                        // bring-up only, if the chip's first write edge is not
                                        // LC+1; a core ties it to 0

    input  wire         req_valid,
    output wire         req_ready,
    input  wire         req_write,
    input  wire  [21:0] req_addr,
    input  wire  [6:0]  req_len,
    input  wire  [3:0]  req_bskip,      // a write: bytes of every word that are NOT written
                                        // (bit k byte k, bits 8k+7:8k; 0, also when left open, for
                                        // whole words). (Until 2026-11-29 halves only, req_hskip.)
    output reg          wd_take = 1'b0,
    input  wire  [31:0] wdata,
    output reg          rd_valid = 1'b0,
    output reg   [31:0] rd_data = 32'd0,

    // pins; every output is a register meant for the IO cell (FAST_OUTPUT_REGISTER)
    output reg          ck_en = 1'b0,   // chip clock on (to the DDIO's datain_h)
    output reg  [21:16] cram_a = 6'd0,
    output reg   [15:0] cram_dq_out = 16'd0,
    output reg          cram_dq_oe = 1'b0,
    input  wire  [15:0] cram_dq_h,
    input  wire  [15:0] cram_dq_l,
    output reg          cram_adv_n = 1'b1,
    output reg          cram_cre = 1'b0,
    output reg          cram_ce0_n = 1'b1,
    output reg          cram_ce1_n = 1'b1,
    output reg          cram_oe_n = 1'b1,
    output reg          cram_we_n = 1'b1,
    output reg          cram_ub_n = 1'b1,
    output reg          cram_lb_n = 1'b1
);
    localparam int LC = LATENCY;
    localparam logic [15:0] BCR_SYNC  = {1'b0, 1'b1, 3'(LATENCY), 1'b1, 1'b0, 1'b1, 2'b00, 2'b01, 1'b1, 3'b111};
    localparam logic [15:0] BCR_ASYNC = 16'h9D1F;   // power-on value: asynchronous
    localparam logic [15:0] RCR_VAL   = 16'h0010;   // power-on value: full refresh, no deep power-down
    localparam int WAKE_CLKS = WAKE_US * CLK_KHZ / 1000;
    localparam int INIT_CLKS = INIT_US * CLK_KHZ / 1000;
    localparam int ASH = $clog2(ASTEP);

    localparam logic [3:0] S_WAKE = 4'd0, S_PU = 4'd1, S_ACFG = 4'd2, S_CKON = 4'd3, S_SCFG = 4'd4,
                           S_IDLE = 4'd5, S_BURST = 4'd6, S_CKOFF = 4'd7, S_PARKED = 4'd8;

    reg  [3:0]  st = S_WAKE;
    reg  [15:0] tm = 16'd0;             // clocks within a state
    reg  [1:0]  sub = 2'd0;             // wake: die 0, gap, die 1, gap
    reg  [1:0]  ci = 2'd0;              // register write: {die, BCR}
    reg         pk = 1'b0;              // the passes are those of parking

    // the burst on the pins
    reg  [7:0]  sl = 8'd0;              // slot whose values are on the pins
    reg  [7:0]  b_d0 = 8'(LC + 1);      // first data slot
    reg  [7:0]  b_ld = 8'd0;            // last data slot
    reg  [7:0]  b_end = 8'd0;           // slot that deselects the chip
    reg         b_wr = 1'b0;
    reg  [3:0]  b_bs = 4'b0000;
    reg  [15:0] whi = 16'd0;            // high halfword of the word being written
    reg  [2:0]  cp = 3'd0;              // cap of the reads in flight

    // read capture: mk[k] = a data slot of a read was on the pins k clocks ago, mh its half
    reg  [4:0]  mk = 5'd0, mh = 5'd0;
    reg  [15:0] lo = 16'd0;
    wire        rd_busy = |mk;

    assign req_ready = st == S_IDLE && !park && !rst;

    wire [15:0] cfg_val = pk ? BCR_ASYNC : ci[0] ? BCR_SYNC : RCR_VAL;
    wire [5:0]  cfg_sel = ci[0] ? 6'b001000 : 6'b000000;     // A[19:18]: 10 BCR, 00 RCR

    function automatic [7:0] tail(input [2:0] c);   // extra slots a read keeps the chip selected
        tail = c >= 3'd3 ? 8'((c - 3'd1) >> 1) : 8'd0;
    endfunction

    // slot arithmetic of the burst: the slot the next edge puts on the pins
    wire [7:0]  n       = sl + 8'd1;
    wire        in_data = n >= b_d0 && n <= b_ld;
    wire        odd     = n[0] ^ b_d0[0];             // high halfword of a word
    wire [7:0]  d0_req  = req_write ? 8'(LC + 1) + {{6{wr_adj[1]}}, wr_adj} : 8'(LC + 1);
    wire [2:0]  ti      = 3'(({1'b0, cp} + 4'd1) >> 1);   // which mk the capture uses
    wire [15:0] cap_src = cp[0] ? cram_dq_l : cram_dq_h;

    task automatic pins_idle;
        begin
            cram_ce0_n <= 1'b1; cram_ce1_n <= 1'b1; cram_adv_n <= 1'b1; cram_we_n <= 1'b1;
            cram_oe_n <= 1'b1; cram_dq_oe <= 1'b0; cram_ub_n <= 1'b1; cram_lb_n <= 1'b1;
        end
    endtask

    // after a register write: the next one, or the pass is done
    task automatic next_reg(input logic [3:0] done_st);
        begin
            tm <= 16'd0;
            if (ci == 2'd3) begin
                st <= done_st;
                ci <= pk ? 2'd1 : 2'd0;
            end else ci <= pk ? 2'd3 : ci + 2'd1;
        end
    endtask

    always @(posedge clk) begin
        wd_take  <= 1'b0;
        rd_valid <= 1'b0;

        // ---- read capture
        mk <= {mk[3:0], 1'b0};
        mh <= {mh[3:0], 1'b0};
        if (mk[ti]) begin
            if (!mh[ti]) lo <= cap_src;
            else begin rd_data <= {cap_src, lo}; rd_valid <= 1'b1; end
        end

        case (st)
        // ---- wake each die (CE# low, no clock, no ADV#), then the power-up time
        S_WAKE: begin
            tm <= tm + 16'd1;
            case (sub)
            2'd0: begin
                cram_ce0_n <= 1'b0;
                if (tm == 16'(WAKE_CLKS)) begin cram_ce0_n <= 1'b1; sub <= 2'd1; tm <= 16'd0; end
            end
            2'd1: if (tm == 16'd15) begin sub <= 2'd2; tm <= 16'd0; end
            2'd2: begin
                cram_ce1_n <= 1'b0;
                if (tm == 16'(WAKE_CLKS)) begin cram_ce1_n <= 1'b1; sub <= 2'd3; tm <= 16'd0; end
            end
            default: if (tm == 16'd15) begin st <= S_PU; tm <= 16'd0; end
            endcase
        end
        S_PU: begin
            tm <= tm + 16'd1;
            if (tm == 16'(INIT_CLKS)) begin st <= S_ACFG; tm <= 16'd0; ci <= 2'd0; pk <= 1'b0; end
        end

        // ---- asynchronous register write, clock stopped, ASTEP clocks a step: 0 CRE high,
        // 1 CE#/ADV# low with the value on A and A/DQ, 2 ADV# high and WE# low, 5 WE# high
        // (the value is taken), 6 CE# high, 7 CRE low
        S_ACFG: begin
            tm <= tm + 16'd1;
            if (tm[ASH-1:0] == '0) case (tm[ASH+2:ASH])
            3'd0: cram_cre <= 1'b1;
            3'd1: begin
                cram_ce0_n <= ci[1]; cram_ce1_n <= !ci[1]; cram_adv_n <= 1'b0;
                cram_a <= cfg_sel; cram_dq_out <= cfg_val; cram_dq_oe <= 1'b1;
            end
            3'd2: begin cram_adv_n <= 1'b1; cram_we_n <= 1'b0; end
            3'd5: cram_we_n <= 1'b1;
            3'd6: begin cram_ce0_n <= 1'b1; cram_ce1_n <= 1'b1; end
            3'd7: begin
                cram_cre <= 1'b0; cram_dq_oe <= 1'b0;
                next_reg(pk ? S_PARKED : S_CKON);
                if (ci == 2'd3) begin
                    if (pk) parked <= 1'b1;
                    else ck_en <= 1'b1;
                end
            end
            default: ;
            endcase
        end
        S_CKON: begin                       // a few clocks with the chip deselected
            tm <= tm + 16'd1;
            if (tm == 16'd7) begin st <= S_SCFG; tm <= 16'd0; end
        end

        // ---- synchronous register write, clock running: 0 CRE high, 1 CE#/ADV#/WE# low with
        // the value on A and A/DQ (taken at that edge), 2 ADV#/WE# high, CE# low for ten edges
        // (the burst-of-one write completes after the latency of whatever BCR the die has, up
        // to code 8), 11 CE# high, 12 CRE low
        S_SCFG: begin
            tm <= tm + 16'd1;
            case (tm[3:0])
            4'd0: cram_cre <= 1'b1;
            4'd1: begin
                cram_ce0_n <= ci[1]; cram_ce1_n <= !ci[1]; cram_adv_n <= 1'b0; cram_we_n <= 1'b0;
                cram_a <= cfg_sel; cram_dq_out <= cfg_val; cram_dq_oe <= 1'b1;
            end
            4'd2: begin cram_adv_n <= 1'b1; cram_we_n <= 1'b1; end
            4'd11: begin cram_ce0_n <= 1'b1; cram_ce1_n <= 1'b1; end
            4'd12: begin
                cram_cre <= 1'b0; cram_dq_oe <= 1'b0;
                next_reg(pk ? S_CKOFF : S_IDLE);
                if (ci == 2'd3) begin
                    if (pk) ck_en <= 1'b0;
                    else init_done <= 1'b1;
                end
            end
            default: ;
            endcase
        end
        S_CKOFF: begin
            tm <= tm + 16'd1;
            if (tm == 16'd7) begin st <= S_ACFG; tm <= 16'd0; end
        end

        S_PARKED: if (!park) begin
            parked <= 1'b0; pk <= 1'b0; st <= S_ACFG; tm <= 16'd0; ci <= 2'd0;
        end

        // ---- bursts
        S_IDLE: begin
            if (req_valid && req_ready) begin
                st <= S_BURST; sl <= 8'd0; b_wr <= req_write; cp <= cap; b_bs <= req_bskip;
                b_d0  <= d0_req;
                b_ld  <= d0_req + {req_len, 1'b0} - 8'd1;
                b_end <= d0_req + {req_len, 1'b0} + (req_write ? 8'd0 : tail(cap));
                cram_ce0_n <= req_addr[21]; cram_ce1_n <= !req_addr[21];
                cram_adv_n <= 1'b0; cram_we_n <= !req_write;
                cram_a <= req_addr[20:15]; cram_dq_out <= {req_addr[14:0], 1'b0}; cram_dq_oe <= 1'b1;
                cram_ub_n <= req_write; cram_lb_n <= req_write;
            end else if (park && !rd_busy) begin
                pk <= 1'b1; init_done <= 1'b0; st <= S_SCFG; tm <= 16'd0; ci <= 2'd1;
            end
        end
        S_BURST: begin
            sl <= n;
            if (n == 8'd1) begin
                cram_adv_n <= 1'b1; cram_we_n <= 1'b1;
                if (!b_wr) cram_dq_oe <= 1'b0;
            end
            if (!b_wr && n == 8'd2) cram_oe_n <= 1'b0;
            if (b_wr) begin
                if (in_data) begin
                    // (the low half first: its upper byte is byte 1, the high half's bytes 3 and 2)
                    cram_ub_n <= odd ? b_bs[3] : b_bs[1]; cram_lb_n <= odd ? b_bs[2] : b_bs[0];
                    cram_dq_out <= odd ? whi : wdata[15:0];
                    if (!odd) whi <= wdata[31:16];
                end
                // the word for slot n+1 is taken at the next edge
                wd_take <= n + 8'd1 >= b_d0 && n < b_ld && (n[0] ^ b_d0[0]);
            end else begin
                mk[0] <= in_data;
                mh[0] <= odd;
            end
            if (n == b_end) begin pins_idle(); st <= S_IDLE; end
        end
        default: st <= S_WAKE;
        endcase

        if (rst) begin
            st <= S_WAKE; sub <= 2'd0; tm <= 16'd0; ci <= 2'd0; pk <= 1'b0;
            ck_en <= 1'b0; init_done <= 1'b0; parked <= 1'b0; cram_cre <= 1'b0;
            mk <= 5'd0; wd_take <= 1'b0; rd_valid <= 1'b0;
            pins_idle();
        end
    end
endmodule

`default_nettype wire
