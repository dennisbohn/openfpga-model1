// SPDX-License-Identifier: GPL-3.0-or-later
//
// m1_log: a recorder of what the 3D layer and the memory do, frame by frame, for finding out on
// the Pocket what the simulations do not show. It only watches; its words go into a ring in the
// SDRAM (1 MB from byte 2F00000, the Pocket's data slot "Log", written to the SD card when the
// core is left or the Pocket sleeps). tools/m1_log.py reads the file.
//
// Words (32 bits, little-endian in the file):
//   buffer word 0: 0x4D314C47 (the magic), word 1: the next ring word (counting from 16), written
//   once a frame; words 16..: the ring.
//   event   {code 5, data 6, t 21}: t = clocks since the last vd (saturating) when the word is
//           written (an event waits for the memory: a few clocks to a few hundred late)
//   value   {code 5, value 27}: the codes from 16 up, after each frame's VD event
//
// Codes (see tools/m1_log.py):
//    1 VD {odd, list1, auto flip, 3D on}     2 VB        3 FLIP {list1}
//    4 LW begin {list}  5 LW end {writes / 32}  6 PAL begin  7 PAL end {writes}
//    8 QA {spec, qa}     9 QB {qb}            10 READY (a picture is ready; values 11, 12 follow)
//   11 work clocks      12 budget clocks      13 TAKEN    14 MISSED    15 VB restart
//   16 frame   17 SDRAM busy clocks   18 3D waits for the SDRAM (clocks)   19 3D jobs
//   20 V60 jobs   21 2D jobs   25 PSRAM 0 job waits (clocks)   26 PSRAM 1 job waits (clocks)
//   27 late rows
// A burst of list or palette writes ends when no write came for 2048 clocks. The values count
// from the previous frame's writing of the same value to this one's (a few clocks apart). An
// event that comes again before it was written is written once (with the later data).
`default_nettype none

module m1_log #(
    parameter logic [25:2] BASE  = 24'hBC0000,     // byte 2F00000
    parameter int          WORDS = 262144          // 1 MB
) (
    input  logic        clk,
    input  logic        rst,
    // watched
    input  logic        vd, vb, flip, list1, odd, auto_flip, enabled,
    input  logic        lw0, lw1, pal_w,
    input  logic [2:0]  qa,
    input  logic [3:0]  qb,
    input  logic        spec,
    input  logic        work_valid,
    input  logic [23:0] work_clocks, budget_clocks,   // held by g3d_top until the next picture
    input  logic        taken, missed, vb_restart, late_row,
    input  logic        sd_busy, w3d, t3d, tcpu, tvid, tsnd, ttgp, tiob,
    input  logic        p0_wait, p1_wait,
    // the memory: one write at a time
    output logic        m_valid,
    output logic [25:2] m_addr,
    output logic [31:0] m_wdata,
    input  logic        m_ready
);

  logic [20:0] t;
  always_ff @(posedge clk) t <= (rst || vd) ? 21'd0 : (t == 21'h1FFFFF ? t : t + 21'd1);

  // ------------------------------------------------------------------ events
  // pending flags; kinds 0 VD, 1 VB, 2 FLIP, 3 LW, 4 LW end, 5 PAL, 6 PAL end, 7 QA, 8 QB, 9 READY,
  // 10 TAKEN, 11 MISSED, 12 VB restart
  localparam int NE = 13;
  logic [NE-1:0] pend;
  logic [3:0]    d_vd, d_qa, d_qb;
  logic          d_flip, d_lw;
  logic [5:0]    d_lwe, d_pale;
  logic [10:0]   lw_q, pal_q, lw_n;
  logic [5:0]    pal_n;
  logic          lw_on, pal_on;
  logic [2:0]    qa_d;
  logic [3:0]    qb_d;
  logic [1:0]    wk_left;               // READY's two values still to write

  // ------------------------------------------------------------------ the values of a frame
  // 0 frame, 1 SDRAM busy, 2 3D waits, 3 3D jobs, 4 V60 jobs, 5 2D jobs, 6 PSRAM 0 waits,
  // 7 PSRAM 1 waits, 8 late rows (codes 16..21, 25..27)
  localparam int NV = 9;
  logic [20:0]   v [1:NV-1];
  logic [NV-1:0] v_pend;
  logic [15:0]   frame;
  wire  [NV-1:1] v_inc = {late_row, p1_wait, p0_wait, tvid, tcpu, t3d, w3d && !t3d, sd_busy};

  // ------------------------------------------------------------------ the writer
  logic [17:0] wi;                       // next ring word (from 16)
  logic [1:0]  hs;                       // the header: 0 not due, 1 its magic, 2 its ring index
  wire  [17:0] wi_n = wi == 18'(WORDS - 1) ? 18'd16 : wi + 18'd1;

  function automatic logic [3:0] first(input logic [15:0] b);
    first = 4'd0;
    for (int i = 15; i >= 0; i--) if (b[i]) first = 4'(i);
  endfunction

  always_ff @(posedge clk) begin
    if (rst) begin
      pend <= '0; v_pend <= '0; frame <= '0; wk_left <= '0;
      lw_on <= 1'b0; pal_on <= 1'b0; lw_q <= '0; pal_q <= '0; lw_n <= '0; pal_n <= '0;
      qa_d <= '0; qb_d <= '0;
      m_valid <= 1'b0; wi <= 18'd16; hs <= 2'd0;
      for (int i = 1; i < NV; i++) v[i] <= '0;
    end else begin
      logic [NE-1:0] p;
      p = pend;

      // ---- the values: counted every clock (a value being written below starts again)
      for (int i = 1; i < NV; i++) if (v_inc[i]) v[i] <= v[i] + 21'd1;

      // ---- the writer: a word taken, then the next one (an event, READY's values, the frame's
      // values, the header). Only events pending since an earlier clock: their data hold now.
      // (address and word are set together; a ring word moves the index on when it is set)
      if (m_valid && m_ready) m_valid <= 1'b0;
      if (!m_valid || m_ready) begin
        if (wk_left != 2'd0) begin
          m_valid <= 1'b1; m_addr <= BASE + 24'(wi); wi <= wi_n;
          m_wdata <= wk_left == 2'd2 ? {5'd11, 3'd0, work_clocks} : {5'd12, 3'd0, budget_clocks};
          wk_left <= wk_left - 2'd1;
        end else if (pend != '0) begin
          logic [3:0] k;
          logic [4:0] code;
          logic [5:0] d;
          k = first(16'(pend));
          code = k <= 4'd9 ? 5'(k) + 5'd1 : 5'(k) + 5'd3;
          case (k)
            4'd0:    d = {d_vd, 2'b00};
            4'd2:    d = {5'd0, d_flip};
            4'd3:    d = {5'd0, d_lw};
            4'd4:    d = d_lwe;
            4'd6:    d = d_pale;
            4'd7:    d = {d_qa[3], 2'd0, d_qa[2:0]};
            4'd8:    d = {2'd0, d_qb};
            default: d = 6'd0;
          endcase
          m_valid <= 1'b1; m_addr <= BASE + 24'(wi); wi <= wi_n; m_wdata <= {code, d, t};
          if (k == 4'd9) wk_left <= 2'd2;
          p[k] = 1'b0;
        end else if (v_pend != '0) begin
          logic [3:0] i;
          i = first(16'(v_pend));
          m_valid <= 1'b1; m_addr <= BASE + 24'(wi); wi <= wi_n;
          if (i == 4'd0) m_wdata <= {5'd16, 11'd0, frame};
          else begin
            m_wdata <= {i <= 4'd5 ? 5'd16 + 5'(i) : 5'd19 + 5'(i), 6'd0, v[i]};
            v[i] <= v_inc[i] ? 21'd1 : 21'd0;
          end
          v_pend[i] <= 1'b0;
          if (i == 4'(NV - 1)) hs <= 2'd1;
        end else if (hs == 2'd1) begin
          m_valid <= 1'b1; m_addr <= BASE; m_wdata <= 32'h4D314C47; hs <= 2'd2;
        end else if (hs == 2'd2) begin
          m_valid <= 1'b1; m_addr <= BASE + 24'd1; m_wdata <= {14'd0, wi}; hs <= 2'd0;
        end
      end

      // ---- the events of this clock
      if (vd)   begin p[0] = 1'b1; d_vd <= {odd, list1, auto_flip, enabled}; end
      if (vb)   p[1] = 1'b1;
      if (flip) begin p[2] = 1'b1; d_flip <= list1; end
      if (lw0 || lw1) begin
        lw_q <= '0; lw_n <= lw_n + 11'd1;
        if (!lw_on) begin lw_on <= 1'b1; lw_n <= 11'd1; p[3] = 1'b1; d_lw <= lw1; end
      end else if (lw_on) begin
        if (lw_q == 11'd2047) begin lw_on <= 1'b0; p[4] = 1'b1; d_lwe <= lw_n[10:5]; end
        else lw_q <= lw_q + 11'd1;
      end
      if (pal_w) begin
        pal_q <= '0; pal_n <= pal_n == 6'd63 ? pal_n : pal_n + 6'd1;
        if (!pal_on) begin pal_on <= 1'b1; pal_n <= 6'd1; p[5] = 1'b1; end
      end else if (pal_on) begin
        if (pal_q == 11'd2047) begin pal_on <= 1'b0; p[6] = 1'b1; d_pale <= pal_n; end
        else pal_q <= pal_q + 11'd1;
      end
      qa_d <= qa; qb_d <= qb;
      if (qa != qa_d) begin p[7] = 1'b1; d_qa <= {spec, qa}; end
      if (qb != qb_d) begin p[8] = 1'b1; d_qb <= qb; end
      if (work_valid) p[9] = 1'b1;
      if (taken) p[10] = 1'b1;
      if (missed) p[11] = 1'b1;
      if (vb_restart) p[12] = 1'b1;
      pend <= p;
      if (vd) begin v_pend <= '1; frame <= frame + 16'd1; end
    end
  end

endmodule

`default_nettype wire
