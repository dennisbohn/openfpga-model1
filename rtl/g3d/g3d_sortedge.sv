// SPDX-License-Identifier: GPL-3.0-or-later
//
// g3d_sortedge: stages B and C of the 3D layer (docs/stage4.md) on one microprogrammed engine;
// the two never run at the same time. Start the sort (start_sort), wait for done_sort, start
// the edge walk (start_edge), wait for done_edge.
//
// B, the sort (sort_group of tools/hw3d_model.py): for every group of the group table a
// stable sort of its records, larger key first, equal keys in list order, written as the
// order stream (per group a word with the record count, then the records' line addresses in
// drawing order). Per group:
//   H   the records are read in list order, segment by segment (w0 the key, w1 for `inherit`:
//       such a record takes the running key); the four histograms of the transformed key's
//       bytes are counted on chip and the transformed keys written to work area 1 (the key
//       list). The running key is 0.0 at the start of each layer pass (the first group, and
//       the first group with above = 1); a segment with last_valid sets it to last_key at
//       its end.
//   P   for each digit that is not the same in every key (or digit 0 when none differs), in
//       rising order: the counts become start positions, then every entry goes to its place.
//       The first pass reads the key list and takes the record numbers from a second walk
//       over the segments; the others read what the pass before wrote, in the other work
//       area. Entries: two words {key, record} after digit 0 when digit 1 is still to come,
//       else one word {key [31:16], record [13:0]} (digits 2 and 3 in their own places); the
//       last pass writes the order stream.
//   Limits: all records lie in one 512 KB window (REC_BASE: 16,384 records, the 14-bit record
//   number); a group has at most 16,384 records (two-word entries in a 128 KB work area); the
//   order stream at most 32,768 words. (Until 2026-12-05 the work areas were 64 KB, 8,192
//   records a group: Star Wars' reactor corridor has 12,555 in one, and the two-word entries
//   of the first pass ran over the key list the pass was reading - the picture fell apart.)
//
// C, the edge walk (EdgeWalker.quad of tools/hw3d_model.py, fill_quad of MAME's model1_v.cpp in
// 32-bit integer arithmetic): the quads of the order stream, in drawing order, become one span
// a row, appended to that row's list in memory:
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
//   Span lists, per picture (pic), layer (the record's `above` bit) and row: chains of 8-word
//   blocks in the picture's span area, a link word (the next block's number) and seven span
//   words. The first block of (layer, row) is block layer*384 + row; after it a row takes CHUNKS
//   of eight blocks with consecutive numbers (from 768 on, in order, a chunk at a multiple of
//   eight): a block that fills goes on in the block after it, the first block and a chunk's
//   last one in a new chunk. The row fill reads a chunk's even and odd blocks with one burst
//   each (g3d_rowfill, g3d_mem; 2026-12-05 - until then every block was taken on its own and
//   the link was the last word). A row's last block is on chip while the walk runs (the span
//   cache, see the emitter) and written as one line. The row table on chip (1,536 entries, one port for this block
//   and one for g3d_rowfill) holds for (picture, layer, row) the last block and the number of
//   words in it:  address (2*picture + layer) * 384 + row,  entry {last block [17:3], words [2:0]}
//   At start_edge the picture's half of the table is set to empty lists (768 clocks).
//   Words are span words {x left [31:23], length-1 [22:16], moire [15], colour [14:0]} or the
//   modifier FF800000. When the span area of a picture runs out (32,768 blocks), further words
//   are dropped and `overflow` is set.
//
// The engine: the microprogram (tools/g3d_sortedge_ucode.py -> g3d_sortedge_ucode.mem, 1,024 x
// 45 bits; the file must sit next to the Quartus project, or UCODE names it; the edge walk
// from address 0, the sort from 512); 32 registers of 33 bits (two MLAB copies for two read
// ports); one adder (A+B, A-B, B-A, |B|, B), A>>1, A&B, the transformed key, flags N and Z;
// operand B from a register, a constant, a point of the record (edge walk) or the head of the
// read queue (sort), or a special value. The sequencer works on the word on the ROM's output
// while the word before it executes (a branch sees flags two words back, the assembler keeps
// that), one level of subroutine. Helpers of the edge walk: SCAN (one point a word: the two
// distinct points, the top vertex, the y range), QD and EPD (four-way dispatches), DIV/DIV1/
// DIV2 (radix 4, 16 clocks, the walk goes on meanwhile), SPAN (into a 16-entry queue for the
// emitter, which writes the words while the walk goes on), the line walk (ln_*: Bresenham, a
// dot a clock, its runs into the same queue). Helpers of the sort: the
// histograms (1,024 x 15, the digit taken from the key register HK in hardware), a reader
// that fetches records (two single reads each) or lines of a work area into the read queue,
// writes from the microprogram, the table addresses.
//
// Exactness: everything is MAME's integer arithmetic (and the model's sort) except the cut of
// a line to the scissor, which is exact rational arithmetic where MAME uses double precision;
// the two differ where an end's exact coordinate is a half-integer and the double rounding of
// t*cd lands beside it (18 of 90,747 random cut lines, tools/g3d_cut_check.py; Virtua Racing
// never cuts a line).
//
// Tables (written by stage A), plain RAM read ports with one clock of latency; the data must
// follow the address on every clock:
//   group entry, 86 bits:   above [85], first segment [84:75], segment count [74:64],
//                           scissor x left [63:48], x right [47:32], y top [31:16], y bottom [15:0]
//                           (already limited to the screen)
//   segment entry, 68 bits: line address of its first record [67:47], record count [46:33],
//                           last_valid [32], last_key [31:0]
// Quad record (8 words, line aligned): w0 key (float bits), w1 {above [31], inherit [30],
// moire [16], half [15], colour [14:0]}, w2..w5 the points {y[15:0], x[15:0]}.
// Assumptions: the scissor lies on the screen; points fit 16 bits (w1's `wide` bit is not
// looked at, as in the model); memory jobs of this port are executed in the order they are
// taken (the sort reads back what it wrote).
module g3d_sortedge #(
    parameter logic [25:0] REC_BASE   = 26'h2E80000,  // both engines' records, 512 KB aligned
    parameter logic [25:0] WORK0_BASE = 26'h2F00000,  // sort work areas, 128 KB each
    parameter logic [25:0] WORK1_BASE = 26'h2F20000,
    parameter logic [25:0] SPAN0_BASE = 26'h1000000,  // span blocks of picture 0 (1 MB: 32,768 blocks)
    parameter logic [25:0] SPAN1_BASE = 26'h1100000,  // ... of picture 1
    parameter logic [25:0] ORDER_BASE = 26'h2FA0000,  // the order stream (128 KB)
    parameter              UCODE = "g3d_sortedge_ucode.mem"
) (
    input  logic        clk,
    input  logic        rst,
    input  logic        p0_free,        // PSRAM 0's last 4 MB are free (the game's polygon ROM is 12 MB at most)
    input  logic        start_sort,     // pulse: sort groups 0 .. n_groups-1
    input  logic        start_edge,     // pulse: build picture `pic` from groups 0 .. n_groups-1
    input  logic        pic,
    input  logic [6:0]  n_groups,
    output logic        busy,
    output logic        done_sort,      // pulse: the order stream is complete in memory
    output logic        done_edge,      // pulse: the span lists and the row table are complete
    output logic        overflow,       // the span area ran out (words were dropped)

    output logic [5:0]  gt_addr,
    input  logic [85:0] gt_data,
    output logic [9:0]  st_addr,
    input  logic [67:0] st_data,

    input  logic [10:0] rt_addr,        // the row table for g3d_rowfill
    output logic [17:0] rt_data,

    output logic        m_valid,
    input  logic        m_ready,
    output logic        m_write,
    output logic        m_line,
    output logic        m_p0,           // the job is for PSRAM 0 (g3d_mem; only with p0_free): the sort's work areas,
                                        // the order stream, a span block with an even number; else PSRAM 1
    output logic [31:0] m_ldata,        // a span block's words (the edge walk's writes are lines) ...
    input  logic        m_ltake,        // ... as the memory takes them
    output logic [25:2] m_addr,
    output logic [31:0] m_wdata,
    input  logic        m_rvalid,
    input  logic [31:0] m_rdata
);
  localparam logic [15:0] STATIC_BLOCKS = 16'd768;
  localparam logic [9:0]  SORT_ENTRY = 10'd512;

  // ================================================================== control
  typedef enum logic [2:0] {M_IDLE, M_CLR, M_RUN, M_SPRE, M_SORT, M_FLUSH} mstate_t;
  mstate_t     ms;
  logic        pic_l;
  logic [9:0]  ci;                                   // clearing: entry
  logic        bmode;                                // the sort (a register: it fans out widely)
  wire         estart = (ms == M_IDLE) && start_edge;
  assign busy = (ms != M_IDLE);

  // ================================================================== edge walk: fetching
  // Order lines go into the order queue, record lines into one of two record slots; a tag
  // a line says where its words go (data return in the order the reads were taken). In the
  // sort the record slots' MLAB is the read queue.
  // (oq and the span queue sq are in block RAM since 2026-12-01, for LABs: the head is read a clock ahead, a
  // word pushed is counted a clock later - oq_cnt, sq_vis)
  (* ramstyle = "M10K, no_rw_check" *) logic [20:0] oq [0:15];
  logic [20:0] oq_head;
  logic        oq_psh_d;
  (* ramstyle = "M10K, no_rw_check" *) logic [31:0] rb [0:15];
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

  wire        ol_want = f_run && oq_held <= 5'd8 && tg_cnt != 3'd4 && !rq_v;
  wire        rq_want = rq_v && tg_cnt != 3'd4;
  wire        oq_pop  = (ms == M_RUN) && f_run && !rq_v && oq_cnt != 0 && (pf_left == 0 || !sv[ps]);

  // ================================================================== emitter (declared early)
  typedef enum logic [2:0] {E_IDLE, E_RD, E_W, E_HO, E_WB} estate_t;
  estate_t     es;
  typedef enum logic [1:0] {F_IDLE, F_REQ, F_RUN} fstate_t;
  fstate_t     fs;                                   // a span block is going out
  logic [14:0] f_tl;                                 // its number
  logic [9:0]  fr;                                   // M_FLUSH: the row in turn
  logic        ej_v;                                 // a span waiting or being written
  logic        ej_layer, ej_half, ej_moire;          // the oldest span of the queue
  logic [8:0]  ej_y, ej_a, ej_b;
  logic [14:0] ej_col;
  logic [4:0]  sq_n;                                 // spans in the queue
  logic        e_wr;                                 // the emitter wants to write a block
  logic [23:0] e_addr;
  // (a register of its own, worked out with the count, since 2026-12-30: count -> comparison -> stall -> done_x ->
  // rb's read address was the Pocket build's slowest path)
  logic        sq_full;                              // sq_n == 16
  wire         ej_free = !sq_full;                   // the span queue can take a span

  // ================================================================== sort: reads and writes
  // The reader asks for two single reads a record (w0, w1) of a segment, or for the lines of
  // a work area, as long as the read queue has room; a write of the microprogram goes first.
  logic        rd_lines, rd_sub;
  logic [13:0] rd_n;
  logic [20:0] rd_la;
  logic [3:0]  bq_wp, bq_rp;
  logic [4:0]  bq_cnt, bq_held;                      // words in the queue; in it or asked for
  logic        bq_psh_d;                             // a word came in the clock before
  logic        mwr;                                  // the executing word writes to memory
  logic [23:0] mwr_addr;
  logic [31:0] mwr_data;
  wire         rd_want = bmode && rd_n != 0 && (5'd16 - bq_held) >= (rd_lines ? 5'd8 : 5'd1) && !mwr;
  wire         rd_btake = rd_want && m_ready;

  // ================================================================== the memory port
  wire rd_any  = rq_want || ol_want;
  assign m_valid = bmode ? (mwr || rd_want) : (rd_any || e_wr);
  assign m_write = bmode ? mwr : !rd_any;
  assign m_line  = bmode ? (!mwr && rd_lines) : 1'b1;      // (the edge walk reads and writes lines)
  assign m_addr  = bmode ? (mwr ? mwr_addr : rd_lines ? {rd_la, 3'b000} : {rd_la, 2'b00, rd_sub})
                 : rq_want ? {rq_la, 3'b000} : ol_want ? (ORDER_BASE[25:2] + {7'd0, ol, 3'b000}) : e_addr;
  assign m_wdata = mwr_data;
  assign m_p0    = p0_free && (bmode ? (mwr || rd_lines) : rq_want ? 1'b0 : ol_want ? 1'b1 : !f_tl[0]);
  wire rd_take = !bmode && rd_any && m_ready;
  wire e_take  = !bmode && !rd_any && e_wr && m_ready;

  always_ff @(posedge clk)
    if (m_rvalid) begin
      if (bmode) rb[bq_wp] <= m_rdata;
      else if (tg[tg_rp][1]) rb[{tg[tg_rp][0], aw}] <= m_rdata;
    end
  wire        oq_psh  = m_rvalid && !bmode && !tg[tg_rp][1];
  wire [3:0]  oq_rp_n = oq_pop ? oq_rp + 4'd1 : oq_rp;
  always_ff @(posedge clk) begin
    if (oq_psh) oq[oq_wp] <= m_rdata[20:0];
    oq_head <= oq[oq_rp_n];
  end

  always_ff @(posedge clk) begin
    if (rd_take) begin
      tg[tg_wp] <= {rq_want, rq_slot};
      tg_wp <= tg_wp + 1'd1;
      if (rq_want) rq_v <= 1'b0;
      else ol <= ol + 1'd1;
    end
    if (m_rvalid && !bmode) begin
      aw <= aw + 1'd1;
      if (!tg[tg_rp][1]) oq_wp <= oq_wp + 1'd1;
      if (aw == 3'd7) begin
        tg_rp <= tg_rp + 1'd1;
        if (tg[tg_rp][1]) srdy[tg[tg_rp][0]] <= 1'b1;
      end
    end
    tg_cnt <= tg_cnt + (rd_take ? 3'd1 : 3'd0) - ((m_rvalid && !bmode && aw == 3'd7) ? 3'd1 : 3'd0);
    oq_psh_d <= oq_psh;
    oq_cnt <= oq_cnt + (oq_psh_d ? 5'd1 : 5'd0) - (oq_pop ? 5'd1 : 5'd0);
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
    if (rst || estart) begin
      oq_wp <= '0; oq_rp <= '0; oq_cnt <= '0; oq_held <= '0; ol <= '0; oq_psh_d <= 1'b0;
      tg_wp <= '0; tg_rp <= '0; tg_cnt <= '0; aw <= '0;
      f_run <= 1'b0; pf_g <= '0; pf_left <= '0;
      sv <= '0; srdy <= '0; ps <= 1'b0; ws <= 1'b0; rq_v <= 1'b0;
    end
  end

  // ================================================================== the engine
  // microword fields (see tools/g3d_sortedge_ucode.py)
  localparam int SQ_NEXT = 0, SQ_JUMP = 1, SQ_BR = 2, SQ_RET = 3;
  localparam int SP_WAITREC = 1, SP_QEND = 2, SP_DIV = 3, SP_SPAN = 4, SP_YR = 6,
                 SP_CALL = 7, SP_SCAN = 8, SP_PS1DEC = 10, SP_PS2INC = 11, SP_DIV1 = 12,
                 SP_DIV2 = 13, SP_EPD = 14, SP_QD = 15, SP_KIND = 16,
                 SP_POP = 17, SP_HKSET = 18, SP_HRD = 19, SP_HWR = 20, SP_HWRD = 21, SP_HRDS = 22,
                 SP_HWA = 23, SP_PKSET = 24, SP_RDLA = 25, SP_RDNR = 26, SP_RDNL = 27, SP_MWR = 28,
                 SP_STA = 29, SP_GTA = 30, SP_BDONE = 31, SP_QDRAIN = 32, SP_POPK = 33,
                 SP_LDX = 34, SP_LDY = 35, SP_LER = 36, SP_LNA = 37, SP_LNB = 38, SP_LNW = 39;

  logic [44:0] urom [0:1023];
  initial $readmemh(UCODE, urom);

  logic [44:0] uw, ux;                               // fetched word; executing word
  logic [3:0]  x_tt;                                 // ux's condition over {n, z}: x_ok = x_tt[{fl_n, fl_z}]
  logic        x_s32 = 1'b1, x_s31 = 1'b0;           // ux's result is the adder's, whole / wrapped to 32 bits
  logic [9:0]  pc_f, raddr, link;
  logic        fl_n, fl_z;                           // flags
  logic        stall;
  logic [1:0]  key, kind;                            // dispatch keys
  logic [8:0]  yr, yend;                             // row of SPAN; end row of the rows loop
  // (the reset through a register of this module's own: the system's reset register is far away, and from it
  // through the request, the memory's ready and the stall was the build's slowest path, 2026-11-26; ms is
  // reset in the reset's first clock, so the engine stops a clock later all the same)
  logic rst_q;
  always_ff @(posedge clk) rst_q <= rst;
  wire         eng_rst = rst_q || !(ms == M_RUN || ms == M_SORT);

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
  wire [1:0] f_seq  = uw[11:10];
  wire [2:0] f_cond = uw[14:12];
  logic [9:0] na;
  always_comb begin
    case (f_seq)
      SQ_JUMP: na = (f_cond == 3'd7) ? {uw[9:2], uw[0] ? kind : key} : uw[9:0];
      SQ_BR:   na = ((f_cond == 3'd7) ? (yr < yend) : cond_true(f_cond, fl_n, fl_z)) ? uw[9:0] : pc_f + 1'd1;
      SQ_RET:  na = link;
      default: na = pc_f + 1'd1;
    endcase
    raddr = eng_rst ? (bmode ? SORT_ENTRY : 10'd0) : stall ? pc_f : na;
  end
  always_ff @(posedge clk) begin
    pc_f <= raddr;
    if (!eng_rst && !stall && f_seq == SQ_JUMP && uw[44:39] == SP_CALL) link <= pc_f + 1'd1;
  end

  // ---- execute stage
  wire [9:0] x_addr = ux[9:0];
  wire [1:0] x_seq  = ux[11:10];
  wire [4:0] x_rd   = ux[19:15];
  wire [4:0] x_ra   = ux[24:20];
  wire [4:0] x_rb   = ux[29:25];
  wire [2:0] x_aop  = ux[32:30];
  wire [1:0] x_bsrc = ux[34:33];
  wire [1:0] x_bmod = ux[36:35];
  wire       x_wrap = ux[37];
  wire       x_setf = ux[38];
  wire [5:0] x_spec = ux[44:39];
  // (the condition is decoded with the fetch: one level less from the flags to stall)
  // A CONDITION ONLY GATES THE REGISTER WRITE (2026-12-30, for the Pocket build's timing; nothing changes for the
  // microprogram). A word with a condition has no special function and sets no flags: x_ok is 1 for every word
  // that does (one that reads a quotient waits for it, its condition true or not). So the stall, the memory's request and the special functions do not look
  // at it - from the flags through them into g3d_mem's address was the slowest path of e27n's seeds 17 and 1.
  // tools/g3d_sortedge_ucode.py refuses other words, and the simulation stops at one.
  wire       x_ok   = x_tt[{fl_n, fl_z}];
  function automatic logic [3:0] cond_tt(input logic [44:0] w);
    for (int i = 0; i < 4; i++)
      cond_tt[i] = (w[11:10] == SQ_BR) || cond_true(w[14:12], i[1], i[0]);
  endfunction

  // registers
  (* ramstyle = "MLAB, no_rw_check" *) logic [32:0] rfa [0:31];
  (* ramstyle = "MLAB, no_rw_check" *) logic [32:0] rfb [0:31];
  wire  [32:0] ra_v = rfa[x_ra];
  wire  [32:0] rb_v = rfb[x_rb];

  // the record slot's words (edge walk) or the read queue's head (sort): the address is formed
  // while the word before executes (with that word's index changes), so the MLAB is read from
  // a register address
  logic [1:0]  pmin, ps1, ps2;
  logic [3:0]  rb_ra;                                // the MLAB's read address
  logic        done_x;
  wire  [4:0]  f_rb = uw[29:25];
  // THE WORDS THAT NEVER WAIT do not look at the stall either (2026-12-30, the same): SCAN, QD, PS1DEC, PS2INC and
  // the histogram's (HRD, HRDS, HWR, HWRD, HWA) - no quotient, no queue word, no memory in them (checked likewise).
  wire  [5:0]  f_xs = x_spec;
  wire  [1:0]  ps1_n = (f_xs == SP_QD) ? pmin : (f_xs == SP_PS1DEC) ? ps1 - 2'd1 : ps1;
  wire  [1:0]  ps2_n = (f_xs == SP_QD) ? pmin : (f_xs == SP_PS2INC) ? ps2 + 2'd1 : ps2;
  logic [2:0]  widx_n;
  always_comb
    case (f_rb)
      5'd0, 5'd1, 5'd2, 5'd3: widx_n = 3'd2 + {1'b0, f_rb[1:0]};
      5'd4:    widx_n = 3'd2 + {1'b0, ps1_n};
      5'd5:    widx_n = 3'd2 + {1'b0, ps1_n - 2'd1};
      5'd6:    widx_n = 3'd2 + {1'b0, ps2_n};
      5'd7:    widx_n = 3'd2 + {1'b0, ps2_n + 2'd1};
      default: widx_n = 3'd1;
    endcase
  wire bq_pop   = done_x && (x_spec == SP_POP || x_spec == SP_POPK);
  logic drain_ok;
  wire bq_drain = done_x && x_spec == SP_QDRAIN;
  wire [3:0] bq_rp_n = bq_drain ? bq_wp : bq_pop ? bq_rp + 1'd1 : bq_rp;
  wire ws_n = q_free ? !ws : ws;                     // (the walker's slot after this clock)
  // (rb is in block RAM since 2026-12-01, for LABs: it is read every clock at the address of the word that
  // executes next, and a word written is there a clock later - so the sort's queue counts a word a clock
  // after it came, bq_psh_d; the edge walk reads words 1..5 of a record, which are in at least two clocks
  // before the record is said to be, srdy)
  wire  [3:0]  rb_ra_n = stall ? rb_ra : bmode ? bq_rp_n : {ws_n, widx_n};
  logic [31:0] rbq;
  always_ff @(posedge clk) begin
    rb_ra <= rb_ra_n;
    rbq   <= rb[rb_ra_n];
  end

  // the divider, the slopes, the point scan
  logic        dv_busy, dv_fin, dv_fin2;
  logic [1:0]  dv_dst;
  logic [32:0] dv_q, q_r, sl1, sl2;
  logic [15:0] dv_r;
  logic [31:0] pa, pb;                               // first point; the second distinct one
  logic [15:0] ymin, ymax, ymaxc;                    // ymaxc: ymax limited to the scissor's bottom
  logic [1:0]  nd;                                   // distinct points (1, 2, 3)
  wire signed [15:0] cx1 = gt_data[63:48], cx2 = gt_data[47:32], cy1 = gt_data[31:16], cy2 = gt_data[15:0];

  // the histograms (sort): 1,024 x 15, digit k of the key register at {k, byte}
  logic [14:0] hist [0:1023];
  logic [14:0] hq;
  logic [9:0]  h_last;
  logic [31:0] hk;                                   // the key whose digits are counted
  logic [1:0]  pk;                                   // the digit of the pass
  wire  [1:0]  kk = x_addr[2] ? pk : x_addr[1:0];
  wire  [7:0]  kbyte = hk[8*kk +: 8];
  logic [9:0]  h_ra;
  always_comb begin
    h_ra = h_last;
    if (x_spec == SP_HRD || x_spec == SP_HWRD) h_ra = {kk, kbyte};
    if (x_spec == SP_HRDS) h_ra = {pk, ra_v[7:0]};
  end
  wire        h_we = !eng_rst && (x_spec == SP_HWR || x_spec == SP_HWRD || x_spec == SP_HWA);
  wire  [9:0] h_wa = (x_spec == SP_HWA) ? ra_v[9:0] : h_last;
  logic [14:0] h_wd;
  always @(posedge clk) begin
    if (h_we) hist[h_wa] <= h_wd;
    hq <= hist[h_ra];
  end
  always_ff @(posedge clk) h_last <= h_ra;

  // operand B: a register as it is; a constant, a point or the queue's head, or a special value
  // through the half-word modifier. Specials that a word may read right after they change
  // (the slopes, the histogram count, ymaxc) are selected directly; the others are selected a
  // clock early, for the word about to execute (or again for the one that waits), into pm.
  function automatic logic [32:0] slow_special(input logic [4:0] sel);
    case (sel)
      5'd0:  return 33'($signed(cx1));
      5'd1:  return 33'($signed(cx2));
      5'd2:  return 33'($signed(cy1));
      5'd3:  return 33'($signed(cy2));
      5'd4:  return q_r;
      5'd5:  return {17'd0, dv_r};
      5'd6:  return 33'($signed(ymin));
      5'd8:  return {1'b0, pa};
      5'd9:  return {1'b0, pb};
      5'd13: return {12'd0, st_data[67:47]};                         // segment: line
      5'd14: return {16'd0, st_data[32], 2'b00, st_data[46:33]};     // last_valid, count
      5'd15: return {1'b0, st_data[31:0]};                           // last_key
      5'd16: return {16'd0, gt_data[85], 6'd0, gt_data[84:75]};      // above, first segment
      5'd17: return {22'd0, gt_data[74:64]};                         // segment count
      5'd18: return {9'd0, WORK0_BASE[25:2]};
      5'd19: return {9'd0, WORK1_BASE[25:2]};
      5'd20: return {9'd0, ORDER_BASE[25:2]};
      5'd21: return {12'd0, REC_BASE[25:5]};
      5'd22: return {26'd0, n_groups};
      5'd23: return 33'h040000000;
      5'd24: return 33'h0FFFF0000;
      default: return 33'h000003FFF;
    endcase
  endfunction
  // FOR WHICH WORD pm IS SELECTED (2026-12-03, for the Pocket build's timing; the values a word reads are the
  // same). Again for the executing word only while it waits AND takes its B from pm (x_pm): stall_pm. A word
  // that waits for the memory (MWR) or for a record (WAITREC) never takes its B from pm - the microprogram has
  // no such word, tools/g3d_sortedge_ucode.py refuses one, and the simulation stops at one - so this module's
  // two late signals, the memory's ready and the record's group comparison, are not in pm's selection: from
  // them through stall, the selection and pm's multiplexer of 22 was the build's slowest path (e7n, seeds 3
  // and 17). While such a word waits, pm holds the next word's value, which nothing reads; in the clock the
  // wait ends it is selected for the next word as before.
  logic [32:0] pm;
  logic        stall_pm;
  wire         x_pm = x_bsrc == 2'd3 && x_rb != 5'd7 && x_rb != 5'd10 && x_rb != 5'd11 && x_rb != 5'd12;
  always_ff @(posedge clk) pm <= slow_special(stall_pm ? x_rb : f_rb);
  logic [32:0] braw, bmv, bv;
  always_comb begin
    case (x_bsrc)
      2'd1: braw = {{23{x_addr[9]}}, x_addr};
      2'd2: braw = {1'b0, rbq};
      default:
        case (x_rb)
          5'd7:  braw = 33'($signed(ymaxc));
          5'd10: braw = sl1;
          5'd11: braw = sl2;
          5'd12: braw = {18'd0, hq};
          default: braw = pm;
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
  logic        cin;
  logic [33:0] ax, bx, res;
  wire  [33:0] sum = ax + bx + 34'(cin);
  // transformed_key of the model: -0 counts as +0, positive floats inverted, negatives kept
  // THE KEY COMES FROM THE REGISTER FILE ITSELF (2026-12-04, for the Pocket build's timing; the value is the
  // same). The microprogram's one TKEY word takes a register as its B, and tools/g3d_sortedge_ucode.py refuses
  // another form; the simulation stops at one. Taken from bv, the comparison with zero - 31 bits wide, and
  // its result selects every bit of the ALU's result - hung behind B's other sources as well: the record
  // buffer's and the histogram's block RAM outputs, the constant, the specials. No word uses those ways, and
  // they were a build's slowest (e13n: seed 5 -0.37 ns, seed 3 -0.68 ns).
  wire  [31:0] tkey = (rb_v[31] && rb_v[30:0] != 0) ? rb_v[31:0] : {1'b0, ~rb_v[30:0]};
`ifndef ALTERA_RESERVED_QIS
  always @(posedge clk)
    if (!eng_rst && x_ok && x_aop == 3'd7 && (x_bsrc != 2'd0 || tkey != ((bv[31] && bv[30:0] != 0) ? bv[31:0] : {1'b0, ~bv[30:0]}))) begin
      $display("g3d_sortedge: the word before %0d transforms a key that is not a register's", pc_f);
      $stop;
    end
`endif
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
      3'd7:    res = {2'b00, tkey};
      default: res = sum;
    endcase
  end
  // THE RESULT'S TOP BIT IN ONE STEP (2026-12-30, for the Pocket build's timing; the value is the same): it comes
  // last out of the adder, and the choice of the result and the wrap behind it, one after the other, ended a
  // build's second slowest path (e26n, seed 17, from the record buffer). Both choices are decoded with the fetch.
  wire        o32  = (x_aop == 3'd4) ? ra_v[32] : (x_aop == 3'd7) ? (x_wrap && tkey[31])
                   : x_wrap ? (ra_v[31] && bv[31]) : (ra_v[32] && bv[32]);
  wire [32:0] wres = {(x_s32 && sum[32]) || (x_s31 && sum[31]) || (!x_s32 && !x_s31 && o32), res[31:0]};
  function automatic logic adds(input logic [2:0] aop);
    return !(aop == 3'd4 || aop == 3'd5 || aop == 3'd7);
  endfunction
`ifndef ALTERA_RESERVED_QIS
  always @(posedge clk)
    if (!rst_q && (wres[32] != (x_wrap ? res[31] : res[32]) || x_s32 != (adds(x_aop) && !x_wrap) || x_s31 != (adds(x_aop) && x_wrap))) begin
      $display("g3d_sortedge: the result's top bit %b of the word before %0d is not the general one", wres[32], pc_f);
      $stop;
    end
`endif
  // WHAT LEAVES THE ALU'S NEIGHBOURHOOD TAKES B ITSELF (2026-12-04, for the Pocket build's timing; the values
  // are the same). The read counter, the group table's address and the pass's digit sit at the memory's side
  // of this module, and the words that set them (RDNR, RDNL, GTA, PKSET) only pass their B through the ALU: a
  // register - or, for the counter, a pre-selected special, whole or its low half. They are loaded from that
  // B, not from the result: through B's other sources, the adder and the wrap the way into rd_n was a build's
  // slowest (e10n, seed 11: 233 of the 300 worst paths ended there, the next 22 at gta).
  // tools/g3d_sortedge_ucode.py refuses any other form of these words, and the simulation stops at one.
  wire [13:0] b_pass = (x_bsrc == 2'd0) ? rb_v[13:0] : pm[13:0];
`ifndef ALTERA_RESERVED_QIS
  always @(posedge clk)
    if (!eng_rst && x_ok && (((x_spec == SP_RDNR || x_spec == SP_RDNL) && wres[13:0] != b_pass)
                             || (x_spec == SP_GTA && wres[5:0] != rb_v[5:0])
                             || (x_spec == SP_PKSET && wres[1:0] != rb_v[1:0]))) begin
      $display("g3d_sortedge: the word before %0d sets rd_n, gta or pk and its result %h is not its B", pc_f, wres);
      $stop;
    end
`endif
  wire        r_n  = x_wrap ? res[31] : res[33];
  // Z: a comparison is a == b, B and |B| give B == 0, AND and >> their result (an addition
  // gives no Z: the microprogram does not test one)
  wire        r_z  = (x_aop == 3'd2 || x_aop == 3'd3) ? (ra_v == bv)
                   : (x_aop == 3'd0 || x_aop == 3'd6) ? (bv == 0)
                   : (x_aop == 3'd4) ? (ra_v[32:1] == 0) : ((ra_v & bv) == 0);
  // THE HISTOGRAM'S WORD IS MADE BESIDE THE ALU (2026-12-30, for the Pocket build's timing; the value is the
  // same): HWA clears; HWR and HWRD write a count plus one (A = ONE, B = hq) or a register (B = SUM). Through
  // the ALU - its key transformation, the result's selection - the way into the block RAM was a build's slowest
  // (e24n, seed 7). tools/g3d_sortedge_ucode.py refuses any other form, and the simulation stops at one.
  assign h_wd = (x_spec == SP_HWA) ? 15'd0 : (x_bsrc == 2'd0) ? rb_v[14:0] : hq + 15'd1;
`ifndef ALTERA_RESERVED_QIS
  int h_words = 0;                                   // (how often a test wrote it)
  always @(posedge clk) if (h_we) begin
    h_words <= h_words + 1;
    if (x_spec != SP_HWA && h_wd != wres[14:0]) begin
      $display("g3d_sortedge: the word before %0d writes %h into the histogram, its result is %h", pc_f, h_wd, wres[14:0]);
      $stop;
    end
  end
  final $display("g3d_sortedge: %0d histogram words written", h_words);
`endif
  assign mwr = bmode && !eng_rst && x_spec == SP_MWR;
  assign mwr_addr = ra_v[23:0];
  assign mwr_data = bv[31:0];

  // SPAN: two 16.16 positions as a span of row YR, cut to the scissor
  wire signed [15:0] xi1 = ra_v[31:16], xi2 = rb_v[31:16];
  wire signed [15:0] sa = (xi1 < cx1) ? cx1 : xi1;
  wire signed [15:0] sb = (xi2 > cx2) ? cx2 : xi2;
  wire        sp_emit = (sa <= sb);

  // THE LINE WALK (2026-12-01): MAME's draw_wireframe_line, a dot a clock. The microprogram cuts the line to
  // the scissor (so both ends are on the screen), gives the ends (LNA, LNB), dx, dy and the directions (LDX,
  // LDY: the flags are those of x2 - x1, y2 - y1) and the first error term dx - dy (LER); LNB starts the walk,
  // LNW waits for its end. A dot:  e2 = 2 err;  e2 > -dy: err -= dy, x += sx;  e2 < dx: err += dx, y += sy.
  // The dots of a row are one run (ln_rs to ln_x), which goes to the span queue when the row is left and at
  // the line's last dot; the walk stands while the queue is full.
  logic               ln_run, ln_sx, ln_sy;
  logic [9:0]         ln_x, ln_y, ln_x2, ln_y2, ln_rs, ln_dx, ln_dy;
  logic signed [11:0] ln_err;
  wire  signed [12:0] ln_e2  = {ln_err, 1'b0};
  wire                ln_end = ln_x == ln_x2 && ln_y == ln_y2;
  wire                ln_ys  = ln_e2 < $signed({3'b000, ln_dx});
  wire                ln_xs  = ln_e2 > -$signed({3'b000, ln_dy});
  wire                ln_out = ln_run && (ln_end || ln_ys);          // a run leaves
  wire  [9:0]         ln_xn  = !ln_xs ? ln_x : ln_sx ? ln_x + 10'd1 : ln_x - 10'd1;
  wire                ln_sw  = ln_rs[8:0] > ln_x[8:0];

  // what the executing word waits for
  logic        gv;                                   // cur_g's entry has been read
  logic [6:0]  cur_g;
  logic [5:0]  gta;                                  // the sort's group table address
  logic [1:0]  gwait;
  wire rec_ok   = sv[ws] && srdy[ws] && gv && sg[ws] == cur_g && gwait == 0;
  wire rd_div   = x_bsrc == 2'd3 && (x_rb == 5'd4 || x_rb == 5'd5 || x_rb == 5'd10 || x_rb == 5'd11);
  wire is_div   = x_spec == SP_DIV || x_spec == SP_DIV1 || x_spec == SP_DIV2;
  assign drain_ok = rd_n == 0 && bq_held == bq_cnt;  // every word asked for has arrived
  always_comb begin
    stall = 1'b0;
    stall_pm = 1'b0;
    if (rd_div || is_div) stall = dv_busy || dv_fin || dv_fin2;   // (q, r: pre-selected a clock later)
    if (bmode && x_bsrc == 2'd2 && bq_cnt == 0) stall = 1'b1;   // the queue is empty
    case (x_spec)
      SP_WAITREC:      stall = !rec_ok;
      SP_SPAN:         stall = !ej_free;
      SP_LNW:          stall = ln_run;
      SP_MWR:          if (!m_ready) stall = 1'b1;
      SP_QDRAIN:       stall = !drain_ok;
      default: ;
    endcase
    // the same for a word that takes its B from pm (so not from the queue), which is no MWR and no WAITREC
    if (x_pm) begin
      if (rd_div || is_div) stall_pm = dv_busy || dv_fin || dv_fin2;
      case (x_spec)
        SP_SPAN:       stall_pm = !ej_free;
        SP_LNW:        stall_pm = ln_run;
        SP_QDRAIN:     stall_pm = !drain_ok;
        default: ;
      endcase
    end
  end
`ifndef ALTERA_RESERVED_QIS
  // pm as it was selected until 2026-12-03 (for the waiting word whatever it waits for): the executing word
  // must find that value in pm in every clock in which it takes its B from there
  logic [32:0] pm_ref;
  always @(posedge clk) begin
    pm_ref <= slow_special(stall ? x_rb : f_rb);
    if (!eng_rst && x_ok && x_pm && (x_spec == SP_MWR || x_spec == SP_WAITREC)) begin
      $display("g3d_sortedge: the word before %0d waits for the memory or a record and takes its B from pm", pc_f);
      $stop;
    end
    if (!eng_rst && x_pm && pm != pm_ref) begin
      $display("g3d_sortedge: pm %h is not the value %h selected for the executing word (before %0d)", pm, pm_ref, pc_f);
      $stop;
    end
  end
`endif
  assign done_x = !stall;                            // the executing word takes effect (its register write: with x_ok)
`ifndef ALTERA_RESERVED_QIS
  wire x_nowait = x_spec == SP_SCAN || x_spec == SP_QD || x_spec == SP_PS1DEC || x_spec == SP_PS2INC || x_spec == SP_HRD
                  || x_spec == SP_HRDS || x_spec == SP_HWR || x_spec == SP_HWRD || x_spec == SP_HWA;
  always @(posedge clk) if (!eng_rst) begin
    if (!x_ok && (x_spec != 6'd0 || x_setf || (stall && !rd_div))) begin
      $display("g3d_sortedge: the word before %0d has a condition and does more than write a register", pc_f); $stop;
    end
    if (x_nowait && stall) begin $display("g3d_sortedge: the word before %0d waits and should never", pc_f); $stop; end
  end
`endif
  wire emits_x = !eng_rst && !bmode && done_x && x_spec == SP_SPAN && sp_emit;
  wire emits_l = ln_out && ej_free;
  wire emits   = emits_x || emits_l;
  assign q_free = !eng_rst && !bmode && done_x && x_spec == SP_QEND;
  assign gt_addr = bmode ? gta : cur_g[5:0];

  always @(posedge clk)
    if (!eng_rst && done_x && x_ok && x_rd != 0) begin
      rfa[x_rd] <= wres;
      rfb[x_rd] <= wres;
    end

  logic        q_layer, q_half, q_moire;
  logic [14:0] q_col;
  wire  [1:0]  sc_k = x_rb[1:0];
  wire signed [15:0] sc_y = rbq[31:16];
  wire signed [15:0] ep_c = ra_v[15:0], ep_t = rb_v[15:0];     // EPD: CURY, TGT

  always_ff @(posedge clk) begin
    if (!stall) begin
      ux <= uw;
      x_tt <= cond_tt(uw);
      x_s32 <= adds(uw[32:30]) && !uw[37];
      x_s31 <= adds(uw[32:30]) && uw[37];
    end
    if (gwait != 0) gwait <= gwait - 1'd1;
    if (!eng_rst && !bmode && x_spec == SP_WAITREC && sv[ws] && srdy[ws] && (!gv || sg[ws] != cur_g)) begin
      cur_g <= sg[ws];                               // a new group: its entry is read
      gv <= 1'b1;
      gwait <= 2'd2;
    end
    dv_fin2 <= dv_fin;
    if (dv_fin) begin                                // a quotient has arrived
      q_r <= dv_q;
      if (dv_dst == 2'd1) sl1 <= dv_q;
      if (dv_dst == 2'd2) sl2 <= dv_q;
    end
    if (!eng_rst) begin                              // (words that never wait)
      ps1 <= ps1_n;
      ps2 <= ps2_n;
    end
    if (!eng_rst && x_spec == SP_SCAN) begin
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
        SP_QD: begin                                 // line, one row, outside, outline
          key <= (nd == 2'd2) ? 2'd0 : (ymin == ymax) ? 2'd1
               : ($signed(ymin) > cy2 || $signed(ymax) <= cy1) ? 2'd2 : 2'd3;
        end
        SP_KIND: kind <= fl_z ? 2'd0 : fl_n ? 2'd1 : 2'd2;   // both sides, left, right
        SP_EPD: begin                                // below the view, above it, entering it, in it
          key <= (ep_c > cy2) ? 2'd0 : (ep_t <= cy1) ? 2'd1 : (ep_c < cy1) ? 2'd2 : 2'd3;
          yend <= (ep_t > cy2) ? 9'(cy2 + 16'sd1) : ep_t[8:0];
        end
        SP_LDX: begin ln_dx <= wres[9:0]; ln_sx <= !(fl_n || fl_z); end
        SP_LDY: begin ln_dy <= wres[9:0]; ln_sy <= !(fl_n || fl_z); end
        SP_LER: ln_err <= wres[11:0];
        SP_LNA: begin ln_x <= ra_v[9:0]; ln_y <= rb_v[9:0]; ln_rs <= ra_v[9:0]; end
        SP_LNB: begin ln_x2 <= ra_v[9:0]; ln_y2 <= rb_v[9:0]; ln_run <= 1'b1; end
        SP_HKSET, SP_POPK: hk <= wres[31:0];
        SP_PKSET: pk <= rb_v[1:0];
        SP_STA: st_addr <= wres[9:0];
        SP_GTA: gta <= rb_v[5:0];
        default: ;
      endcase
    end
    // the line walk's dot: nothing while a run that leaves finds the queue full
    if (ln_run && (!ln_out || ej_free)) begin
      if (ln_end) ln_run <= 1'b0;
      else begin
        ln_err <= ln_err + (ln_ys ? $signed({2'b00, ln_dx}) : 12'sd0) - (ln_xs ? $signed({2'b00, ln_dy}) : 12'sd0);
        ln_x   <= ln_xn;
        if (ln_ys) begin ln_y <= ln_sy ? ln_y + 10'd1 : ln_y - 10'd1; ln_rs <= ln_xn; end
      end
    end
    if (eng_rst) begin
      ln_run <= 1'b0;
      ux <= '0;
      x_tt <= 4'b1111;                               // (ux = 0: no condition)
      x_s32 <= 1'b1;                                 // (and the adder's result)
      x_s31 <= 1'b0;
      fl_n <= 1'b0;
      fl_z <= 1'b0;
      gwait <= '0;
      dv_dst <= '0;
      if (ms == M_IDLE) gv <= 1'b0;
    end
  end

  g3d_sediv div (.clk, .go(!eng_rst && done_x && is_div), .a(ra_v), .b(bv), .busy(dv_busy),
                 .fin(dv_fin), .q(dv_q), .r(dv_r));

  // ---- the sort's reader and read queue
  // (the system reset registered here once: from the chip-wide reset straight into the read counter
  // was the slowest path of a full build, 2026-11-22; a clock later is nothing for a reset)
  always_ff @(posedge clk) begin
    if (rd_btake) begin
      if (rd_lines || rd_sub) begin
        rd_la <= rd_la + 1'd1;
        rd_n  <= rd_n - 1'd1;
      end
      rd_sub <= !rd_lines && !rd_sub;
    end
    if (!eng_rst && done_x) begin
      if (x_spec == SP_RDLA) rd_la <= wres[20:0];
      if (x_spec == SP_RDNR || x_spec == SP_RDNL) begin
        rd_n <= b_pass;
        rd_lines <= (x_spec == SP_RDNL);
        rd_sub <= 1'b0;
      end
    end
    if (bmode && m_rvalid) bq_wp <= bq_wp + 1'd1;
    bq_psh_d <= bmode && m_rvalid;
    bq_rp <= bq_rp_n;
    if (bq_drain) begin
      bq_cnt <= '0;
      bq_held <= '0;
    end else begin
      bq_cnt <= bq_cnt + (bq_psh_d ? 5'd1 : 5'd0) - (bq_pop ? 5'd1 : 5'd0);
      bq_held <= bq_held + (rd_btake ? (rd_lines ? 5'd8 : 5'd1) : 5'd0) - (bq_pop ? 5'd1 : 5'd0);
    end
    if (rst_q || ms == M_SPRE) begin
      rd_n <= '0;
      bq_psh_d <= 1'b0;
      bq_wp <= '0;
      bq_rp <= '0;
      bq_cnt <= '0;
      bq_held <= '0;
    end
  end

  // ---- spans wait in a queue (16, MLAB) for the emitter, so that the walker can go on
  // with the next quad while the memory takes the words
  (* ramstyle = "M10K, no_rw_check" *) logic [44:0] sq [0:15];
  logic [44:0] sq_q;
  logic [3:0] sq_wp, sq_rp;
  logic [4:0] sq_vis;                                // spans the emitter sees
  logic       emits_d;
  // THE SPAN IS WRITTEN A CLOCK AFTER IT IS MADE (2026-12-04, for the Pocket build's timing): its word and place
  // are held in registers first. Written at once, the scissor's two comparisons and the span's "not empty" led
  // straight into the block RAM's write enable and data ports - the slowest paths of most seeds of build e15n
  // (16 seeds, none passed). The emitter sees a span a clock later for it (sq_vis counts from emits_dd); sq_n,
  // which holds the walker back and ends the edge walk, counts at once as before.
  logic [44:0] sq_wd;
  logic [3:0]  sq_wa;
  logic        emits_dd;
  wire        sq_pop = (es == E_WB);
  wire [3:0]  sq_rp_n = sq_pop ? sq_rp + 4'd1 : sq_rp;
  always_ff @(posedge clk) sq_q <= sq[sq_rp_n];
  always_ff @(posedge clk) begin
    sq_wd <= emits_l ? {q_layer, ln_y[8:0], ln_sw ? ln_x[8:0] : ln_rs[8:0], ln_sw ? ln_rs[8:0] : ln_x[8:0],
                        q_col, q_half, q_moire}
           : {q_layer, yr, sa[8:0], sb[8:0], q_col, q_half, q_moire};
    sq_wa <= sq_wp;
    if (emits_d) sq[sq_wa] <= sq_wd;
    if (emits) sq_wp <= sq_wp + 1'd1;
    if (sq_pop) sq_rp <= sq_rp + 1'd1;
    sq_n <= sq_n + (emits ? 5'd1 : 5'd0) - (sq_pop ? 5'd1 : 5'd0);
    sq_full <= !sq_pop && (sq_full || (emits && sq_n == 5'd15));   // (a full queue takes none: emits needs ej_free)
    emits_d <= emits;
    emits_dd <= emits_d;
    sq_vis <= sq_vis + (emits_dd ? 5'd1 : 5'd0) - (sq_pop ? 5'd1 : 5'd0);
    if (rst || estart) begin
      sq_wp <= '0;
      sq_rp <= '0;
      sq_n <= '0;
      sq_full <= 1'b0;
      sq_vis <= '0;
      emits_d <= 1'b0;
      emits_dd <= 1'b0;
    end
  end
`ifndef ALTERA_RESERVED_QIS
  int full_clks = 0;                                 // (how often a test filled the queue)
  always @(posedge clk) if (!rst_q) begin
    if (sq_full != (sq_n == 5'd16)) begin $display("g3d_sortedge: sq_full %b with %0d spans", sq_full, sq_n); $stop; end
    if (sq_full) full_clks <= full_clks + 1;
  end
  final $display("g3d_sortedge: the span queue was full for %0d clocks", full_clks);
`endif
  assign {ej_layer, ej_y, ej_a, ej_b, ej_col, ej_half, ej_moire} = sq_q;
  assign ej_v = (sq_vis != 0);

  // ---- control
  always_ff @(posedge clk) begin
    done_edge <= 1'b0;
    done_sort <= 1'b0;
    case (ms)
      M_IDLE:
        if (start_sort) begin
          bmode <= 1'b1;
          ms <= M_SPRE;
        end
        else if (start_edge) begin
          pic_l <= pic;
          ci <= '0;
          ms <= M_CLR;
        end
      M_SPRE: ms <= M_SORT;                          // (the sort's first word is fetched)
      M_SORT:
        if (!eng_rst && done_x && x_spec == SP_BDONE) begin
          done_sort <= 1'b1;
          bmode <= 1'b0;
          ms <= M_IDLE;
        end
      M_CLR: begin
        ci <= ci + 1'd1;
        if (ci == 10'd767) ms <= M_RUN;
      end
      M_RUN:
        // the walk is over: the rows' last blocks go to the memory
        if (!f_run && !sv[ws] && x_spec == SP_WAITREC && sq_n == 5'd0 && tg_cnt == 0 && es == E_IDLE) ms <= M_FLUSH;
      M_FLUSH:
        if (fr == 10'd768 && es == E_IDLE && fs == F_IDLE) begin
          done_edge <= 1'b1;
          ms <= M_IDLE;
        end
      default: ms <= M_IDLE;
    endcase
    if (rst) begin
      ms <= M_IDLE;
      bmode <= 1'b0;
    end
  end

  // ================================================================== emitter
  // A span: the row's table entry is read, its words go into the row's place of the span cache, the entry is
  // written back.
  // THE SPAN CACHE (2026-12-01): a row's last block is kept on chip (sc: 768 rows of 8 words, block RAM) and
  // written to the memory as ONE line as soon as it is full - seven span words and the link to the block the
  // row goes on in, which is taken then (so a row with exactly seven words has an empty second block) - and at
  // the end of the walk, when every row's last block that holds words is written (M_FLUSH, about 30,000 clocks
  // a picture). The line goes out beside the emitter (fs, f_*), which works on other rows meanwhile; only a
  // word for the row whose block is still going out waits, and a second full block. Until then every span
  // word was a job of its own, 110,000 a picture in Star Wars' jump to light speed and 9 clocks of the memory
  // each instead of 3: the edge walk stood 60 % of its clocks waiting for the span queue to drain.
  logic [14:0] tl;                                   // the list's last block
  logic [2:0]  fl;                                   // words in it
  logic [8:0]  xp;                                   // start of the next piece
  logic        mod_done;                             // the modifier of this piece is written
  logic [15:0] nfree;                                // next free chunk (bit 15: none left)
  logic [9:0]  crow;                                 // the row's place in the cache: layer * 384 + row
  logic        ho_wb;                                // the span is done when its full block is handed over
  wire         fmode = (ms == M_FLUSH);
  // the block going out: its place in the cache, its number, its link; the words the memory has taken
  logic [9:0]  f_crow;
  logic [14:0] f_link;
  logic [3:0]  fw;
  wire         row_out = fs != F_IDLE && crow == f_crow;     // this row's old block is still going out
  // the block a row goes on in when its block is full: the one after it inside a chunk, else a new chunk
  wire         in_chunk = tl >= STATIC_BLOCKS[14:0] && tl[2:0] != 3'd7;
  wire  [14:0] nxt_blk = in_chunk ? tl + 15'd1 : nfree[14:0];

  // THREE BANKS of 256 rows (2026-12-05): 768 rows of 8 words are 6,144 words, which Quartus put into 32 block
  // RAMs as 8,192; three of 2,048 take 24. The bank is the row's bits 9:8.
  wire  [8:0]  rem = ej_b - xp;
  wire         last_piece = (rem < 9'd128);
  wire         link_w = (fl == 3'd7);
  wire         sc_we = (es == E_W) && !link_w && !row_out;
  wire  [3:0]  fw_n = m_ltake ? fw + 4'd1 : fw;      // (the word the memory takes next is read a clock ahead)
  wire  [2:0]  fw_s = fw_n[2:0] - 3'd1;              // ... the line's word k is the cache's word k - 1
  wire  [31:0] sc_wd = (ej_half && !mod_done) ? 32'hFF800000
                       : {xp, last_piece ? rem[6:0] : 7'd127, ej_moire, ej_col};
  logic [2:0][31:0] sc_q;
  logic [1:0]  sc_bank;                              // the bank sc_q comes from
  genvar scb_i;
  generate
    for (scb_i = 0; scb_i < 3; scb_i++) begin : scb
      (* ramstyle = "M10K, no_rw_check" *) logic [31:0] sc [0:2047];
      always @(posedge clk) begin
        if (sc_we && crow[9:8] == 2'(scb_i)) sc[{crow[7:0], fl}] <= sc_wd;
        sc_q[scb_i] <= sc[{f_crow[7:0], fw_s}];
      end
    end
  endgenerate
  always_ff @(posedge clk) sc_bank <= f_crow[9:8];
  // the line: the link first (after the walk: not read), then the seven span words
  assign m_ldata = fw[2:0] == 3'd0 ? {17'd0, f_link} : sc_q[sc_bank];

  logic        ta_we;
  logic [10:0] ta_addr;
  logic [17:0] ta_wd, ta_q;
  g3d_tdpram #(.AW(11), .DW(18), .DEPTH(1536)) rowtab (.clk,
      .a_we(ta_we), .a_addr(ta_addr), .a_wdata(ta_wd), .a_rdata(ta_q),
      .b_we(1'b0), .b_addr(rt_addr), .b_wdata(18'd0), .b_rdata(rt_data));

  always_comb begin
    if (ms == M_CLR) begin
      ta_we = 1'b1;
      ta_addr = (pic_l ? 11'd768 : 11'd0) + 11'(ci);
      ta_wd = {5'b00000, ci, 3'b000};
    end else begin
      ta_we = (es == E_WB);
      ta_addr = (pic_l ? 11'd768 : 11'd0) + (fmode ? 11'(fr) : (ej_layer ? 11'd384 : 11'd0) + 11'(ej_y));
      ta_wd = {tl, fl};
    end
  end

  wire [25:0] span_base = pic_l ? SPAN1_BASE : SPAN0_BASE;
  assign e_wr = (fs == F_REQ);
  assign e_addr = span_base[25:2] + {6'd0, f_tl, 3'b000};

  always_ff @(posedge clk) begin
    if (!fmode) fr <= '0;
    // the block going out
    case (fs)
      F_REQ: if (e_take) fs <= F_RUN;                // its line write is taken
      F_RUN: begin
        if (m_ltake) fw <= fw + 4'd1;
        if (fw[3]) fs <= F_IDLE;                     // all eight words have gone
      end
      default: ;
    endcase
    case (es)
      E_IDLE: if (fmode ? fr != 10'd768 : ej_v) es <= E_RD;       // the row's entry is read
      E_RD: begin
        tl <= ta_q[17:3];
        fl <= ta_q[2:0];
        xp <= ej_a;
        mod_done <= 1'b0;
        if (!fmode) begin crow <= (ej_layer ? 10'd384 : 10'd0) + 10'(ej_y); es <= E_W; end
        else begin                                   // after the walk: the row's last block, if it holds words
          crow <= fr;
          fr <= fr + 10'd1;
          es <= ta_q[2:0] != 3'd0 ? E_HO : E_IDLE;
        end
      end
      E_W:
        if (link_w) begin                            // (a full block that found no block to go on in:) the rest
          overflow <= 1'b1;                          // is dropped
          es <= E_WB;
        end else if (!row_out) begin                 // the word goes into the cache (sc_we)
          fl <= fl + 1'd1;
          ho_wb <= !(ej_half && !mod_done) && last_piece;
          if (ej_half && !mod_done) mod_done <= 1'b1;
          else if (!last_piece) begin
            xp <= xp + 9'd128;
            mod_done <= 1'b0;
          end
          if (fl == 3'd6 && (in_chunk || !nfree[15])) es <= E_HO;  // the block is full now
          else if (!(ej_half && !mod_done) && last_piece) es <= E_WB;
        end
      // a full block (after the walk: a last block) is handed over to go out, when the one before has gone;
      // the row goes on in a new block
      E_HO: if (fs == F_IDLE) begin
        f_crow <= crow;
        f_tl <= tl;
        fw <= 4'd0;
        fs <= F_REQ;
        if (fmode) begin f_link <= '0; es <= E_IDLE; end
        else begin
          f_link <= nxt_blk;
          tl <= nxt_blk;
          fl <= '0;
          if (!in_chunk) nfree <= nfree + 16'd8;
          es <= ho_wb ? E_WB : E_W;
        end
      end
      E_WB: es <= E_IDLE;                            // the entry is written back
      default: es <= E_IDLE;
    endcase
    if (rst || estart) begin
      es <= E_IDLE;
      fs <= F_IDLE;
      nfree <= STATIC_BLOCKS;
      overflow <= 1'b0;
    end
  end
endmodule


// Division for the walker: q = a / b truncated toward zero, r = |a| mod |b|; |a| < 2^32,
// 0 < |b| < 2^16. Radix 4, two quotient bits a clock: busy for 16 clocks after go, fin on
// the last of them (q and r hold until the next go).
module g3d_sediv (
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
