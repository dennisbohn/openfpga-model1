// SPDX-License-Identifier: GPL-3.0-or-later
//
// g3d_mem: the 3D layer's memory ports on the three memories (docs/stage4.md, "Memory").
//
// WHAT IS WHERE (word addresses of the 3D layer's map -> memory):
//   PSRAM 0   the polygon ROM (ROM_LO..ROM_HI, from the chip's word 0), 16 MB;
//             with p0_free - a game whose polygon ROM is 12 MB at most (Star Wars; the description's
//             configuration bit 5) - its last 4 MB hold the span blocks with an even number (from its word
//             300000, block b of picture p at {p, b[14:1]}: one after another) and the sort's work areas and
//             the order stream (WRK_LO + 20000..WRK_HI, from 380000)
//   PSRAM 1   the quad records (WRK_LO.., 2 x 10000 words; from its word 0, the second set 2 MB up: c_hi),
//             the colour RAM and the light parameters (TGP_LO, LP_LO: from 100000),
//             the display lists with the walker's copy and the colour table (from 140000 and 154000),
//             the span blocks (from 200000, block b of picture p at {b[0], p, b[14:1]}: the even ones and the
//             odd ones each one after another; with p0_free only the odd ones are used), and without p0_free
//             the sort's work areas and the order stream (behind the records)
//   SDRAM     the polygon RAM, through the system's job port (nothing else: since 2026-11-29 the 3D layer does
//             not wait for the memory that the V60, the 2D layer, the sound board, the TGP and the I/O board
//             share - Star Wars' corridor took 101 % of a picture's time at 75 % SDRAM load, 57 % without it)
// The V60 writes the display lists and the colour table in the SDRAM, where it also reads them; each of its
// writes there is repeated here (mw_*, a queue of 16) and written into PSRAM 1.
//
// BOTH PSRAMS FOR THE SPAN LISTS AND THE SORT (2026-12-01, with p0_free). In Star Wars' jump to light speed
// (9,000 to 11,000 records, 110,000 span words a picture) PSRAM 1 - records, lists, colour RAM, the sort's
// areas, all span lists, which the row fill reads again for every frame - was busy three quarters of the
// time and PSRAM 0 half of it; the sort and edge walk took 2.65 frames a picture, and the display got 13
// pictures of 18. A row's first block has the row's number, so the rows alternate between the two memories.
// Which memory a job of the sort and edge walk or of the row fill is for they say themselves (s_p0: from
// registers and little else - worked out from the address it was the Pocket build's slowest path again and
// again: sortedge's state -> its address -> the memory here -> ready -> its stall).
//
// Clients (docs/stage4.md's port shape, word addresses): 0 the list walker and the colour unit (with a byte mask
// for the 16-bit colour RAM writes; the walker also reads and writes lines of 8 words: its copy of a list),
// 1 and 2 the engines' ports (g3d_eport: they write a quad record as one line), 3 the sort and edge walk (the
// edge walk writes a span block as one line), 4 and 5 the row fill: 4 reads span blocks with an even number
// (on PSRAM 0 with p0_free, else on PSRAM 1), 5 those with an odd number (PSRAM 1), each a burst of r_len
// words (8 to 32: up to four blocks, which lie one after another in that memory). A line write's words come
// as the memory takes them (l_data, l_take). A client has one job at a time here: its ready stays low until
// its last read word has come. Each memory does one job at a time; a line is an 8-word burst of the aligned
// line, a row fill burst is aligned to its length (never across a PSRAM row).
// WHO GOES FIRST on a PSRAM: the row fill (it keeps pace with the beam; client 5 before 4 on PSRAM 1), then the V60's writes (stage A reads
// what it wrote), then stage A (walker, engines) and the sort and edge walk IN TURN (la). Either of the two
// alone first starved the other: the sort and edge walk ask nearly all the time (until 2026-11-26 stage A took
// 3 frames a picture behind them), and behind stage A they were the slowest part (until 2026-12-01).
//
// drop: the chain (clients 0-3) is being reset to start over (g3d_top's restart; it has none at present). A job
// of theirs that a memory already works on is finished there, but its read words go nowhere: they would arrive
// at a client that no longer waits for them. While drop is high no new job of clients 0-3 is taken. The row
// fill (4, 5) is not reset and keeps its jobs.
module g3d_mem #(
    parameter logic [23:0] ROM_LO = 24'h700000,
    parameter logic [23:0] ROM_HI = 24'hB00000,
    parameter logic [23:0] WRK_LO = 24'hBA0000,
    parameter logic [23:0] WRK_HI = 24'hBF0000,
    parameter logic [23:0] TGP_LO = 24'hB00000,   // colour RAM, 1 MB
    parameter logic [23:0] TGP_HI = 24'hB40000,
    parameter logic [23:0] LP_LO  = 24'hB80000,   // light parameters
    parameter logic [23:0] LP_HI  = 24'hBA0000,
    parameter logic [23:0] SPN_LO = 24'h400000,   // the span areas (2 MB, bytes 1000000-11FFFFF, which no client
    parameter logic [23:0] SPN_HI = 24'h480000    // uses otherwise)
) (
    input  logic             clk,
    input  logic             rst,
    input  logic             p0_free,      // PSRAM 0's last 4 MB are free (for the checks here: s_p0 comes with it)
    input  logic [4:0]       drop,         // per client: it is being reset (the row fill's 5 never is)
    input  logic             d_urgent,     // the row fill is close behind the display: no new job of clients 0-3
    input  logic [4:0]       c_hi,         // per client: its PSRAM 1 job goes 2 MB up (the second
                                           // set of record areas, g3d_top)

    input  logic [5:0]       c_valid,
    output logic [5:0]       c_ready,
    input  logic [5:0]       c_write,
    input  logic [5:0]       c_line,
    input  logic [5:0][23:0] c_addr,
    input  logic [5:0][31:0] c_wdata,
    input  logic [1:0][5:0]  r_len,        // the row fill's (clients 4, 5) read: its words (8 to 32)
    input  logic [3:0]       w_mask,       // the walker's byte mask
    // line writes (c_write and c_line of clients 0-3, a PSRAM job of 8 words - the walker's copy of a list, the
    // engines' records, the edge walk's span blocks): the word the memory takes next, and the clock in which it
    // takes one
    input  logic [3:0][31:0] l_data,
    output logic [3:0]       l_take,
    // client 0's job is the colour unit's, which reads only the colour RAM and the colour table: PSRAM 1; else it is
    // the walker's, and w_adr is its address (c_addr[0] before the choice between the two)
    input  logic             w_p1,
    input  logic [23:0]      w_adr,
    // client 3's / client 4's job is for PSRAM 0 (else PSRAM 1; client 5's always is)
    input  logic [1:0]       s_p0,
    output logic [5:0]       c_rvalid,
    output logic [5:0][31:0] c_rdata,

    // the SDRAM, through the system's job port: one job out at a time, read data in order
    output logic             s_valid,
    input  logic             s_ready,
    output logic             s_write,
    output logic [25:2]      s_addr,
    output logic [31:0]      s_wdata,
    output logic [3:0]       s_mask,
    input  logic             s_rvalid,
    input  logic [31:0]      s_rdata,

    // the PSRAM controllers (rtl/psram/psram_burst.sv)
    output logic [1:0]       p_valid,
    input  logic [1:0]       p_ready,
    output logic [1:0]       p_write,
    output logic [1:0][21:0] p_addr,
    output logic [1:0][6:0]  p_len,
    output logic [1:0][3:0]  p_bskip,      // bytes of the word a write leaves alone

    input  logic [1:0]       p_take,
    output logic [1:0][31:0] p_wdata,
    input  logic [1:0]       p_rvalid,
    input  logic [1:0][31:0] p_rdata,

    // the V60's writes into a display list or the colour table (m1_sys), repeated into PSRAM 1
    input  logic             mw_valid,
    input  logic [23:0]      mw_addr,      // word address in the V60's map (180000.., 244000..)
    input  logic [31:0]      mw_data,
    input  logic [3:0]       mw_mask,
    output logic             mw_afull      // the queue is nearly full: m1_sys holds the V60's next write
);

  // ------------------------------------------------------------------ where a job goes
  // 0 SDRAM, 1 PSRAM 0, 2 PSRAM 1. The walker's and the engines' by the address; the V60's areas the 3D layer
  // reads are the display lists with the walker's copy (word 180000-18FFFF) and the colour table (244000-247FFF).
  function automatic logic is_list(input logic [23:0] a); return a[23:16] == 8'h18; endfunction
  function automatic logic is_xlat(input logic [23:0] a); return a[23:14] == 10'h091; endfunction
  function automatic logic is_span(input logic [23:0] a); return a >= SPN_LO && a < SPN_HI; endfunction
  localparam logic [23:0] SRT_LO = WRK_LO + 24'h020000;       // behind the record areas: the sort's, the order stream
  function automatic logic [1:0] by_addr(input logic [23:0] a);
    return (a >= ROM_LO && a < ROM_HI) ? 2'd1 :
           is_span(a) ? (p0_free && !a[3] ? 2'd1 : 2'd2) :
           (a >= SRT_LO && a < WRK_HI) ? (p0_free ? 2'd1 : 2'd2) :
           ((a >= WRK_LO && a < SRT_LO) || (a >= TGP_LO && a < TGP_HI) || (a >= LP_LO && a < LP_HI)
            || is_list(a) || is_xlat(a)) ? 2'd2 : 2'd0;
  endfunction
  logic [5:0][1:0] tgt;
  always_comb begin
    // (client 0: the choice between walker and colour unit, then the address, then the memory it is for, then ready
    // was one of the Pocket build's slowest paths, builds e24n1 and e24n3; the colour unit's memory is known before)
    tgt[0] = w_p1 ? 2'd2 : by_addr(w_adr);
    for (int c = 1; c < 3; c++) tgt[c] = by_addr(c_addr[c]);
    tgt[3] = s_p0[0] ? 2'd1 : 2'd2;
    tgt[4] = s_p0[1] ? 2'd1 : 2'd2;
    tgt[5] = 2'd2;
  end
