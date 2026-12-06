// SPDX-License-Identifier: GPL-3.0-or-later
//
// g3d_edge: stage C of the 3D layer (docs/stage4.md). The quads of the order stream, in
// drawing order, become one span a row, appended to that row's list in memory. This is
// EdgeWalker.quad of tools/hw3d_model.py (fill_quad of MAME's model1_v.cpp in 32-bit integer
// arithmetic):
//   - the four points are classified: two distinct points make a line (Bresenham, cut to the
//     scissor rectangle first as draw_wireframe_line does), one row a single span from the
//     smallest to the largest x;
//   - otherwise the outline is walked from the top vertex down both sides; each edge's slope
//     is (dx << 16) / dy truncated toward zero (one division an edge); rows from the upper
//     vertex row up to but not including the lower, x in 16.16; edges that start above the
//     scissor rectangle are advanced to it (a multiplication); the last row is one span from
//     the two edge positions (lost if they are in the wrong order);
//   - every span is cut to the scissor rectangle of its group, split into pieces of at most
//     128 dots, each piece preceded by a modifier word when the colour has half brightness.
//
// The walk is a microprogram (tools/g3d_edge_ucode.py -> g3d_edge_ucode.mem, 512 x 40 bits in
// two M10K; the file must sit next to the Quartus project, or UCODE names it) on a small
// engine: 16 registers of 33 bits (two MLAB copies for two read ports), one adder (A+B, A-B,
// B-A, |B|, B), A>>1, A&B, flags N and Z; operand B from a register, a constant, a point of the
// record (vertex indices ps1, ps2 kept in hardware), or a special value (the scissor, the
// slopes sl1/sl2, the divider's quotient and remainder, the point scan's results). Helpers:
// SCAN (one point a word: the two distinct points, the top vertex, the y range), QD and EPD
// (four-way dispatches: the kind of quad; where an edge pair lies against the scissor rows),
// DIV/DIV1/DIV2 (radix 4, 16 clocks, the walk goes on meanwhile; reading the result waits),
// SPAN (the integer parts of two 16.16 positions cut to the scissor, queued for the emitter
// with the row YR, YR+1), RUN (a line's run on row YR). The sequencer works on the word on
// the ROM's output while the word before it executes (a branch sees flags two words back,
// the assembler keeps that), one level of subroutine. Spans wait in a 16-entry queue for the
// emitter, which writes them while the walker goes on.
//
// Exactness: the outline walk, the slopes, the scissor and the splitting are MAME's integer
// arithmetic and exact. The cut of a line to the scissor is computed in exact rational
// arithmetic; MAME computes it in double precision. The two differ where an end's exact
// coordinate is a half-integer and the double rounding of t*cd lands beside it (18 of 90,747
// random cut lines, tools/g3d_cut_check.py; Virtua Racing never cuts a line).
//
// Span lists, per picture (pic), layer (the record's `above` bit) and row: chains of 8-word
// blocks in the picture's span area, seven span words and a link word (the next block's
// number). The first block of (layer, row) is block layer*384 + row; further blocks are
// taken in order from 768 on. The row table on chip (1,536 entries, one port for this block
// and one for g3d_rowfill) holds for (picture, layer, row) the last block and the number of
// words in it:
//   address (2*picture + layer) * 384 + row,  entry {last block [15:3], words [2:0]}
// At start the picture's half of the table is set to empty lists (768 clocks).
//
// Inputs: the order stream of g3d_sort (per group a count word, then the records' line
// addresses), the records (one line read each: w1 {above [31], moire [16], half [15],
// colour [14:0]}, w2..w5 the points {y[15:0], x[15:0]}), the group table (scissor
// x left [63:48], x right [47:32], y top [31:16], y bottom [15:0], already limited to the
// screen; plain RAM read port, one clock of latency, data following the address).
// Words are span words {x left [31:23], length-1 [22:16], moire [15], colour [14:0]} or
// the modifier FF800000.
//
// Assumptions: the scissor lies on the screen (so a cut line's dots are all on screen and
// rows are 0..383); points fit 16 bits (w1's `wide` bit is not looked at, as in the model);
// memory jobs of this port are executed in the order they are taken. When the span area of
// a picture runs out (8,192 blocks), further words are dropped and `overflow` is set.
module g3d_edge #(
    parameter logic [25:0] ORDER_BASE = 26'h3140000,  // line aligned
    parameter logic [25:0] SPAN0_BASE = 26'h30A0000,  // span blocks of picture 0 (256 KB)
    parameter logic [25:0] SPAN1_BASE = 26'h30E0000,  // ... of picture 1
    parameter              UCODE = "g3d_edge_ucode.mem"
) (
    input  logic        clk,
    input  logic        rst,
    input  logic        start,          // pulse: build picture `pic` from groups 0 .. n_groups-1
    input  logic        pic,
    input  logic [6:0]  n_groups,
    output logic        busy,
    output logic        done,           // pulse: the span lists and the row table are complete
    output logic        overflow,       // the span area ran out (words were dropped)

    output logic [5:0]  gt_addr,
    input  logic [85:0] gt_data,

    input  logic [10:0] rt_addr,        // the row table for g3d_rowfill
    output logic [15:0] rt_data,

    output logic        m_valid,
    input  logic        m_ready,
    output logic        m_write,
    output logic        m_line,
    output logic [25:2] m_addr,
    output logic [31:0] m_wdata,
    input  logic        m_rvalid,
    input  logic [31:0] m_rdata
);
  localparam logic [13:0] STATIC_BLOCKS = 14'd768;

  // ================================================================== control
  typedef enum logic [1:0] {M_IDLE, M_CLR, M_RUN} mstate_t;
  mstate_t     ms;
  logic        pic_l;
  logic [9:0]  ci;                                   // clearing: entry
  assign busy = (ms != M_IDLE);

  // ================================================================== fetching
  // Order lines go into the order queue, record lines into one of two record slots; a tag
  // a line says where its words go (data return in the order the reads were taken).
  (* ramstyle = "MLAB, no_rw_check" *) logic [20:0] oq [0:15];
  (* ramstyle = "MLAB, no_rw_check" *) logic [31:0] rb [0:15];
  logic [3:0]  oq_wp, oq_rp;
  logic [4:0]  oq_cnt, oq_held;
  logic [13:0] ol;                                   // next order line
  logic [1:0]  tg [0:3];                             // {record, slot}
  logic [1:0]  tg_wp, tg_rp;
  logic [2:0]  tg_cnt;
  logic [2:0]  aw;                                   // word of the line arriving
  logic        f_run;                                // records are still to be fetched
  logic [6:0]  pf_g;                                 // group being fetched
  logic [14:0] pf_left;                              // its records not yet fetched
  logic [1:0]  sv, srdy;                             // slot holds a record; its words are in
  logic [6:0]  sg [0:1];                             // slot's group
  logic        ps, ws;                               // slot to fill next; slot the walker takes
  logic        rq_v, rq_slot;                        // a record line to ask for
  logic [20:0] rq_la;
  logic        q_free;                               // the walker is done with its slot

  wire [20:0] oq_head = oq[oq_rp];
  wire        ol_want = f_run && oq_held <= 5'd8 && tg_cnt != 3'd4 && !rq_v;
  wire        rq_want = rq_v && tg_cnt != 3'd4;
  wire        oq_pop  = (ms == M_RUN) && f_run && !rq_v && oq_cnt != 0 && (pf_left == 0 || !sv[ps]);

  // ================================================================== emitter (declared early)
  typedef enum logic [1:0] {E_IDLE, E_RD, E_W, E_WB} estate_t;
  estate_t     es;
  logic        ej_v;                                 // a span waiting or being written
  logic        ej_layer, ej_half, ej_moire;          // the oldest span of the queue
  logic [8:0]  ej_y, ej_a, ej_b;
  logic [14:0] ej_col;
  logic [4:0]  sq_n;                                 // spans in the queue
  logic        e_wr;                                 // the emitter wants a write
  logic [23:0] e_addr;
  logic [31:0] e_data;
  wire         ej_free = sq_n != 5'd16;              // the span queue can take a span

  wire rd_any  = rq_want || ol_want;
  assign m_valid = rd_any || e_wr;
  assign m_write = !rd_any;
  assign m_line  = rd_any;
  assign m_addr  = rq_want ? {rq_la, 3'b000} : ol_want ? (ORDER_BASE[25:2] + {7'd0, ol, 3'b000}) : e_addr;
  assign m_wdata = e_data;
  wire rd_take = rd_any && m_ready;
  wire e_take  = !rd_any && e_wr && m_ready;

  always_ff @(posedge clk)
    if (m_rvalid) begin
      if (tg[tg_rp][1]) rb[{tg[tg_rp][0], aw}] <= m_rdata;
      else oq[oq_wp] <= m_rdata[20:0];
    end

  always_ff @(posedge clk) begin
    if (rd_take) begin
      tg[tg_wp] <= {rq_want, rq_slot};
      tg_wp <= tg_wp + 1'd1;
      if (rq_want) rq_v <= 1'b0;
      else ol <= ol + 1'd1;
    end
    if (m_rvalid) begin
      aw <= aw + 1'd1;
      if (!tg[tg_rp][1]) oq_wp <= oq_wp + 1'd1;
      if (aw == 3'd7) begin
        tg_rp <= tg_rp + 1'd1;
        if (tg[tg_rp][1]) srdy[tg[tg_rp][0]] <= 1'b1;
      end
    end
    tg_cnt <= tg_cnt + (rd_take ? 3'd1 : 3'd0) - ((m_rvalid && aw == 3'd7) ? 3'd1 : 3'd0);
    oq_cnt <= oq_cnt + ((m_rvalid && !tg[tg_rp][1]) ? 5'd1 : 5'd0) - (oq_pop ? 5'd1 : 5'd0);
    oq_held <= oq_held + ((rd_take && !rq_want) ? 5'd8 : 5'd0) - (oq_pop ? 5'd1 : 5'd0);
    // the order stream: count words and record addresses
    if (oq_pop) begin
      oq_rp <= oq_rp + 1'd1;
      if (pf_left == 0) begin                       // a group's count word
        if (oq_head == 0) begin
          pf_g <= pf_g + 1'd1;
          if (pf_g + 1'd1 == n_groups) f_run <= 1'b0;
        end else pf_left <= oq_head[14:0];
      end else begin                                 // a record into slot ps
        rq_v <= 1'b1;
        rq_la <= oq_head;
        rq_slot <= ps;
        sv[ps] <= 1'b1;
        sg[ps] <= pf_g;
        ps <= !ps;
        pf_left <= pf_left - 1'd1;
        if (pf_left == 1) begin
          pf_g <= pf_g + 1'd1;
          if (pf_g + 1'd1 == n_groups) f_run <= 1'b0;
        end
      end
    end
    if (q_free) begin                                // the walker is done with its slot
      sv[ws] <= 1'b0;
      srdy[ws] <= 1'b0;
      ws <= !ws;
    end
    if (ms == M_CLR && ci == 10'd767) f_run <= (n_groups != 0);
    if (rst || (ms == M_IDLE && start)) begin
      oq_wp <= '0; oq_rp <= '0; oq_cnt <= '0; oq_held <= '0; ol <= '0;
      tg_wp <= '0; tg_rp <= '0; tg_cnt <= '0; aw <= '0;
      f_run <= 1'b0; pf_g <= '0; pf_left <= '0;
      sv <= '0; srdy <= '0; ps <= 1'b0; ws <= 1'b0; rq_v <= 1'b0;
    end
  end

  // ================================================================== the engine
  // microword fields (see tools/g3d_edge_ucode.py)
  localparam int SQ_NEXT = 0, SQ_JUMP = 1, SQ_BR = 2, SQ_RET = 3;
  localparam int SP_WAITREC = 1, SP_QEND = 2, SP_DIV = 3, SP_SPAN = 4, SP_RUN = 5, SP_YR = 6,
                 SP_CALL = 7, SP_SCAN = 8, SP_PS1DEC = 10, SP_PS2INC = 11, SP_DIV1 = 12,
                 SP_DIV2 = 13, SP_EPD = 14, SP_QD = 15, SP_KIND = 16;

  logic [39:0] urom [0:511];
  initial $readmemh(UCODE, urom);

  logic [39:0] uw, ux;                               // fetched word; executing word
  logic [8:0]  pc_f, raddr, link;
  logic        fl_n, fl_z;                           // flags
  logic        stall;
  logic [1:0]  key, kind;                            // dispatch keys
  logic [8:0]  yr, yend;                             // row of SPAN/RUN; end row of the rows loop
  wire         eng_rst = rst || ms != M_RUN;

  always @(posedge clk) uw <= urom[raddr];

  function automatic logic cond_true(input logic [2:0] c, input logic n, input logic z);
    case (c)
      3'd1:    return n;
      3'd2:    return !n;
      3'd3:    return z;
      3'd4:    return !z;
      3'd5:    return n || z;
      3'd6:    return !(n || z);
      default: return 1'b1;
    endcase
  endfunction

  // ---- fetch stage: the next address from the fetched word
  wire [1:0] f_seq  = uw[10:9];
  wire [2:0] f_cond = uw[13:11];
  logic [8:0] na;
  always_comb begin
    case (f_seq)
      SQ_JUMP: na = (f_cond == 3'd7) ? {uw[8:2], uw[0] ? kind : key} : uw[8:0];
      SQ_BR:   na = ((f_cond == 3'd7) ? (yr < yend) : cond_true(f_cond, fl_n, fl_z)) ? uw[8:0] : pc_f + 1'd1;
      SQ_RET:  na = link;
      default: na = pc_f + 1'd1;
    endcase
    raddr = eng_rst ? 9'd0 : stall ? pc_f : na;
  end
  always_ff @(posedge clk) begin
    pc_f <= raddr;
    if (!eng_rst && !stall && f_seq == SQ_JUMP && uw[39:35] == SP_CALL) link <= pc_f + 1'd1;
  end

  // ---- execute stage
  wire [8:0] x_addr = ux[8:0];
  wire [1:0] x_seq  = ux[10:9];
  wire [3:0] x_rd   = ux[17:14];
  wire [3:0] x_ra   = ux[21:18];
  wire [3:0] x_rb   = ux[25:22];
  wire [2:0] x_aop  = ux[28:26];
  wire [1:0] x_bsrc = ux[30:29];
  wire [1:0] x_bmod = ux[32:31];
  wire       x_wrap = ux[33];
  wire       x_setf = ux[34];
  wire [4:0] x_spec = ux[39:35];
  wire       x_ok   = (x_seq == SQ_BR) || cond_true(ux[13:11], fl_n, fl_z);

  // registers
  (* ramstyle = "MLAB, no_rw_check" *) logic [32:0] rfa [0:15];
  (* ramstyle = "MLAB, no_rw_check" *) logic [32:0] rfb [0:15];
  wire  [32:0] ra_v = rfa[x_ra];
  wire  [32:0] rb_v = rfb[x_rb];

  // the record slot's words: the word index is formed while the word before executes (with
  // that word's vertex index changes), so the slot is read from a register address
  logic [1:0]  pmin, ps1, ps2;
  logic [2:0]  widx;
  logic        done_x;
  wire  [3:0]  f_rb = uw[25:22];
  wire  [4:0]  f_xs = done_x ? x_spec : 5'd0;
  wire  [1:0]  ps1_n = (f_xs == SP_QD) ? pmin : (f_xs == SP_PS1DEC) ? ps1 - 2'd1 : ps1;
  wire  [1:0]  ps2_n = (f_xs == SP_QD) ? pmin : (f_xs == SP_PS2INC) ? ps2 + 2'd1 : ps2;
  logic [2:0]  widx_n;
  always_comb
    case (f_rb)
      4'd0, 4'd1, 4'd2, 4'd3: widx_n = 3'd2 + {1'b0, f_rb[1:0]};
      4'd4:    widx_n = 3'd2 + {1'b0, ps1_n};
      4'd5:    widx_n = 3'd2 + {1'b0, ps1_n - 2'd1};
      4'd6:    widx_n = 3'd2 + {1'b0, ps2_n};
      4'd7:    widx_n = 3'd2 + {1'b0, ps2_n + 2'd1};
      default: widx_n = 3'd1;
    endcase
  always_ff @(posedge clk) if (!stall) widx <= widx_n;
  wire [31:0] rbq = rb[{ws, widx}];

  // the divider, the slopes, the point scan
  logic        dv_busy, dv_fin;
  logic [1:0]  dv_dst;
  logic [32:0] dv_q, q_r, sl1, sl2;
  logic [15:0] dv_r;
  logic [31:0] pa, pb;                               // first point; the second distinct one
  logic [15:0] ymin, ymax, ymaxc;                    // ymaxc: ymax limited to the scissor's bottom
  logic [1:0]  nd;                                   // distinct points (1, 2, 3)
  wire signed [15:0] cx1 = gt_data[63:48], cx2 = gt_data[47:32], cy1 = gt_data[31:16], cy2 = gt_data[15:0];

  // operand B: a register as it is; a constant, a point or a special value through the
  // half-word modifier
  logic [32:0] braw, bmv, bv;
  always_comb begin
    case (x_bsrc)
      2'd1: braw = {{24{x_addr[8]}}, x_addr};
      2'd2: braw = {1'b0, rbq};
      2'd0, 2'd3:
        case (x_rb)
          4'd0:  braw = 33'($signed(cx1));
          4'd1:  braw = 33'($signed(cx2));
          4'd2:  braw = 33'($signed(cy1));
          4'd3:  braw = 33'($signed(cy2));
          4'd4:  braw = q_r;
          4'd5:  braw = {17'd0, dv_r};
          4'd6:  braw = 33'($signed(ymin));
          4'd7:  braw = 33'($signed(ymaxc));
          4'd8:  braw = {1'b0, pa};
          4'd9:  braw = {1'b0, pb};
          4'd10: braw = sl1;
          default: braw = sl2;
        endcase
    endcase
    case (x_bmod)
      2'd1:    bmv = 33'($signed(braw[31:16]));
      2'd2:    bmv = 33'($signed(braw[15:0]));
      2'd3:    bmv = {braw[15], braw[15:0], 16'd0};
      default: bmv = braw;
    endcase
    bv = (x_bsrc == 2'd0) ? rb_v : bmv;
  end

  // the ALU
  logic [33:0] ax, bx, res;
  logic        cin;
  always_comb begin
    ax = {ra_v[32], ra_v};
    bx = {bv[32], bv};
    cin = 1'b0;
    case (x_aop)
      3'd0: ax = '0;                                 // B
      3'd2: begin bx = ~bx; cin = 1'b1; end          // A - B
      3'd3: begin ax = ~ax; cin = 1'b1; end          // B - A
      3'd6: begin                                    // |B|
        ax = '0;
        if (bv[32]) begin bx = ~bx; cin = 1'b1; end
      end
      default: ;
    endcase
    case (x_aop)
      3'd4:    res = {ra_v[32], ra_v[32], ra_v[32:1]};
      3'd5:    res = {ra_v[32], ra_v} & {bv[32], bv};
      default: res = ax + bx + 34'(cin);
    endcase
  end
  wire [32:0] wres = x_wrap ? {res[31], res[31:0]} : res[32:0];
  wire        r_n  = x_wrap ? res[31] : res[33];
  // Z: a comparison is a == b, B and |B| give B == 0, AND and >> their result (an addition
  // gives no Z: the microprogram does not test one)
  wire        r_z  = (x_aop == 3'd2 || x_aop == 3'd3) ? (ra_v == bv)
                   : (x_aop == 3'd0 || x_aop == 3'd6) ? (bv == 0) : (res[32:0] == 0);

  // SPAN: two 16.16 positions as a span of row YR, cut to the scissor
  wire signed [15:0] xi1 = ra_v[31:16], xi2 = rb_v[31:16];
  wire signed [15:0] sa = (xi1 < cx1) ? cx1 : xi1;
  wire signed [15:0] sb = (xi2 > cx2) ? cx2 : xi2;
  wire        sp_emit = (sa <= sb);
  // RUN: a line's run between two x
  wire        run_sw = ra_v[8:0] > rb_v[8:0];

  // what the executing word waits for
  logic        gv;                                   // cur_g's entry has been read
  logic [6:0]  cur_g;
  logic [1:0]  gwait;
  wire rec_ok   = sv[ws] && srdy[ws] && gv && sg[ws] == cur_g && gwait == 0;
  wire rd_div   = x_bsrc == 2'd3 && (x_rb == 4'd4 || x_rb == 4'd5 || x_rb == 4'd10 || x_rb == 4'd11);
  wire is_div   = x_spec == SP_DIV || x_spec == SP_DIV1 || x_spec == SP_DIV2;
  always_comb begin
    stall = 1'b0;
    if (x_ok) begin
      if (rd_div || is_div) stall = dv_busy || dv_fin;  // a slope lands at the end of fin
      case (x_spec)
        SP_WAITREC:      stall = !rec_ok;
        SP_SPAN, SP_RUN: stall = !ej_free;
        default: ;
      endcase
    end
  end
  assign done_x = !stall && x_ok;                    // the executing word takes effect
  wire emits = !eng_rst && done_x && ((x_spec == SP_SPAN && sp_emit) || x_spec == SP_RUN);
  assign q_free = !eng_rst && done_x && x_spec == SP_QEND;
  assign gt_addr = cur_g[5:0];

  always @(posedge clk)
    if (!eng_rst && done_x && x_rd != 0) begin
      rfa[x_rd] <= wres;
      rfb[x_rd] <= wres;
    end

  logic        q_layer, q_half, q_moire;
  logic [14:0] q_col;
  wire  [1:0]  sc_k = x_rb[1:0];
  wire signed [15:0] sc_y = rbq[31:16];
  wire signed [15:0] ep_c = ra_v[15:0], ep_t = rb_v[15:0];     // EPD: CURY, TGT

  always_ff @(posedge clk) begin
    if (!stall) ux <= uw;
    if (gwait != 0) gwait <= gwait - 1'd1;
    if (!eng_rst && x_spec == SP_WAITREC && x_ok && sv[ws] && srdy[ws] && (!gv || sg[ws] != cur_g)) begin
      cur_g <= sg[ws];                               // a new group: its entry is read
      gv <= 1'b1;
      gwait <= 2'd2;
    end
    if (dv_fin) begin                                // a quotient has arrived
      q_r <= dv_q;
      if (dv_dst == 2'd1) sl1 <= dv_q;
      if (dv_dst == 2'd2) sl2 <= dv_q;
    end
    if (!eng_rst && done_x) begin
      if (x_setf) begin
        fl_n <= r_n;
        fl_z <= r_z;
      end
      case (x_spec)
        SP_WAITREC: begin
          q_col <= rbq[14:0];
          q_half <= rbq[15];
          q_moire <= rbq[16];
          q_layer <= rbq[31];
        end
        SP_DIV, SP_DIV1, SP_DIV2:
          dv_dst <= (x_spec == SP_DIV1) ? 2'd1 : (x_spec == SP_DIV2) ? 2'd2 : 2'd0;
        SP_SPAN: yr <= yr + 1'd1;
        SP_YR: yr <= wres[8:0];
        SP_SCAN:
          if (sc_k == 0) begin
            pa <= rbq;
            nd <= 2'd1;
            ymin <= sc_y;
            ymax <= sc_y;
            ymaxc <= (sc_y > cy2) ? cy2 : sc_y;
            pmin <= 2'd0;
          end else begin
            if (rbq != pa) begin
              if (nd == 2'd1) begin
                pb <= rbq;
                nd <= 2'd2;
              end else if (nd == 2'd2 && rbq != pb) nd <= 2'd3;
            end
            if (sc_y < $signed(ymin)) begin
              ymin <= sc_y;
              pmin <= sc_k;
            end
            if (sc_y > $signed(ymax)) begin
              ymax <= sc_y;
              ymaxc <= (sc_y > cy2) ? cy2 : sc_y;
            end
          end
        SP_QD: begin                                 // line, one row, outside, outline
          key <= (nd == 2'd2) ? 2'd0 : (ymin == ymax) ? 2'd1
               : ($signed(ymin) > cy2 || $signed(ymax) <= cy1) ? 2'd2 : 2'd3;
          ps1 <= pmin;
          ps2 <= pmin;
        end
        SP_PS1DEC: ps1 <= ps1 - 1'd1;
        SP_PS2INC: ps2 <= ps2 + 1'd1;
        SP_KIND: kind <= fl_z ? 2'd0 : fl_n ? 2'd1 : 2'd2;   // both sides, left, right
        SP_EPD: begin                                // below the view, above it, entering it, in it
          key <= (ep_c > cy2) ? 2'd0 : (ep_t <= cy1) ? 2'd1 : (ep_c < cy1) ? 2'd2 : 2'd3;
          yend <= (ep_t > cy2) ? 9'(cy2 + 16'sd1) : ep_t[8:0];
        end
        default: ;
      endcase
    end
    if (eng_rst) begin
      ux <= '0;
      fl_n <= 1'b0;
      fl_z <= 1'b0;
      gwait <= '0;
      dv_dst <= '0;
      if (ms == M_IDLE) gv <= 1'b0;
    end
  end

  g3d_div div (.clk, .go(!eng_rst && done_x && is_div), .a(ra_v), .b(bv), .busy(dv_busy),
               .fin(dv_fin), .q(dv_q), .r(dv_r));

  // ---- spans wait in a queue (16, MLAB) for the emitter, so that the walker can go on
  // with the next quad while the memory takes the words
  (* ramstyle = "MLAB, no_rw_check" *) logic [44:0] sq [0:15];
  logic [3:0] sq_wp, sq_rp;
  wire        sq_pop = (es == E_WB);
  always_ff @(posedge clk) begin
    if (emits) begin
      sq[sq_wp] <= {q_layer, yr, (x_spec == SP_RUN) ? (run_sw ? rb_v[8:0] : ra_v[8:0]) : sa[8:0],
                    (x_spec == SP_RUN) ? (run_sw ? ra_v[8:0] : rb_v[8:0]) : sb[8:0],
                    q_col, q_half, q_moire};
      sq_wp <= sq_wp + 1'd1;
    end
    if (sq_pop) sq_rp <= sq_rp + 1'd1;
    sq_n <= sq_n + (emits ? 5'd1 : 5'd0) - (sq_pop ? 5'd1 : 5'd0);
    if (rst || (ms == M_IDLE && start)) begin
      sq_wp <= '0;
      sq_rp <= '0;
      sq_n <= '0;
    end
  end
  assign {ej_layer, ej_y, ej_a, ej_b, ej_col, ej_half, ej_moire} = sq[sq_rp];
  assign ej_v = (sq_n != 0);

  // ---- control
  always_ff @(posedge clk) begin
    done <= 1'b0;
    case (ms)
      M_IDLE:
        if (start) begin
          pic_l <= pic;
          ci <= '0;
          ms <= M_CLR;
        end
      M_CLR: begin
        ci <= ci + 1'd1;
        if (ci == 10'd767) ms <= M_RUN;
      end
      M_RUN:
        if (!f_run && !sv[ws] && x_spec == SP_WAITREC && !ej_v && tg_cnt == 0) begin
          done <= 1'b1;
          ms <= M_IDLE;
        end
      default: ms <= M_IDLE;
    endcase
    if (rst) ms <= M_IDLE;
  end

  // ================================================================== emitter
  // A span: the row's table entry is read, its words are written (a new block is linked in
  // when the last one is full), the entry is written back.
  logic [12:0] tl;                                   // the list's last block
  logic [2:0]  fl;                                   // words in it
  logic [8:0]  xp;                                   // start of the next piece
  logic        mod_done;                             // the modifier of this piece is written
  logic [13:0] nfree;                                // next free block

  logic        ta_we;
  logic [10:0] ta_addr;
  logic [15:0] ta_wd, ta_q;
  g3d_tdpram #(.AW(11), .DW(16), .DEPTH(1536)) rowtab (.clk,
      .a_we(ta_we), .a_addr(ta_addr), .a_wdata(ta_wd), .a_rdata(ta_q),
      .b_we(1'b0), .b_addr(rt_addr), .b_wdata(16'd0), .b_rdata(rt_data));

  always_comb begin
    if (ms == M_CLR) begin
      ta_we = 1'b1;
      ta_addr = (pic_l ? 11'd768 : 11'd0) + 11'(ci);
      ta_wd = {3'b000, ci, 3'b000};
    end else begin
      ta_we = (es == E_WB);
      ta_addr = (pic_l ? 11'd768 : 11'd0) + (ej_layer ? 11'd384 : 11'd0) + 11'(ej_y);
      ta_wd = {tl, fl};
    end
  end

  wire [25:0] span_base = pic_l ? SPAN1_BASE : SPAN0_BASE;
  wire [8:0]  rem = ej_b - xp;
  wire        last_piece = (rem < 9'd128);
  wire        link_w = (fl == 3'd7);
  assign e_wr = (es == E_W) && !(link_w && nfree[13]);
  assign e_addr = span_base[25:2] + {8'd0, tl, link_w ? 3'd7 : fl};
  assign e_data = link_w ? {19'd0, nfree[12:0]}
                : (ej_half && !mod_done) ? 32'hFF800000
                : {xp, last_piece ? rem[6:0] : 7'd127, ej_moire, ej_col};

  always_ff @(posedge clk) begin
    case (es)
      E_IDLE: if (ej_v) es <= E_RD;                  // the row's entry is read
      E_RD: begin
        tl <= ta_q[15:3];
        fl <= ta_q[2:0];
        xp <= ej_a;
        mod_done <= 1'b0;
        es <= E_W;
      end
      E_W:
        if (link_w && nfree[13]) begin               // no block left: the rest is dropped
          overflow <= 1'b1;
          es <= E_WB;
        end else if (e_take) begin
          if (link_w) begin
            tl <= nfree[12:0];
            fl <= '0;
            nfree <= nfree + 1'd1;
          end else begin
            fl <= fl + 1'd1;
            if (ej_half && !mod_done) mod_done <= 1'b1;
            else if (last_piece) es <= E_WB;
            else begin
              xp <= xp + 9'd128;
              mod_done <= 1'b0;
            end
          end
        end
      E_WB: es <= E_IDLE;                            // the entry is written back
      default: es <= E_IDLE;
    endcase
    if (rst || (ms == M_IDLE && start)) begin
      es <= E_IDLE;
      nfree <= STATIC_BLOCKS;
      overflow <= 1'b0;
    end
  end
endmodule


// Division for the walker: q = a / b truncated toward zero, r = |a| mod |b|; |a| < 2^32,
// 0 < |b| < 2^16. Radix 4, two quotient bits a clock: busy for 16 clocks after go, fin on
// the last of them (q and r hold until the next go).
module g3d_div (
    input  logic        clk,
    input  logic        go,
    input  logic [32:0] a,
    input  logic [32:0] b,
    output logic        busy,
    output logic        fin,
    output logic [32:0] q,
    output logic [15:0] r
);
  logic [31:0] s;                         // dividend bits still to come, quotient bits in
  logic [15:0] dd;
  logic [17:0] d3;
  logic [3:0]  cnt;
  logic        sg;
  wire  [17:0] r4 = {r, s[31:30]};
  wire  [18:0] t1 = {1'b0, r4} - {3'b000, dd};          // the three trial subtractions
  wire  [18:0] t2 = {1'b0, r4} - {2'b00, dd, 1'b0};
  wire  [18:0] t3 = {1'b0, r4} - {1'b0, d3};
  logic [1:0]  dig;
  logic [15:0] rn;
  always_comb begin
    if (!t3[18])      begin dig = 2'd3; rn = t3[15:0]; end
    else if (!t2[18]) begin dig = 2'd2; rn = t2[15:0]; end
    else if (!t1[18]) begin dig = 2'd1; rn = t1[15:0]; end
    else              begin dig = 2'd0; rn = r4[15:0]; end
  end
  assign q = sg ? -{1'b0, s} : {1'b0, s};
  wire [31:0] an = a[32] ? 32'(-a) : a[31:0];
  wire [15:0] bn = b[32] ? 16'(-b) : b[15:0];
  always_ff @(posedge clk) begin
    fin <= 1'b0;
    if (go) begin
      s <= an;
      r <= '0;
      dd <= bn;
      d3 <= {2'b00, bn} + {1'b0, bn, 1'b0};
      sg <= a[32] ^ b[32];
      cnt <= '0;
      busy <= 1'b1;
    end else if (busy) begin
      s <= {s[29:0], dig};
      r <= rn;
      cnt <= cnt + 1'd1;
      if (cnt == 4'd15) begin
        busy <= 1'b0;
        fin <= 1'b1;
      end
    end
  end
  initial busy = 1'b0;
endmodule
