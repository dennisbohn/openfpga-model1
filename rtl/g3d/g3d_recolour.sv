// SPDX-License-Identifier: GPL-3.0-or-later
//
// g3d_recolour: the colours of a picture's records made again from their colour inputs, with the
// palette as it is now (recolour() of tools/hw3d_model.py, what geo_ucode's colour() makes).
//
// Why: MAME renders a list with the palette of the moment it renders. Star Wars writes some 45
// 3D palette entries right after a flip, about 40 lines before that moment; a picture started
// early (g3d_top's speculative and flip starts) has its colours by then. Rather than making the
// whole picture again (geometry, sort, edges: more than a frame in a busy scene), g3d_top has
// this unit rewrite the colour of every record and then runs the edge walk again.
//
// A record (8 words, g3d_sortedge's header): w1 {above 31, inherit 30, moire 16, half 15,
// colour 14:0}, w6 the colour inputs {object 31, brightness 30:24, the colour word 15:0}. Per
// record: the line is read, the palette entry (via g3d_geo's palette copy), three words of the
// colour table, and w1 is written with bits 15:0 new. The records are those the engines wrote
// for the picture: engine k's area from REC<k>_W, n<k> lines (g3d_geo's counts, latched by
// g3d_top with the picture). The memory port is the edge walk's (g3d_mem client 3), which waits
// meanwhile; g3d_top sends the record areas of the picture's set (m_hi) as for B and C.
//
//   colour inputs: obj, lum (7 bits), tx (16 bits); moire from w1
//   obj = 0, moire, tx[9:0] = 0: the backdrop pen, palette entry 0 p:
//            {~p[15], p[4:0], p[9:5], p[14:10]}  (bit 15: half brightness), no colour table
//   else     c = palette[1000 | tx[9:0]]; obj and tx[11:10] = 1 and odd: c = {c[4:0], c[14:10], c[9:5]}
//            (R G B <- G B R); obj and tx[10]: lum = 3F; channel k (R, G, B = c[4:0], c[9:5],
//            c[14:10]): the table word XLAT_W + 1000*k + (c_k << 7 | lum >> 1), its low half for
//            an even lum, the high half for an odd one, bits 7:3 of it
`default_nettype none

module g3d_recolour #(
    parameter logic [23:0] REC0_W = 24'hBA0000,
    parameter logic [23:0] REC1_W = 24'hBB0000,
    parameter logic [23:0] XLAT_W = 24'h244000    // the colour table (byte 910000), two entries a word
) (
    input  logic        clk,
    input  logic        rst,
    input  logic        start,      // a pulse, while not busy
    input  logic        odd,        // the frame parity of the render the colours are for
    input  logic [13:0] n0,         // record lines in engine 0's area
    input  logic [13:0] n1,         // ... in engine 1's
    output logic        busy,
    // the memory port (g3d_mem's client shape: one job at a time)
    output logic        m_valid,
    input  logic        m_ready,
    output logic        m_write,
    output logic        m_line,
    output logic [23:0] m_addr,
    output logic [31:0] m_wdata,
    input  logic        m_rvalid,
    input  logic [31:0] m_rdata,
    // the palette (g3d_geo): index 0-3FF = entries 1000-13FF, 400 = entry 0
    output logic        p_req,
    output logic [10:0] p_idx,
    input  logic        p_ack,
    input  logic [15:0] p_q
);

  typedef enum logic [3:0] {S_IDLE, S_AREA, S_RD, S_RW, S_PAL, S_PW, S_XL, S_XW, S_WR, S_WW} st_t;
  st_t         s;
  logic        area;            // the area being walked
  logic [13:0] idx, cnt;        // the record line in it, lines in it
  logic [2:0]  wn;              // words of the line read so far
  logic [31:0] w1, w6;
  logic [15:0] c;               // the palette entry (rotated for blinking)
  logic [6:0]  lum;
  logic [1:0]  ch;              // the table read under way: 0 R, 1 G, 2 B
  logic [14:0] col;
  logic        acc;             // the job under way was taken: read words before that are not ours

  wire        obj   = w6[31];
  wire [15:0] tx    = w6[15:0];
  wire        backdrop = !obj && w1[16] && tx[9:0] == 10'd0;
  wire [23:0] base  = area ? REC1_W : REC0_W;
  wire [23:0] rline = base + {7'd0, idx[12:0], 3'b000};
  wire [4:0]  ck    = ch == 2'd0 ? c[4:0] : ch == 2'd1 ? c[9:5] : c[14:10];
  wire [23:0] xadr  = XLAT_W + {10'd0, ch, 12'd0} + {12'd0, ck, 1'b0, lum[6:1]};   // entry (ck << 8 | lum) >> 1
  wire [15:0] xh    = lum[0] ? m_rdata[31:16] : m_rdata[15:0];

  assign busy = s != S_IDLE;

  always_ff @(posedge clk) begin
    if (rst) begin
      s <= S_IDLE; m_valid <= 1'b0; p_req <= 1'b0;
    end else begin
      unique case (s)
        S_IDLE: if (start) begin area <= 1'b0; idx <= '0; cnt <= n0; s <= S_AREA; end
        // the next record, or the next area, or done
        S_AREA: begin
          if (idx < cnt) begin
            m_valid <= 1'b1; m_write <= 1'b0; m_line <= 1'b1; m_addr <= rline; wn <= '0; acc <= 1'b0;
            s <= S_RD;
          end else if (!area) begin area <= 1'b1; idx <= '0; cnt <= n1; end
          else s <= S_IDLE;
        end
        // the record's line: words 1 and 6 kept
        S_RD: begin
          if (m_valid && m_ready) begin m_valid <= 1'b0; acc <= 1'b1; end
          if (m_rvalid && acc) begin
            if (wn == 3'd1) w1 <= m_rdata;
            if (wn == 3'd6) w6 <= m_rdata;
            wn <= wn + 3'd1;
            if (wn == 3'd7) s <= S_RW;
          end
        end
        // (one clock for w1, w6 to settle) the palette entry
        S_RW: begin
          p_req <= 1'b1; p_idx <= backdrop ? 11'h400 : {1'b0, tx[9:0]};
          lum <= (obj && tx[10]) ? 7'h3F : w6[30:24];
          s <= S_PAL;
        end
        S_PAL: if (p_ack) begin
          p_req <= 1'b0;
          if (backdrop) begin
            col <= {p_q[4:0], p_q[9:5], p_q[14:10]};
            c   <= {~p_q[15], 15'd0};             // (bit 15 kept here for the write)
            s   <= S_WR;
          end else begin
            c  <= (obj && tx[11:10] == 2'b01 && odd) ? {1'b0, p_q[4:0], p_q[14:10], p_q[9:5]} : p_q;
            ch <= 2'd0;
            s  <= S_PW;
          end
        end
        // the three table words
        S_PW: begin
          m_valid <= 1'b1; m_write <= 1'b0; m_line <= 1'b0; m_addr <= xadr; acc <= 1'b0;
          s <= S_XL;
        end
        S_XL: begin
          if (m_valid && m_ready) begin m_valid <= 1'b0; acc <= 1'b1; end
          if (m_rvalid && acc) begin
            unique case (ch)
              2'd0: col[14:10] <= xh[7:3];
              2'd1: col[9:5]   <= xh[7:3];
              default: col[4:0] <= xh[7:3];
            endcase
            if (ch == 2'd2) begin c[15] <= 1'b0; s <= S_WR; end
            else begin ch <= ch + 2'd1; s <= S_PW; end
          end
        end
        // w1 with the new colour
        S_WR: begin
          m_valid <= 1'b1; m_write <= 1'b1; m_line <= 1'b0; m_addr <= rline + 24'd1;
          m_wdata <= {w1[31:16], c[15], col};
          s <= S_WW;
        end
        S_WW: if (m_valid && m_ready) begin
          m_valid <= 1'b0; idx <= idx + 14'd1; s <= S_AREA;
        end
        default: s <= S_IDLE;
      endcase
    end
  end

endmodule

`default_nettype wire
