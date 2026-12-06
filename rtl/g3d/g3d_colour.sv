// SPDX-License-Identifier: GPL-3.0-or-later
//
// g3d_colour: the colours of the quad records, made beside the two geometry engines (stage A) instead
// of by them (2026-11-22: the colour recipe was 12 % of stage A's clocks in Star Wars' heaviest
// scenes, most of it waiting for the colour table in the SDRAM).
//
// An engine writes its record as before (tools/geo_ucode.py's emit(): w0 the key, w1 {above 31,
// inherit 30, moire 16}, w2-w5 the points, w6 {object 31, brightness 30:24, the colour RAM entry
// 23:0 (colour address - 40000)}, w7 zero). g3d_geo gives its w1 and w6 to this unit (w1_we, w6_we),
// which reads the colour word tx from the colour RAM (TGP_W, two entries a word), makes the colour and
// has the record's w1 {w1[31:16], half 15, colour 14:0} and w6 {object, brightness, 0, tx} (the record
// as the engine made it before, tools/hw3d_model.py's) for the engine's port (r_rdy, r_w1, r_w6), which
// writes the record as one line with them (g3d_eport; r_done: it is written). The list
// walker writes the colour RAM (command 4) only when this unit is idle as well (g3d_walker x_idle), so
// a record gets the colour word of its place in the list. The colour from tx, as tools/hw3d_model.py's
// recolour() and the engine's colour() make it (what was rtl/g3d/g3d_recolour.sv):
//   obj = 0, moire, tx[9:0] = 0: the backdrop pen, palette entry 0 p: {~p[15], p[4:0], p[9:5], p[14:10]}
//   else  c = palette[1000 | tx[9:0]]; obj and tx[11:10] = 1 and odd: c = {c[4:0], c[14:10], c[9:5]}
//         (blinking); obj and tx[10]: brightness 3F; channel k (c[4:0], c[9:5], c[14:10]): the
//         colour table word XLAT_W + 1000*k + (c_k << 7 | lum >> 1), its low half for an even
//         brightness, the high half for an odd one, bits 7:3 of it -> colour bits 14:10, 9:5, 4:0.
// The palette is the picture's copy (g3d_geo), the colour table the game's own (the system's
// writes at byte 910000): nothing here belongs to one game.
//
// One record at a time (the colour word, the palette, three table reads - or none: the colour before).
// Each engine has one place for a record (its w6 waits while the place is taken, w6_ok low) from its w6
// until the record is written; the unit works on the record in a place that has no colour yet. Of a
// record only what matters is kept (2026-11-22, for room): w1's bits 31, 30, 16 (the engine sets no
// others), w6's object, brightness and the colour RAM entry (19 bits: the colour RAM has 80000
// entries), then its colour and colour word.
`default_nettype none

module g3d_colour #(
    parameter logic [23:0] XLAT_W = 24'h244000,   // the colour table (byte 910000), two entries a word
    parameter logic [23:0] TGP_W  = 24'hB00000    // the colour RAM, two entries a word
) (
    input  logic             clk,
    input  logic             rst,
    input  logic             odd,          // the picture's frame parity (blinking colours)
    // the engines' record writes
    input  logic [1:0]       w1_we,        // engine k's w1 (not written to the memory)
    input  logic [1:0]       w6_we,        // engine k's w6, taken now (only while w6_ok)
    output logic [1:0]       w6_ok,
    input  logic [1:0][31:0] e_data,
    output logic             busy,
    input  logic             flush,        // what a colour is made from may have changed (see ck_v)
    // the palette copy (g3d_geo): index 0-3FF = entries 1000-13FF, 400 = entry 0
    output logic             p_req,
    output logic [10:0]      p_idx,
    input  logic             p_ack,
    input  logic [15:0]      p_q,
    // the records' colour words for the engines' ports (g3d_eport)
    output logic [1:0]       r_rdy,
    output logic [1:0][31:0] r_w1,
    output logic [1:0][31:0] r_w6,
    input  logic [1:0]       r_done,
    // the memory port: reads (g3d_mem's client shape, shared with the list walker in g3d_geo)
    output logic             m_valid,
    input  logic             m_ready,
    output logic [23:0]      m_addr,
    input  logic             m_rvalid,
    input  logic [31:0]      m_rdata
);

  // per engine: its last w1's flags {31, 30, 16} and its place: the record's flags, {object, brightness,
  // colour RAM entry}; then (pr) its colour {half, colour 15} and colour word
  logic [1:0][2:0]  l1;
  logic [1:0]       pv, pr;
  logic [1:0][2:0]  pf;
  logic [1:0][26:0] p6;
  logic [1:0][15:0] pc, pt;
  assign w6_ok = ~pv;
  assign r_rdy = pr;
  always_comb
    for (int k = 0; k < 2; k++) begin
      r_w1[k] = {pf[k][2], pf[k][1], 13'd0, pf[k][0], pc[k]};
      r_w6[k] = {p6[k][26:19], 8'd0, pt[k]};
    end

  typedef enum logic [2:0] {S_IDLE, S_TR, S_TW, S_RW, S_PAL, S_PW, S_XL, S_OUT} st_t;
  st_t         s;
  logic        cur;                  // the place being worked on
  logic        rr;                   // the place taken next, if both wait
  logic [15:0] tx;                   // the colour word
  logic [15:0] c;                    // the palette entry (rotated for blinking); bit 15 the half bit
  logic [6:0]  lum;
  logic [1:0]  ch;                   // the table read under way: 0 R, 1 G, 2 B
  logic [14:0] col;
  logic        acc;                  // the read job was taken: words before that are not ours
  // THE COLOUR BEFORE (2026-12-01). A record with the same flags, object bit, brightness and colour RAM entry as
  // the record coloured last gets the same colour: tx, c[15] and col still hold it, and the four reads are left
  // out (in Star Wars' jump to light speed nearly every record: 4,500 a picture, each read a job of its own
  // beside the engines' record writes). flush forgets it: the walker writes (the colour RAM by command 4; its
  // copy of the list, so every picture starts without one - the palette copy and the blinking are a picture's).
  logic        ck_v;
  logic [27:0] ck_key;
  wire  [27:0] key = {pf[cur][0], p6[cur]};

  wire [2:0]  fl       = pf[cur];
  wire        obj      = p6[cur][26];
  wire [6:0]  lum_in   = p6[cur][25:19];
  wire [18:0] ent      = p6[cur][18:0];
  wire        backdrop = !obj && fl[0] && tx[9:0] == 10'd0;     // fl[0] = w1 bit 16, moire
  wire [4:0]  ck       = ch == 2'd0 ? c[4:0] : ch == 2'd1 ? c[9:5] : c[14:10];
  wire [23:0] xadr     = XLAT_W + {10'd0, ch, 12'd0} + {12'd0, ck, 1'b0, lum[6:1]};
  wire [15:0] xh       = lum[0] ? m_rdata[31:16] : m_rdata[15:0];
  wire [1:0]  todo     = pv & ~pr;                               // records without a colour yet
  wire        take1    = todo[1] && (!todo[0] || rr);

  assign busy = s != S_IDLE || pv != 2'b00;

  always_ff @(posedge clk) begin
    if (rst) begin
      s <= S_IDLE; m_valid <= 1'b0; p_req <= 1'b0; pv <= 2'b00; pr <= 2'b00; rr <= 1'b0; ck_v <= 1'b0;
    end else begin
      if (flush) ck_v <= 1'b0;
      for (int k = 0; k < 2; k++) begin
        if (w1_we[k]) l1[k] <= {e_data[k][31], e_data[k][30], e_data[k][16]};
        if (w6_we[k]) begin
          pv[k] <= 1'b1; pf[k] <= l1[k];
          p6[k] <= {e_data[k][31:24], e_data[k][18:0]};
        end
      end
      unique case (s)
        S_IDLE: if (todo != 2'b00) begin
          cur <= take1;
          rr  <= !take1;
          s   <= S_TR;
        end
        // the colour word: entry e of the colour RAM is the half e[0] of word e >> 1
        S_TR: if (ck_v && ck_key == key && !flush) s <= S_OUT;
        else begin
          m_valid <= 1'b1; m_addr <= TGP_W + {6'd0, ent[18:1]}; acc <= 1'b0;
          ck_v <= 1'b0;
          s <= S_TW;
        end
        S_TW: begin
          if (m_valid && m_ready) begin m_valid <= 1'b0; acc <= 1'b1; end
          if (m_rvalid && acc) begin
            tx <= ent[0] ? m_rdata[31:16] : m_rdata[15:0];
            s  <= S_RW;
          end
        end
        // the palette entry, the brightness
        S_RW: begin
          p_req <= 1'b1; p_idx <= backdrop ? 11'h400 : {1'b0, tx[9:0]};
          lum <= (obj && tx[10]) ? 7'h3F : lum_in;
          s <= S_PAL;
        end
        S_PAL: if (p_ack) begin
          p_req <= 1'b0;
          if (backdrop) begin
            col <= {p_q[4:0], p_q[9:5], p_q[14:10]};
            c   <= {~p_q[15], 15'd0};
            s   <= S_OUT;
          end else begin
            c  <= (obj && tx[11:10] == 2'b01 && odd) ? {1'b0, p_q[4:0], p_q[14:10], p_q[9:5]} : p_q;
            ch <= 2'd0;
            s  <= S_PW;
          end
        end
        // the three table words
        S_PW: begin
          m_valid <= 1'b1; m_addr <= xadr; acc <= 1'b0;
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
            if (ch == 2'd2) begin c[15] <= 1'b0; s <= S_OUT; end
            else begin ch <= ch + 2'd1; s <= S_PW; end
          end
        end
        // the record's colour words are there for its engine's port; the next record
        S_OUT: begin
          pc[cur] <= {c[15], col}; pt[cur] <= tx; pr[cur] <= 1'b1;
          if (!flush) begin ck_v <= 1'b1; ck_key <= key; end
          s <= S_IDLE;
        end
        default: s <= S_IDLE;
      endcase
      for (int k = 0; k < 2; k++) if (r_done[k]) begin pv[k] <= 1'b0; pr[k] <= 1'b0; end
    end
  end

endmodule

`default_nettype wire