`ifndef ALTERA_RESERVED_QIS
  always @(posedge clk) if (!rst) begin
    for (int c = 0; c < 6; c++)
      if (c_valid[c] && by_addr(c_addr[c]) != tgt[c]) begin
        $display("g3d_mem: client %0d asks for %06x, not in the memory it says", c, c_addr[c]); $stop;
      end
    // the row fill: even blocks on 4, odd ones on 5, bursts aligned to their length
    for (int c = 4; c < 6; c++)
      if (c_valid[c] && (c_addr[c][3] != (c == 5) || r_len[c - 4] == 6'd0 || r_len[c - 4][2:0] != 3'd0
                         || r_len[c - 4] > 6'd32 || (r_len[c - 4] > 6'd8 && c_addr[c][4] != 1'b0)
                         || (r_len[c - 4] > 6'd16 && c_addr[c][5] != 1'b0))) begin
        $display("g3d_mem: the row fill's read %0d at %06x for %0d words is not of its shape", c, c_addr[c], r_len[c - 4]);
        $stop;
      end
    // nothing writes into the polygon ROM
    if (p_valid[0] && p_write[0] && (!p0_free || p_addr[0] < 22'h300000)) begin
      $display("g3d_mem: a write into the polygon ROM, PSRAM 0 word %06x", p_addr[0]); $stop;
    end
  end
`endif

  // ------------------------------------------------------------------ one job per memory
  // whose job: 0-5 the clients, 6 the V60's write (the queue's head)
  localparam logic [2:0] W_MIR = 3'd6;
  logic [2:0]       busy, sent;         // [memory]
  logic [2:0][2:0]  own;                // whose job it is
  logic [2:0][5:0]  left;               // words still to come (0: a single write)
  logic [2:0][23:0] jadr;
  logic [2:0][31:0] jdat;
  logic [2:0]       jwr;
  logic [2:0]       jlw;                // a line write
  logic [3:0]       jmask;
  logic [2:0][3:0]  jbs;                // PSRAM: bytes a write skips (the walker's colour RAM writes, the V60's)
  logic [5:0]       cwait;              // a client waits for read words
  logic             rr0;                // PSRAM 0: whose turn among the engines
  logic [2:0]       la;                 // [memory] its last job was one of stage A (walker, engines)
  logic [2:0]       orphan;             // [memory] the job's client was reset meanwhile
  logic [2:0]       kill;               // [memory] read words of the job go nowhere
  logic [5:0]       cv;                 // the clients' requests that may be taken
  always_comb cv = c_valid & ~{1'b0, drop} & ~{2'b00, {4{d_urgent}}};
  wire  [7:0]       drop8 = {3'b000, drop};      // (5, 6: never dropped)
  always_comb
    for (int m = 0; m < 3; m++) kill[m] = orphan[m] || drop8[own[m]];

  // a job of stage A waited in the clock before, per PSRAM (registers: the sort and edge walk's ready does not
  // come to depend on the others' addresses)
  logic [2:1]       a_want;
  always_ff @(posedge clk)
    for (int m = 1; m < 3; m++)
      a_want[m] <= !rst && ((cv[0] && !cwait[0] && tgt[0] == 2'(m) && !c_ready[0]) ||
                            (cv[1] && !cwait[1] && tgt[1] == 2'(m) && !c_ready[1]) ||
                            (cv[2] && !cwait[2] && tgt[2] == 2'(m) && !c_ready[2]));

  // ------------------------------------------------------------------ the V60's writes
  // (16 x 60 bits as registers and their read multiplexer cost about 500 ALM in build gs5; an MLAB until
  // 2026-12-01, now block RAM, for LABs: the head is read a clock ahead, a word pushed is seen a clock later)
  (* ramstyle = "M10K, no_rw_check" *) logic [59:0] mq [16];   // {address, data, mask}
  logic [59:0] mq_h;                    // the head of the queue
  logic [3:0] mq_wp, mq_rp;
  logic [4:0] mq_n, mq_vis;             // words in the queue; of them to be seen
  logic       mw_d;
  wire        mq_any = mq_vis != 5'd0;
  wire        mq_pop;
  wire  [3:0] mq_rp_n = mq_pop ? mq_rp + 4'd1 : mq_rp;
  always_ff @(posedge clk) begin
    if (mw_valid) mq[mq_wp] <= {mw_addr, mw_data, mw_mask};
    mq_h <= mq[mq_rp_n];
  end
  always_ff @(posedge clk) begin
    if (rst) begin mq_wp <= '0; mq_rp <= '0; mq_n <= '0; mq_vis <= '0; mw_d <= 1'b0; mw_afull <= 1'b0; end
    else begin
      if (mw_valid) mq_wp <= mq_wp + 4'd1;
      mw_d   <= mw_valid;
      mq_vis <= mq_vis + {4'd0, mw_d} - {4'd0, mq_pop};
      if (mq_pop) mq_rp <= mq_rp + 4'd1;
      mq_n     <= mq_n + {4'd0, mw_valid} - {4'd0, mq_pop};
      mw_afull <= mq_n + {4'd0, mw_valid} - {4'd0, mq_pop} >= 5'd12;
    end
  end
`ifndef ALTERA_RESERVED_QIS
  always @(posedge clk) if (!rst && mw_valid && mq_n == 5'd16) begin $display("g3d_mem: the mirror queue ran over"); $stop; end
`endif
  // the head of the queue: a list word or a colour table word (no other address comes in)
  wire [23:0] mq_padr = {7'b0001010, !is_list(mq_h[59:36]), mq_h[51:36]};   // 14xxxx, 15xxxx

  // ------------------------------------------------------------------ the choice per memory
  // (the last that asks is taken)
  logic [2:0][2:0] pick;
  logic [2:0]      any;
  always_comb begin
    for (int m = 0; m < 3; m++) begin any[m] = 1'b0; pick[m] = 3'd0; end
    // SDRAM (the polygon RAM): the walker, engine 0, engine 1
    for (int c = 2; c >= 0; c--)
      if (cv[c] && !cwait[c] && tgt[c] == 2'd0) begin any[0] = 1'b1; pick[0] = c[2:0]; end
    // PSRAM 0: the engines in turn (the polygon ROM); the sort and edge walk
    if (cv[1] && !cwait[1] && tgt[1] == 2'd1 && (!rr0 || !(cv[2] && !cwait[2] && tgt[2] == 2'd1))) begin
      any[1] = 1'b1; pick[1] = 3'd1;
    end else if (cv[2] && !cwait[2] && tgt[2] == 2'd1) begin
      any[1] = 1'b1; pick[1] = 3'd2;
    end
    if (cv[3] && !cwait[3] && tgt[3] == 2'd1 && (!a_want[1] || la[1])) begin any[1] = 1'b1; pick[1] = 3'd3; end
    // PSRAM 1: the engines (records), the walker and the colour unit; the sort and edge walk likewise; the V60's
    // writes
    for (int c = 1; c <= 2; c++)
      if (cv[c] && !cwait[c] && tgt[c] == 2'd2) begin any[2] = 1'b1; pick[2] = c[2:0]; end
    if (cv[0] && !cwait[0] && tgt[0] == 2'd2) begin any[2] = 1'b1; pick[2] = 3'd0; end
    if (cv[3] && !cwait[3] && tgt[3] == 2'd2 && (!a_want[2] || la[2])) begin any[2] = 1'b1; pick[2] = 3'd3; end
    if (mq_any) begin any[2] = 1'b1; pick[2] = W_MIR; end
    // the row fill before all
    for (int m = 1; m < 3; m++)
      if (cv[4] && !cwait[4] && tgt[4] == 2'(m)) begin any[m] = 1'b1; pick[m] = 3'd4; end
    if (cv[5] && !cwait[5]) begin any[2] = 1'b1; pick[2] = 3'd5; end
  end

  // THE SORT AND EDGE WALK'S AND THE ROW FILL'S READY ARE SAID DIRECTLY (2026-12-03). Through pick they are the
  // same values (pick is 3 only where take3 is true, 4 only where take4 is: the walker and the engines give it
  // 0, 1 or 2), but Quartus kept the way through pick's bits, and so the engines' addresses - address, the
  // memory it is for, pick, ready, the sort and edge walk's stall - were the Pocket build's slowest path
  // (build e7n, seed 17: 174 of its 300 worst). In simulation the old form is checked against it every clock.
  logic [2:1] take3, take4;
  wire        take5 = cv[5] && !cwait[5];
  always_comb
    for (int m = 1; m < 3; m++) begin
      take4[m] = cv[4] && !cwait[4] && tgt[4] == 2'(m) && !(m == 2 && take5);
      take3[m] = cv[3] && !cwait[3] && tgt[3] == 2'(m) && (!a_want[m] || la[m]) && !take4[m]
                 && !(m == 2 && (mq_any || take5));
    end
  always_comb begin
    c_ready = '0;
    for (int m = 0; m < 3; m++)
      if (!busy[m] && any[m] && pick[m] != W_MIR) c_ready[pick[m]] = 1'b1;
    c_ready[3] = (!busy[1] && take3[1]) || (!busy[2] && take3[2]);
    c_ready[4] = (!busy[1] && take4[1]) || (!busy[2] && take4[2]);
    c_ready[5] = !busy[2] && take5;
  end
`ifndef ALTERA_RESERVED_QIS
  logic [5:0] c_ready_ref;
  always_comb begin
    c_ready_ref = '0;
    for (int m = 0; m < 3; m++)
      if (!busy[m] && any[m] && pick[m] != W_MIR) c_ready_ref[pick[m]] = 1'b1;
  end
  always @(posedge clk) if (!rst && c_ready != c_ready_ref) begin
    $display("g3d_mem: ready %b said directly is not ready %b through the choice", c_ready, c_ready_ref); $stop;
  end
`endif
  assign mq_pop = !busy[2] && any[2] && pick[2] == W_MIR;

  // each client's address in the memory its job goes to, worked out beside the choice (not
  // behind it: client -> choice -> subtraction -> address register was the slowest path of the
  // Pocket build); a line from its first word
  // A SPAN BLOCK (2026-12-05): word w of block b of picture p is a = SPN_LO + {p, b, w} (a[18], a[17:3], a[2:0]);
  // its place drops the block number's lowest bit, so that the blocks with an even number lie one after
  // another, and so do those with an odd one - a row's blocks come in chunks of eight (g3d_sortedge), and
  // the row fill reads a chunk's even blocks and its odd ones as one burst each (on two memories with
  // p0_free, both on PSRAM 1 without it, there in two halves of the span area).
  function automatic logic [23:0] p0adr(input logic [23:0] a);
    return (a < ROM_LO) ? {6'b001100, a[18:4], a[2:0]} : (a >= SRT_LO) ? 24'h380000 + (a - SRT_LO) : a - ROM_LO;
  endfunction
  function automatic logic [23:0] p1adr(input logic [23:0] a, input logic hi);
    return is_list(a) ? {8'h14, a[15:0]} : is_xlat(a) ? {8'h15, a[15:0]} :
           (a < SPN_HI) ? {5'b00100, a[3], a[18:4], a[2:0]} :
           (a >= WRK_LO) ? (a - WRK_LO) | (hi ? 24'h080000 : 24'd0) :
           {4'h1, a[19:0]};                                             // (TGP_LO, LP_LO: B00000, B80000)
  endfunction
  // The row fill's two ports (4: even blocks, 5: odd ones) only read span blocks, aligned: their places are
  // put together from the address bits alone (the general translation for them took about 150 ALM; the
  // simulation checks above that they ask for nothing else, and below that the result is the same).
  logic [5:0][23:0] xadr;
  wire  [4:0]       c_hi5 = c_hi;
  always_comb begin
    for (int c = 0; c < 4; c++)
      xadr[c] = (tgt[c] == 2'd1 ? p0adr(c_addr[c]) : tgt[c] == 2'd2 ? p1adr(c_addr[c], c_hi5[c]) : c_addr[c])
                & (c_line[c] ? 24'hFFFFF8 : 24'hFFFFFF);
    xadr[4] = s_p0[1] ? {6'b001100, c_addr[4][18:4], 3'b000} : {6'b001000, c_addr[4][18:4], 3'b000};
    xadr[5] = {6'b001001, c_addr[5][18:4], 3'b000};
  end
`ifndef ALTERA_RESERVED_QIS
  always @(posedge clk) if (!rst)
    for (int c = 4; c < 6; c++)
      if (c_valid[c] && xadr[c] != ((tgt[c] == 2'd1 ? p0adr(c_addr[c]) : p1adr(c_addr[c], 1'b0)) & 24'hFFFFF8)) begin
        $display("g3d_mem: client %0d's place %06x is not the general one", c, xadr[c]); $stop;
      end
`endif

  // the chosen job, per memory
  logic [2:0]       n_wr, n_line;
  logic [2:0][23:0] n_adr;
  logic [2:0][31:0] n_dat;
  logic [2:0][5:0]  n_len;              // a read line's words
  always_comb
    for (int m = 0; m < 3; m++) begin
      n_wr[m]   = pick[m] == W_MIR ? 1'b1 : c_write[pick[m]];
      n_line[m] = pick[m] == W_MIR ? 1'b0 : c_line[pick[m]];
      n_len[m]  = pick[m] == 3'd4 ? r_len[0] : pick[m] == 3'd5 ? r_len[1] : 6'd8;
      n_dat[m]  = pick[m] == W_MIR ? mq_h[35:4] : c_wdata[pick[m]];
      n_adr[m]  = pick[m] == W_MIR ? mq_padr    : xadr[pick[m]];
    end

  // ------------------------------------------------------------------ the memories' sides
  assign s_valid = busy[0] && !sent[0];
  assign s_write = jwr[0];
  assign s_addr  = jadr[0];
  assign s_wdata = jdat[0];
  assign s_mask  = jmask;
  genvar p;
  generate for (p = 0; p < 2; p++) begin : pp      // (Quartus 18.1 wants generate here)
    assign p_valid[p] = busy[p + 1] && !sent[p + 1];
    assign p_write[p] = jwr[p + 1];
    assign p_addr[p]  = jadr[p + 1][21:0];
    assign p_len[p]   = jwr[p + 1] && !jlw[p + 1] ? 7'd1 : {1'd0, left[p + 1]};
    // (a line write on PSRAM 0 is the edge walk's)
    assign p_wdata[p] = !jlw[p + 1] ? jdat[p + 1] : p == 0 ? l_data[3] : l_data[own[p + 1][1:0]];
    assign p_bskip[p] = jbs[p + 1];
  end endgenerate

  // read words back to the client whose job it is
  wire [2:0]        m_rv = {p_rvalid[1], p_rvalid[0], s_rvalid};
  wire [2:0][31:0]  m_rd = {p_rdata[1], p_rdata[0], s_rdata};
  wire [2:0]        m_ready = {p_ready[1], p_ready[0], s_ready};
  wire [2:0]        m_take  = {p_take[1], p_take[0], 1'b0};
  always_comb
    for (int c = 0; c < 4; c++)
      l_take[c] = (busy[1] && jlw[1] && own[1] == 3'(c) && p_take[0]) || (busy[2] && jlw[2] && own[2] == 3'(c) && p_take[1]);
`ifndef ALTERA_RESERVED_QIS
  always @(posedge clk) if (!rst)
    for (int m = 0; m < 2; m++)
      if (!busy[m] && any[m] && n_wr[m] && n_line[m] && !(m == 1 && pick[m] == 3'd3)) begin
        $display("g3d_mem: a line write of client %0d that is not for PSRAM 1", pick[m]); $stop;
      end
`endif
  logic [5:0][31:0] c_rdata_g;          // (the general routing)
  always_comb begin
    c_rvalid  = '0;
    c_rdata_g = '0;
    for (int m = 0; m < 3; m++)
      if (busy[m] && !jwr[m] && left[m] != 6'd0 && m_rv[m] && !kill[m]) begin
        c_rvalid[own[m][2:0] < 3'd6 ? own[m] : 3'd0] = 1'b1;
        c_rdata_g[own[m][2:0] < 3'd6 ? own[m] : 3'd0]  = m_rd[m];
      end
    // the row fill's words come from one memory each: no routing (valid only with c_rvalid)
    c_rdata[3:0] = c_rdata_g[3:0];
    c_rdata[4]   = s_p0[1] ? p_rdata[0] : p_rdata[1];
    c_rdata[5]   = p_rdata[1];
  end
`ifndef ALTERA_RESERVED_QIS
  always @(posedge clk) if (!rst)
    for (int c = 4; c < 6; c++)
      if (c_rvalid[c] && c_rdata[c] !== c_rdata_g[c]) begin
        $display("g3d_mem: client %0d's read word %08x is not the general one", c, c_rdata[c]); $stop;
      end
`endif

  always_ff @(posedge clk) begin
    if (rst) begin
      busy <= '0; sent <= '0; cwait <= '0; rr0 <= 1'b0; orphan <= '0;
    end else begin
      cwait <= cwait & ~{1'b0, drop};
      for (int m = 0; m < 3; m++) begin
        // a new job
        if (busy[m] && drop8[own[m]]) orphan[m] <= 1'b1;
        if (!busy[m] && any[m]) begin
          busy[m] <= 1'b1; sent[m] <= 1'b0; own[m] <= pick[m]; orphan[m] <= 1'b0;
          jwr[m]  <= n_wr[m];
          jdat[m] <= n_dat[m];
          jadr[m] <= n_adr[m];            // the address in that memory; a line from its first word
          if (m == 0) jmask <= pick[m] == 3'd0 ? w_mask : 4'b1111;
          jbs[m] <= pick[m] == 3'd0 ? ~w_mask : pick[m] == W_MIR ? ~mq_h[3:0] : 4'b0000;
          left[m] <= n_wr[m] && !n_line[m] ? 6'd0 : n_line[m] ? n_len[m] : 6'd1;
          jlw[m]  <= n_wr[m] && n_line[m];
          if (!n_wr[m]) cwait[pick[m]] <= 1'b1;
          if (m == 1) rr0 <= pick[m] == 3'd1;
          if (pick[m] <= 3'd2) la[m] <= 1'b1;
          if (pick[m] == 3'd3) la[m] <= 1'b0;
        end
        // taken by the memory
        if (busy[m] && !sent[m] && m_ready[m]) begin
          sent[m] <= 1'b1;
          if (m == 0 && jwr[0]) begin busy[0] <= 1'b0; orphan[0] <= 1'b0; end  // an SDRAM write is done when taken
        end
        // a PSRAM write is done when its (last) word is taken
        if (m != 0 && busy[m] && jwr[m] && m_take[m]) begin
          if (jlw[m] && left[m] != 6'd1) left[m] <= left[m] - 6'd1;
          else begin busy[m] <= 1'b0; orphan[m] <= 1'b0; end
        end
        // read words
        if (busy[m] && !jwr[m] && left[m] != 6'd0 && m_rv[m]) begin
          left[m] <= left[m] - 6'd1;
          if (left[m] == 6'd1) begin
            busy[m] <= 1'b0;
            orphan[m] <= 1'b0;
            if (!kill[m]) cwait[own[m][2:0] < 3'd6 ? own[m] : 3'd0] <= 1'b0;   // an orphan's client may wait for another job
          end
        end
      end
    end
  end

endmodule
