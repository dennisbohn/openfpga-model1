// SPDX-License-Identifier: GPL-3.0-or-later
//
// g3d_rowfill: stage D of the 3D layer (docs/stage4.md). While a picture is on screen, its
// rows are painted from the span lists that g3d_sortedge left in memory into a ring of NBUF line
// buffers, a few rows ahead of the display, and the 2D layer reads the dots of the row it
// shows. The painting is resolve_row of tools/hw3d_model.py: the span words of a row in list
// order (back to front), each over the dots x left .. x left + length - 1, with moire only
// the dots where (x ^ y) & 1 = 0, a modifier word (x left = 1FF) giving the next span half
// brightness. Eight dots a clock (four until 2026-12-05).
//
// Span lists: the first block of (layer, row) is block layer*384 + row of the picture's area;
// a block is 8 words, the link word (the next block's number) and then seven span words. After
// its first block a row goes on in CHUNKS of eight blocks with consecutive numbers, a chunk
// starting at a multiple of eight (g3d_sortedge): the link of the first block and that of a
// chunk's last block name the next chunk, the others the block after them. The row table (in
// g3d_sortedge, read through rt_addr/rt_data with one clock of latency) gives for each
// (picture, layer, row) the last block of the list and how many span words it holds (0-7):
//   rt_addr = (2*picture + layer) * 384 + row,  rt_data = {last block [17:3], words [2:0]}
//
// READING (2026-12-05). A chunk is read with two bursts: its even blocks through port 0 and its
// odd ones through port 1 (g3d_mem's clients 4 and 5: in the memory the even blocks lie one
// after another, and so do the odd ones; with p0_free the even ones are on PSRAM 0, the odd ones
// on PSRAM 1, and the two bursts run at the same time). Each port fills a queue of its own; the
// painter takes the blocks in order, from the queue of the block's number. A row's first block
// is read alone, through the port of its number. The next chunk is asked for when the painter
// takes the link word of the chunk's last block, the first word of that block; only the blocks
// up to the row's last are read. Until then the blocks were read one after another, the next
// block known when the last word of one had come: about 25 clocks a block, all of them on one
// memory. Star Wars' reactor corridor has rows of up to 2,551 span words (365 blocks); such a
// row took three row times and was shown half painted (black stripes). Now a chunk takes about
// 75 clocks, 9.5 a block, and there are 8 line buffers (were 4). (With four dots a clock the heaviest pictures
// of the user's recording, MAME frames 24700-25500, had only 5-10 % to spare and a few rows were late on the
// Pocket; with eight dots a clock they bear 15-20 % more - sim_g3d_sys with shorter +rowgap. NBUF 16 would give
// 40-50 %, but its 8 more M10K did not fit beside a full chip: build e20, 2026-12-05, every seed missed timing.)
//
// The display, as seen from here:
//   frame_go   a pulse before the first row of a frame (in the vertical blank, after the last
//              row of the frame before was shown): rows 0, 1, ... are filled from now on,
//              from the picture `pic` names at this clock; all buffers count as free.
//   ln_go      a pulse when the display starts showing row ln_row (rows in rising order, each
//              once a frame). From then on rd_x reads that row; the buffer of the row before
//              becomes free. The row must be complete by then; if it is not, `late` pulses
//              (and the row shows what was painted so far).
//   rd_x       a dot of the row on show; rd_q = {hit, half, colour15} of it a clock later.
// A buffer is cleared (62 clocks, eight dots at a time) before its row is painted, while the
// first span block is being read.
//
// TWO LAYERS (LAYER = 2, the default): each row is painted from the 3D layer's list and then,
// over it, from the list of the 0x41 pass (MAME's second tgp_render, drawn over the tile
// layers); a dot of the second carries bit 17 (`above`), which tells the 2D layer to show it on
// top of everything. Star Wars' opening text is drawn that way. Row r uses buffer r mod NBUF, so D runs up to NBUF-1 rows
// ahead of the display.
//
// A row follows at most about MAX_BLOCKS blocks: should a list ever be broken (a link into
// memory nobody wrote), the row ends at the end of a chunk instead of walking through it for
// ever and keeping the memory from the other blocks. The painter and the reader go through the
// same blocks whatever the links say (a chunk's start is taken as a multiple of eight, its end
// from the row's last block alone), so no word is ever waited for that was not asked for.
// `cur_pic` and `filling` tell the sequencer which picture's span area D still reads (it must
// not be built over meanwhile).
module g3d_rowfill #(
    parameter int          LAYER = 2,                 // 0: the 3D layer, 1: the 0x41 pass's lists, 2: both
    parameter int          NBUF  = 8,                 // line buffers: 2, 4, 8 or 16 (NBUF M10K)
    parameter int          MAX_BLOCKS = 1023,         // blocks a row may follow (Star Wars' reactor corridor:
                                                      // 365; 255 until 2026-12-05 cut it)
    parameter int          URGENT_ROWS = 2,           // `urgent` while D is this many rows ahead of the display or fewer
    parameter logic [25:0] SPAN0_BASE = 26'h1000000,  // span blocks of picture 0 (1 MB)
    parameter logic [25:0] SPAN1_BASE = 26'h1100000   // ... picture 1
) (
    input  logic        clk,
    input  logic        rst,
    input  logic        p0_free,        // PSRAM 0's last 4 MB are free: the blocks with an even number are there
    input  logic        pic,
    input  logic        frame_go,
    input  logic        ln_go,
    input  logic [8:0]  ln_row,
    input  logic [8:0]  rd_x,
    output logic [17:0] rd_q,             // {above, hit, half, colour15}
    output logic        late,
    output logic        cur_pic,    // the picture whose rows D fills
    output logic        filling,    // ... and it has rows of it still to fill
    output logic        urgent,     // D is close behind the display: g3d_mem starts no job of the chain meanwhile

    output logic [10:0] rt_addr,
    input  logic [17:0] rt_data,

    // the two read ports: 0 the blocks with an even number, 1 those with an odd one; a read of m_len words
    // (8 to 32: up to four blocks, which lie one after another there)
    output logic [1:0]       m_valid,
    input  logic [1:0]       m_ready,
    output logic             m_p0,           // port 0 reads PSRAM 0 (with p0_free), else PSRAM 1 (g3d_mem's s_p0)
    output logic [1:0][25:2] m_addr,
    output logic [1:0][5:0]  m_len,
    input  logic [1:0]       m_rvalid,
    input  logic [1:0][31:0] m_rdata
);
  localparam int BB = $clog2(NBUF);                   // buffer number bits
  localparam logic [8:0] HEIGHT = 9'd384;

  // ------------------------------------------------------------------ line buffers
  // one RAM a lane: dot x of a row is in lane x[2:0], word {buffer, x[8:3]}. EIGHT LANES (2026-12-05, were four):
  // a span's dots are painted eight a clock and a row is cleared in 62 clocks. In Star Wars' reactor corridor
  // painting, not reading, bounds most chunks; with four lanes the heaviest pictures of the user's recording had
  // only 5-10 % to spare (rare late rows on the Pocket). The same M10K as four lanes: 8 x NBUF*64 x 18 bits.
  logic [7:0]       lb_we;
  logic [BB+5:0]    lb_wa, lb_ra;
  logic [17:0]      lb_wd;
  logic [7:0][17:0] lb_q;
  genvar l;
  generate
    for (l = 0; l < 8; l++) begin : lane
      logic [17:0] m [0:(NBUF*64)-1];
      always @(posedge clk) begin
        if (lb_we[l]) m[lb_wa] <= lb_wd;
        lb_q[l] <= m[lb_ra];
      end
    end
  endgenerate

  // the display side
  logic [BB-1:0] db;                                  // buffer of the row on show
  logic [2:0]    rd_lane;
  assign lb_ra = {db, rd_x[8:3]};
  always_ff @(posedge clk) rd_lane <= rd_x[2:0];
  assign rd_q = lb_q[rd_lane];

  // ------------------------------------------------------------------ memory reads
  logic [1:0]       q_pop;
  logic [1:0][31:0] q_dout;
  logic [1:0][6:0]  q_cnt, q_room;
  logic [1:0]       r_pend;                           // a read to ask for, per port
  logic [1:0][14:0] r_blk;                            // ... its first block
  logic [1:0][1:0]  r_nb;                             // ... its blocks - 1
  logic             pic_l;
  wire  [25:0]      span_base = pic_l ? SPAN1_BASE : SPAN0_BASE;   // 1 MB aligned (checked below)
  wire  [1:0]       r_take = m_valid & m_ready;

  genvar p;
  generate
    for (p = 0; p < 2; p++) begin : port
      assign m_valid[p] = r_pend[p];
      assign m_addr[p]  = {span_base[25:20], r_blk[p], 3'b000};      // (32,768 blocks of 32 bytes: 1 MB)
      assign m_len[p]   = {3'(r_nb[p]) + 3'd1, 3'b000};
      g3d_rdq #(.DW(32), .AW(6)) q (.clk, .rst, .push(m_rvalid[p]), .din(m_rdata[p]), .pop(q_pop[p]),
          .dout(q_dout[p]), .count(q_cnt[p]), .reserve(r_take[p]), .res_n({1'b0, m_len[p]}), .room(q_room[p]));
    end
  endgenerate
  assign m_p0 = p0_free;

  // ------------------------------------------------------------------ filling
  typedef enum logic [1:0] {F_WAIT, F_TAB, F_TAB1, F_FILL} fstate_t;
  fstate_t     st;
  logic        go_pend;                               // a frame_go not yet acted on
  logic [8:0]  fr;                                    // row being filled (rows before it are done)
  logic [9:0]  shown;                                 // row on show, -1 before the first
  logic [6:0]  clr;                                   // clearing: next word (62 = done)
  logic [14:0] tail;                                  // the row's last block
  logic [2:0]  fill;                                  // span words in it
  logic        erow;                                  // the row has no words
  logic [14:0] cur;                                   // the block being painted
  logic        first;                                 // ... is the row's first
  logic        cur_tail;                              // ... is the row's last
  logic        cur_end;                               // ... is the last read (the last, or the guard)
  logic [14:0] nxt;                                   // the block after it (from its link word)
  logic        nxt_tail;
  logic [9:0]  nblk;                                  // blocks followed in this row
  logic [2:0]  wi;                                    // word of the block being painted
  logic        mid;                                   // a span word is half painted
  logic [5:0]  g_cur;                                 // its next group of eight dots
  logic        half_next;
  logic        lay;                                   // the layer being painted

  wire [BB-1:0] bf = fr[BB-1:0];                      // the buffer being filled
  wire [14:0] head = lay ? 15'd384 + 15'(fr) : 15'(fr);
  wire        clr_done = (clr == 7'd62);
  wire        tail_is_head = (rt_data[17:3] == head);
  wire        head_empty = tail_is_head && rt_data[2:0] == 3'd0;

  // the word at the head of the block's queue
  wire        cq = cur[0];
  wire [31:0] q_head = q_dout[cq];
  wire        q_any = q_cnt[cq] != 7'd0;
  wire        is_link = (wi == 3'd0);
  wire        is_span = !is_link && (!cur_tail || wi <= fill);
  // ... as a span
  wire [8:0]  xa = q_head[31:23];
  wire [9:0]  xb = 10'(xa) + 10'(q_head[22:16]);
  wire        is_mod = (xa == 9'h1FF);
  wire [5:0]  g = mid ? g_cur : xa[8:3];
  wire        g_last = (g == xb[8:3]);
  logic [7:0] mask;
  always_comb
    for (int l = 0; l < 8; l++)
      mask[l] = (mid || 3'(l) >= xa[2:0]) && (!g_last || 3'(l) <= xb[2:0])
                && (!q_head[15] || l[0] == fr[0]);

  wire work  = (st == F_FILL) && clr_done && q_any;
  wire paint = work && is_span && !is_mod;
  always_comb begin
    lb_wa = {bf, clr[5:0]};
    lb_wd = '0;
    lb_we = '0;
    if ((st == F_TAB || st == F_TAB1 || st == F_FILL) && !clr_done) lb_we = 8'hFF;
    else if (paint) begin
      lb_wa = {bf, g};
      lb_wd = {lay, 1'b1, half_next, q_head[14:0]};
      lb_we = mask;
    end
  end

  // a word leaves its queue: the link word, a modifier, a span with its last group, or a word
  // beyond the list in the last block
  wire pop = work && (!is_span || is_mod || g_last);
  assign q_pop = {pop && cq, pop && !cq};
  wire row_end = (st == F_FILL) && clr_done && (erow || (pop && cur_end && wi == 3'd7));

  // the link word: the next block; at the first block and a chunk's last one, the next chunk, which is
  // handed to the reader (ho) unless the row ends here
  wire        chunk_end = first || cur[2:0] == 3'd7;
  wire [14:0] lnk = {q_head[14:3], 3'b000};
  wire        guard = (nblk >= 10'(MAX_BLOCKS - 8));
  wire [14:0] nxt_n = chunk_end ? lnk : cur + 15'd1;
  wire        ho = pop && is_link && chunk_end && !cur_tail && !guard;
  wire [2:0]  ho_k = (tail[14:3] == lnk[14:3]) ? tail[2:0] : 3'd7;   // the chunk's last block to read
  wire [2:0]  ho_k1 = ho_k - 3'd1;

  always_ff @(posedge clk) begin
    late <= 1'b0;
    if (frame_go) go_pend <= 1'b1;
    if (ln_go) begin
      shown <= {1'b0, ln_row};
      db <= ln_row[BB-1:0];
      if (go_pend || fr <= ln_row) late <= 1'b1;
    end
    // the reader: a read is taken; a row's first block; a chunk
    for (int k = 0; k < 2; k++)
      if (r_take[k]) r_pend[k] <= 1'b0;
    if (st == F_TAB1 && !head_empty) begin
      r_pend[head[0]] <= 1'b1;
      r_blk[head[0]] <= head;
      r_nb[head[0]] <= 2'd0;
    end
    if (ho) begin                                     // the even blocks up to ho_k, the odd ones
      r_pend[0] <= 1'b1;
      r_blk[0] <= lnk;
      r_nb[0] <= ho_k[2:1];
      r_pend[1] <= ho_k != 3'd0;
      r_blk[1] <= {lnk[14:3], 3'd1};
      r_nb[1] <= ho_k1[2:1];
    end
    if (rst) begin
      st <= F_WAIT;
      go_pend <= 1'b0;
      r_pend <= '0;
      fr <= HEIGHT;
      shown <= '1;
    end else case (st)
      F_WAIT:
        if (go_pend) begin
          go_pend <= 1'b0;
          pic_l <= pic;
          fr <= '0;
          shown <= '1;
        end else if (fr != HEIGHT && $signed({1'b0, fr}) < $signed(shown) + NBUF) begin
          rt_addr <= (pic_l ? 11'd768 : 11'd0) + (LAYER == 1 ? 11'd384 : 11'd0) + 11'(fr);
          lay <= LAYER == 1;
          clr <= '0;
          st <= F_TAB;
        end
      F_TAB: begin                               // the row table is read; clearing begins
        if (!clr_done) clr <= clr + 1'd1;
        st <= F_TAB1;
      end
      F_TAB1: begin                              // (the reader asks for the first block)
        if (!clr_done) clr <= clr + 1'd1;
        tail <= rt_data[17:3];
        fill <= rt_data[2:0];
        erow <= head_empty;
        cur <= head;
        first <= 1'b1;
        cur_tail <= tail_is_head;
        cur_end <= tail_is_head;
        nblk <= '0;
        wi <= '0;
        mid <= 1'b0;
        half_next <= 1'b0;
        st <= F_FILL;
      end
      F_FILL: begin
        if (!clr_done) clr <= clr + 1'd1;
        if (paint) begin
          mid <= !g_last;
          g_cur <= g + 1'd1;
        end
        if (pop) begin
          wi <= wi + 1'd1;
          if (is_span) half_next <= is_mod;
          if (is_link) begin
            nxt <= nxt_n;
            nxt_tail <= (nxt_n == tail);
            cur_end <= cur_tail || (chunk_end && guard);
          end
          if (wi == 3'd7 && !cur_end) begin       // on to the next block
            cur <= nxt;
            cur_tail <= nxt_tail;
            first <= 1'b0;
            nblk <= nblk + 1'd1;
          end
        end
        if (row_end) begin
          if (LAYER == 2 && !lay) begin          // the row's 0x41 list over it (no clearing)
            rt_addr <= (pic_l ? 11'd768 : 11'd0) + 11'd384 + 11'(fr);
            lay <= 1'b1;
            st <= F_TAB;
          end else begin
            fr <= fr + 1'd1;
            st <= F_WAIT;
          end
        end
      end
      default: st <= F_WAIT;
    endcase
  end
  assign cur_pic = pic_l;
  assign filling = (st != F_WAIT) || (fr != HEIGHT);
  // URGENT (2026-12-05). D asks first, but a job of the chain that a memory has begun goes on, up to 25 clocks of
  // a PSRAM, and between two of D's chunks the chain's jobs come in: in Star Wars' reactor corridor, with the
  // chain making the next picture, D took a third longer for a chunk and 3 to 7 rows a frame were late. While D
  // is close behind the display, the chain waits (it is slower then; the picture is right).
  always_ff @(posedge clk)
    urgent <= !rst && fr != HEIGHT && $signed({1'b0, fr}) <= $signed(shown) + URGENT_ROWS;

`ifndef ALTERA_RESERVED_QIS
  initial if (SPAN0_BASE[19:0] != 20'd0 || SPAN1_BASE[19:0] != 20'd0) begin
    $display("g3d_rowfill: the span areas must start at a multiple of 1 MB"); $stop;
  end
  // the reader never asks for more than a queue holds, nor for a block while a read is still to be asked for
  always @(posedge clk) if (!rst) begin
    for (int k = 0; k < 2; k++)
      if (r_take[k] && q_room[k] < {1'b0, m_len[k]}) begin
        $display("g3d_rowfill: port %0d asks for %0d words with room for %0d", k, m_len[k], q_room[k]); $stop;
      end
    if ((ho && (r_pend[0] || r_pend[1])) || (st == F_TAB1 && !head_empty && r_pend[head[0]])) begin
      $display("g3d_rowfill: a read is asked for while one is still waiting"); $stop;
    end
  end
`endif
endmodule
