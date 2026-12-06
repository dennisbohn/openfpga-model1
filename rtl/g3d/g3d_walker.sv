// SPDX-License-Identifier: GPL-3.0-or-later
//
// g3d_walker: the list walker of the 3D layer (stage A of docs/stage4.md). It walks the
// display list twice as MAME's tgp_render does (render_pass: the objects of command 1 and the
// direct lists, then the objects of command 0x41), keeps the view state the list sets, and
// hands every object and direct list to one of two geometry engines (rtl/fpe/fpe.sv running
// tools/geo_ucode.py) as a 32-word job. Commands 4, 5 and 6 (colour RAM, polygon RAM, light
// parameters) are carried out when both engines are idle, so that every job sees the memory as
// MAME's walk had it at that point. The specification is the walker of sim/geo/gen_geo.py.
//
// What it leaves for the sort: one segment per job in list order (where the engine put its
// records, how many, and the key the object left for z rule 0) and one group per viewport
// command or pass end that closes a non-empty run of segments, with that viewport's scissor.
//
// Jobs: each engine has two slots of 32 words in its job RAM (port A is the walker's). The
// walker writes words 1..30 and then the command word; the engine works through its slots in
// turn, writes its results (28 first record's address, 30 count | bit 31 key valid, 31 key)
// and clears the command word, which the wrapper reports as e_done. The list is read as 32-bit
// words: every offset the commands use is even, so readi(off) is word off/2 and readi16 its
// low half.
module g3d_walker #(
    parameter logic [23:0] LIST_W = 24'h180000,  // display list 0 (byte 600000); list 1 at +4000
    parameter logic [23:0] SHDW_W = 24'h188000,  // the walker's copy of the list it walks (byte 620000)
    parameter logic [23:0] TGP_W  = 24'hB00000,  // colour RAM (byte 2C00000), two entries a word
    parameter logic [23:0] LP_W   = 24'hB80000,  // light parameters (byte 2E00000), 4 words a mode
    parameter logic [23:0] PRAM_W = 24'hC00000,  // polygon RAM (byte 3000000)
    parameter logic [23:0] REC0_W = 24'hBA0000,  // engine 0's records (byte 2E80000)
    parameter logic [23:0] REC1_W = 24'hBB0000   // engine 1's records (byte 2EC0000)
) (
    input  logic        clk,
    input  logic        rst,
    input  logic        start,      // MAME would render now: walk the list
    input  logic        list1,      // the list to walk
    input  logic [13:0] list_top,   // the highest word of a list the V60 has written since the reset
    input  logic        odd,        // MAME's frame number is odd (blinking colours)
    output logic        busy,

    // memory: list reads, the writes of commands 4, 5, 6; one job at a time
    output logic        m_valid,
    input  logic        m_ready,
    output logic        m_write,
    output logic        m_line,     // the aligned line of 8 words (the list's copy): read, or written from m_ldata
    output logic [31:0] m_ldata,    // a line write's next word
    input  logic        m_ltake,    // ... is taken in this clock
    output logic [23:0] m_addr,
    output logic [31:0] m_wdata,
    output logic [3:0]  m_mask,
    input  logic        m_rvalid,
    input  logic [31:0] m_rdata,

    // the engines' job RAMs: engine j_e, word j_adr = {slot, index}
    output logic        j_we,
    output logic        j_e,
    output logic [5:0]  j_adr,
    output logic [31:0] j_wd,
    input  logic [31:0] j_rd,       // the word at j_e, j_adr of the clock before
    input  logic [1:0]  e_done,     // engine k cleared the command word of its current slot
    input  logic        x_idle,     // the colour unit (g3d_colour) has coloured every record so far: the
                                    // colour RAM may change (command 4) like when both engines are idle

    // tables for the sort
    output logic        s_we,
    output logic [9:0]  s_adr,
    output logic [67:0] s_wd,       // {first record's line 21, count 14, key valid 1, last key 32}
    output logic        g_we,
    output logic [5:0]  g_adr,
    output logic [85:0] g_wd,       // {above 1, first segment 10, segments 11, x left, x right,
                                    //  y top, y bottom: 16 bits each, signed}
    output logic [10:0] n_seg,
    output logic [6:0]  n_grp
);

  // ------------------------------------------------------------------ the view state
  // words 1..25 of a job: matrix 1..12, centre and view 13..18 (xc, yc, x1, x2, y1, y2 as
  // set_viewport keeps them), zoom 19..20, shift 21..22, light 23..25. A block RAM read a clock ahead
  // (2026-12-01): only a job's write reads it, word after word, so the address is the job's next word (word 1
  // before the job starts). Read the plain way, without a clock, Quartus made the same RAM but added a register
  // and a multiplexer a bit for a word written in the clock before - which no state before a job does (the
  // simulation checks it, at the end of the module).
  (* ramstyle = "M10K, no_rw_check" *) logic [31:0] st [0:31];
  logic        st_we;
  logic [4:0]  st_wa;
  logic [31:0] st_wd;
  logic [31:0] st_q;
  logic [4:0]  st_ra;
  always_ff @(posedge clk) begin
    if (st_we) st[st_wa] <= st_wd;
    st_q <= st[st_ra];
  end
  // (the view state is carried from list to list like st; the system's reset - a game starts -
  // makes it zero, as at power-up: see the reset below)
  logic        spec = 1'b0;             // command 7
  logic signed [15:0] vx1 = '0, vx2 = '0, vy1 = '0, vy2 = '0;   // the view again, for the scissor

  // float(k) / 255 for the light parameters (geo_ref.light_param), written by
  // sim/g3d/gen_walk.py; the synthesis reads it next to the project, a testbench loads it
  logic [31:0] div255 [0:255];
`ifdef ALTERA_RESERVED_QIS
  initial $readmemh("g3d_div255.mem", div255);
`endif
  logic [7:0]  dv_a;
  logic [31:0] dv_q;
  always_ff @(posedge clk) dv_q <= div255[dv_a];

  // ------------------------------------------------------------------ the engines' slots
  logic [1:0]      wslot, rslot;        // per engine: the slot written next, finished next
  logic [1:0][1:0] sbusy;               // [engine][slot]: a job is in it
  logic [1:0][1:0][9:0] sseg;           // [engine][slot]: its segment
  logic [1:0]      efirst;              // no job yet in this picture: it gets its record area
  logic [1:0][1:0] pend;                // done reports not collected yet
  wire             all_idle = sbusy == '0 && pend == '0 && x_idle;
  wire [1:0]       nb0 = {1'b0, sbusy[0][0]} + {1'b0, sbusy[0][1]};
  wire [1:0]       nb1 = {1'b0, sbusy[1][0]} + {1'b0, sbusy[1][1]};
  // A job goes only to an engine that has none: one that waited in an engine's second slot was
  // bound to that engine, and behind a long job (an object can be a hundred times the average) it
  // sat there while the other engine ran out of work - a picture of the pit lane took 2.2 M clocks
  // of geometry instead of 1.65 M. The walker has the next job ready while both work, so an
  // engine waits only the 31 words of the hand-over.
  wire             free0 = nb0 == 2'd0;
  wire             free1 = nb1 == 2'd0;

  // ------------------------------------------------------------------ the sequence
  typedef enum logic [5:0] {
    S_IDLE, S_PINIT, S_CMD, S_DEC, S_O1, S_O2, S_O3, S_DSKIP, S_DSTEP, S_VP,
    S_BAR, S_M1, S_M2, S_M3, S_M4, S_L0, S_L1, S_L2, S_SETN, S_SPEC, S_PEND, S_FIN, S_GRP,
    S_ISSUE, S_IW, S_C0, S_C1, S_C2, S_C3, S_C4, S_RD, S_RDW, S_WR, S_CHK, S_C2B,
    S_CP0, S_CP1, S_CP2
  } state_t;
  state_t s, ret, iret, gret, cret;

  logic        pass, lst, odd_q;
  logic [13:0] w, roff;                 // the list position in words, the word a read wants
  logic [31:0] rv, typ, adr, n, k, tex, padr, size;
  logic [4:0]  sb, sn, si;              // a setting's first state word, its length, how far
  logic [1:0]  sub, jcmd;
  logic        je, ce;
  logic [4:0]  jw;
  assign st_ra = s == S_IW ? jw + 5'd1 : 5'd1;
  logic [9:0]  seg, gfirst;
  logic [5:0]  grp;
  logic [23:0] cstart;
  logic [31:0] ccount;

  // ------------------------------------------------------------------ long objects in pieces
  // An object is one job, and one of a thousand records keeps its engine busy long after the
  // other has run out of work (the winner's ceremony of Virtua Racing: 1529 of 5500 records in
  // one object, a third of stage A with one engine idle). The engine can begin an object at any
  // record (job word 26's upper half: the records to pass over) and stop at a count (the
  // size), so a long object is handed out as two halves, each a segment of its own, in the
  // list's order. (Passing over costs about 60 clocks a record, a tenth of working on it: more
  // and smaller pieces, each passing over all before it, cost more than they balanced.) How
  // long an object is the walker only knows afterwards (the engine gives back what was left of
  // the size): the addresses of the last pictures' long objects are kept here with half their
  // length. Being wrong about a length costs time, never the picture: a second half past the
  // object's end is empty, and it has the list's own size.
  localparam int NLONG = 4;
  logic [NLONG-1:0]  lg_v = '0;
  logic [23:0]       lg_adr [NLONG];
  logic [7:0]        lg_n   [NLONG];          // half the records, in units of 64, rounded up
  logic [$clog2(NLONG)-1:0] lg_next = '0;
  logic [1:0][23:0]  jb_adr;                  // per engine: its job's object,
  logic [1:0][15:0]  jb_size;                 // the size it was given (the engine's count's low half),
  logic [1:0]        jb_learn;                // and whether its length is to be taken
  logic              ck, cn;                  // the piece in turn, the last piece
  logic [7:0]        plen;                    // the first piece's records / 64
  logic [15:0]       crem;
  logic              hit;
  logic [7:0]        hit_n;
  logic [NLONG-1:0]  lg_same;                 // the entry of the reporting job's object
  always_comb begin
    hit = 1'b0; hit_n = '0;
    for (int i = 0; i < NLONG; i++) begin
      if (lg_v[i] && lg_adr[i] == padr[23:0]) begin hit = 1'b1; hit_n = lg_n[i]; end
      lg_same[i] = lg_v[i] && lg_adr[i] == jb_adr[ce];
    end
  end
  wire  [15:0] used = jb_size[ce] - crem;
  // the first half is less than the list's size (a size of 0 is none)
  wire         size_ok = rv == 32'd0 || rv[31:14] != 18'd0 || rv[13:6] > hit_n;
  wire  [15:0] half = used + 16'd127;

  // THE LIST'S COPY (2026-11-27). MAME renders a list in one moment; the walker reads it while the engines
  // work, over a frame and more. Star Wars writes a list in two parts over two frames (its first 190 words
  // right after the flip that takes it off the screen, the rest during the frame after), so a picture that
  // was late got the first part of the next picture - and at the end of the jump to light speed, where the
  // next list is a third as long, the end of its streaks was gone (the stars in the middle of the screen).
  // So the walker first copies the list, words 0 to list_top (the first time after a reset all of it: what
  // lies beyond was never written, and is then the same in the copy), to SHDW_W in the same memory, and walks
  // the copy; a direct list's job points into the copy too.
  // (2026-12-01) A line of 8 words at a time: one line read into cbuf, then written as one line. Word by word
  // (a single read and a write each) the copy took 40 clocks a word beside the sort and edge walk, in Star
  // Wars' jump to light speed 0.45 frames a picture in which both engines stood idle.
  wire  [23:0] lsrc  = LIST_W + (lst ? 24'h4000 : 24'h0);
  wire  [23:0] lbase = SHDW_W;
  logic [13:0] ci, ctop;
  // (cbuf is in block RAM since 2026-12-01, for LABs: its word is there a clock after the address - a line
  // write's next word is read a clock ahead, a read of the copy takes a second clock, rd2)
  (* ramstyle = "M10K, no_rw_check" *) logic [31:0] cbuf [8];
  logic [3:0]  cn8;                     // words of the line that have come / gone
  // ... and afterwards the walker reads its copy through the same eight words (cl_v, cl_tag: the line they
  // hold): a list is read word after word, so one line read serves eight (word by word the walker asked the
  // memory 43,000 times a picture in that scene, 12 clocks each and the engines' records waiting behind).
  logic        cl_v;
  logic [10:0] cl_tag;
  wire  [13:0] rwa = (w + roff) & 14'h3fff;
  wire  [3:0]  cn8_n = m_ltake ? cn8 + 4'd1 : cn8;
  wire  [2:0]  cra = s == S_CP2 ? cn8_n[2:0] : rwa[2:0];
  logic [31:0] cq;
  logic        rd2;                     // the word of the copy is there
  logic        cb_we;
  always_ff @(posedge clk) begin
    if (cb_we) cbuf[cn8[2:0]] <= m_rdata;
    cq <= cbuf[cra];
  end
  assign m_ldata = cq;
  assign cb_we = m_rvalid && (s == S_CP1 || s == S_RDW);
  logic        cp_full;
  wire  signed [15:0] h16 = rv[15:0];
  wire  signed [15:0] h422 = 16'sd422 - h16;     // 383 - (y - 39)
  wire  [21:0] tidx = adr[21:0] - 22'h40000 + k[21:0];   // colour RAM entry of command 4

  assign busy  = s != S_IDLE;
  assign n_seg = {1'b0, seg};
  assign n_grp = {1'b0, grp};

  // go and read list word w + o, then continue at r
  task automatic rd(input logic [13:0] o, input state_t r);
    roff <= o; ret <= r; s <= S_RD;
  endtask

  always_ff @(posedge clk) begin
    st_we <= 1'b0; j_we <= 1'b0; s_we <= 1'b0; g_we <= 1'b0;
    // a report comes in, one is collected (in S_C4, so that S_CMD after it sees the count)
    for (int e = 0; e < 2; e++)
      pend[e] <= pend[e] + {1'b0, e_done[e]} - {1'b0, s == S_C4 && ce == e[0]};
    if (rst) begin
      s <= S_IDLE; m_valid <= 1'b0; m_write <= 1'b0; m_line <= 1'b0; cp_full <= 1'b1; cl_v <= 1'b0; rd2 <= 1'b0;
      sbusy <= '0; pend <= '0; wslot <= '0; rslot <= '0;
      seg <= '0; grp <= '0;
      // A game (re)starts (the system's reset: loading, Load Game, a restart from the core menu; it lasts far
      // longer than 32 clocks): the view state as at power-up, all zero, one word a clock. MAME starts every game
      // so, and a game may rely on it: Star Wars never sets a view shift. (Until 2026-11-29 it was zero only
      // after the FPGA's configuration: Virtua Fighter's and Virtua Racing's view shift 0,-30 stayed for Star
      // Wars after Load Game, its whole 3D layer 30 lines too low - the logo, the TIE fighter in the briefing.)
      st_we <= 1'b1; st_wa <= st_wa + 5'd1; st_wd <= '0;
      spec <= 1'b0; vx1 <= '0; vx2 <= '0; vy1 <= '0; vy2 <= '0;
    end else begin
      unique case (s)
        S_IDLE: if (start) begin
          lst <= list1; odd_q <= odd; pass <= 1'b0;
          seg <= '0; gfirst <= '0; grp <= '0; efirst <= 2'b11;
          k <= 32'd1; s <= S_CP0; cl_v <= 1'b0;
          ci <= '0; ctop <= cp_full ? 14'h3FFF : list_top;
        end

        // ---------------------------------------------------------- the list's copy
        S_CP0: begin                     // (ci is at a line's first word)
          m_valid <= 1'b1; m_write <= 1'b0; m_line <= 1'b1; m_mask <= 4'b1111;
          m_addr <= lsrc + {10'd0, ci};
          cn8 <= 4'd0;
          s <= S_CP1;
        end
        S_CP1: begin
          if (m_valid && m_ready) begin m_valid <= 1'b0; m_line <= 1'b0; end
          if (m_rvalid) cn8 <= cn8 + 4'd1;        // (the word goes into cbuf: cb_we)
          if (cn8[3]) begin
            m_valid <= 1'b1; m_write <= 1'b1; m_line <= 1'b1; m_addr <= SHDW_W + {10'd0, ci};
            cn8 <= 4'd0; s <= S_CP2;
          end
        end
        S_CP2: begin                     // (the line and its copy are in one memory: the next line's read
                                         // waits there until this write is through)
          if (m_valid && m_ready) begin m_valid <= 1'b0; m_write <= 1'b0; m_line <= 1'b0; end
          if (m_ltake) cn8 <= cn8 + 4'd1;
          if (cn8[3]) begin
            ci <= ci + 14'd8;
            if (ci[13:3] == ctop[13:3]) begin cp_full <= 1'b0; s <= S_PINIT; end
            else s <= S_CP0;
          end
        end

        // a pass starts with the identity matrix and at the list's start
        S_PINIT: begin
          st_we <= 1'b1; st_wa <= k[4:0];
          st_wd <= (k == 32'd1 || k == 32'd5 || k == 32'd9) ? 32'h3f800000 : 32'd0;
          k <= k + 32'd1;
          if (k == 32'd12) begin w <= '0; s <= S_CMD; end
        end

        // ---------------------------------------------------------- the next command
        S_CMD: if (pend != '0) begin cret <= S_CMD; s <= S_C0; end
               else rd(14'd0, S_DEC);
        S_DEC: begin
          typ <= rv;
          unique case (rv)
            32'h0:  begin w <= w + 14'd1; s <= S_CMD; end
            32'h1, 32'h41: rd(14'd1, S_O1);
            32'h2:  if (!pass) begin
                      jcmd <= 2'd2; tex <= '0; padr <= {8'd0, lbase}; size <= {17'd0, w, 1'b0};
                      iret <= S_DSKIP; s <= S_ISSUE; ck <= 1'b0; cn <= 1'b0;
                    end else s <= S_DSKIP;
            32'h3:  begin gret <= S_VP; k <= '0; s <= S_GRP; end
            32'h4, 32'h5, 32'h6: s <= S_BAR;
            32'h7:  rd(14'd1, S_SPEC);
            32'h8:  begin w <= w + 14'd2; s <= S_CMD; end
            32'h9:  begin sb <= 5'd19; sn <= 5'd2;  si <= '0; rd(14'd1, S_SETN); end
            32'ha:  begin sb <= 5'd23; sn <= 5'd3;  si <= '0; rd(14'd1, S_SETN); end
            32'hb:  begin sb <= 5'd1;  sn <= 5'd12; si <= '0; rd(14'd1, S_SETN); end
            32'hc:  begin sb <= 5'd21; sn <= 5'd2;  si <= '0; rd(14'd1, S_SETN); end
            default: begin gret <= S_PEND; s <= S_GRP; end      // 0xf or unknown: the pass ends
          endcase
        end

        // ---------------------------------------------------------- command 1 / 0x41
        S_O1: begin tex  <= rv; rd(14'd2, S_O2); end
        S_O2: begin padr <= rv; rd(14'd3, S_O3); end
        S_O3: begin
          size <= rv;
          w <= w + 14'd4;
          if ((typ == 32'h41) == pass && tex != 32'hffffffff && rv < 32'h1000000) begin
            jcmd <= 2'd1; iret <= S_CHK; s <= S_ISSUE;
            ck <= 1'b0; cn <= hit && size_ok; plen <= hit_n;
          end else s <= S_CMD;
        end

        // ---------------------------------------------------------- command 2: skip its records
        S_DSKIP: begin w <= w + 14'd9; rd(14'd1, S_DSTEP); end
        S_DSTEP: if (rv[1:0] == 2'd0) begin w <= w + 14'd2; s <= S_CMD; end
                 else begin w <= w + (rv[1:0] == 2'd2 ? 14'd6 : 14'd10); rd(14'd1, S_DSTEP); end

        // ---------------------------------------------------------- command 3, after the group
        // words 4..14 of the command: xc, yc, x1, y2, x2, y1 (k counts them)
        S_VP: if (k == 32'd0) begin k <= 32'd1; rd(14'd2, S_VP); end
              else begin
                st_we <= 1'b1;
                unique case (k[2:0])
                  3'd1: begin st_wa <= 5'd13; st_wd <= {{16{h16[15]}}, h16}; end
                  3'd2: begin st_wa <= 5'd14; st_wd <= {{16{h422[15]}}, h422}; end
                  3'd3: begin st_wa <= 5'd15; st_wd <= {{16{h16[15]}}, h16};   vx1 <= h16; end
                  3'd4: begin st_wa <= 5'd18; st_wd <= {{16{h422[15]}}, h422}; vy2 <= h422; end
                  3'd5: begin st_wa <= 5'd16; st_wd <= {{16{h16[15]}}, h16};   vx2 <= h16; end
                  default: begin st_wa <= 5'd17; st_wd <= {{16{h422[15]}}, h422}; vy1 <= h422; end
                endcase
                k <= k + 32'd1;
                if (k == 32'd6) begin w <= w + 14'd8; s <= S_CMD; end
                else rd(14'd2 + k[13:0], S_VP);
              end

        // ---------------------------------------------------------- commands 4, 5, 6
        S_BAR: if (pend != '0) begin cret <= S_BAR; s <= S_C0; end
               else if (all_idle) rd(14'd1, S_M1);
        S_M1: begin adr <= rv; rd(14'd2, S_M2); end
        S_M2: begin n <= typ == 32'h4 ? rv + 32'd1 : rv; k <= '0; s <= S_M3; end
        S_M3: if (k == n) begin w <= w + 14'd3 + n[13:0]; s <= S_CMD; end
              else rd(14'd3 + k[13:0], S_M4);
        S_M4: unique case (typ[2:0])
          3'd4: begin                                         // colour RAM, 16 bits
            m_addr <= TGP_W + {3'd0, tidx[21:1]};
            m_wdata <= {rv[15:0], rv[15:0]};
            m_mask <= tidx[0] ? 4'b1100 : 4'b0011;
            k <= k + 32'd1; ret <= S_M3; s <= S_WR;
          end
          3'd5: begin                                         // polygon RAM
            m_addr <= PRAM_W + {2'd0, adr[21:0] + k[21:0]};
            m_wdata <= rv; m_mask <= 4'b1111;
            k <= k + 32'd1; ret <= S_M3; s <= S_WR;
          end
          default: begin sub <= 2'd0; dv_a <= rv[15:8]; s <= S_L0; end
        endcase
        // light parameters: a = (v >> 8) / 255, d = v / 255, s = (v >> 16) / 255, p = v >> 24
        S_L0: s <= S_L1;                                      // the ROM answers
        S_L1: begin
          m_addr <= LP_W + {(adr[19:0] + k[19:0]), 2'b00} + {22'd0, sub};
          m_wdata <= sub == 2'd3 ? {24'd0, rv[31:24]} : dv_q;
          m_mask <= 4'b1111;
          ret <= S_L2; s <= S_WR;
        end
        S_L2: begin
          sub <= sub + 2'd1;
          dv_a <= sub == 2'd0 ? rv[7:0] : rv[23:16];
          if (sub == 2'd3) begin k <= k + 32'd1; s <= S_M3; end
          else s <= S_L0;
        end

        // ---------------------------------------------------------- commands 7, 9, a, b, c
        S_SPEC: begin spec <= rv[0]; w <= w + 14'd2; s <= S_CMD; end
        S_SETN: begin
          st_we <= 1'b1; st_wa <= sb + si; st_wd <= rv;
          si <= si + 5'd1;
          if (si + 5'd1 == sn) begin w <= w + 14'd1 + {9'd0, sn}; s <= S_CMD; end
          else rd(14'd2 + {9'd0, si}, S_SETN);
        end

        // ---------------------------------------------------------- groups, passes, the end
        S_GRP: begin
          if (seg != gfirst) begin
            g_we  <= 1'b1;
            g_adr <= grp;
            g_wd  <= {pass, gfirst, {1'b0, seg - gfirst},
                      vx1 > 16'sd0 ? vx1 : 16'sd0, vx2 < 16'sd495 ? vx2 : 16'sd495,
                      vy1 > 16'sd0 ? vy1 : 16'sd0, vy2 < 16'sd383 ? vy2 : 16'sd383};
            grp   <= grp + 6'd1;
          end
          gfirst <= seg;
          s <= gret;
        end
        S_PEND: if (!pass) begin pass <= 1'b1; k <= 32'd1; s <= S_PINIT; end
                else s <= S_FIN;
        S_FIN: if (pend != '0) begin cret <= S_FIN; s <= S_C0; end
               else if (all_idle) s <= S_IDLE;

        // ---------------------------------------------------------- a job for an engine
        // the engine with a free slot, the one with less to do first
        S_ISSUE: if (pend != '0) begin cret <= S_ISSUE; s <= S_C0; end
                 else if (free0 && (!free1 || nb0 <= nb1)) begin je <= 1'b0; jw <= 5'd1; s <= S_IW; end
                 else if (free1) begin je <= 1'b1; jw <= 5'd1; s <= S_IW; end
        S_IW: begin
          j_we <= 1'b1; j_e <= je; j_adr <= {wslot[je], jw};
          unique case (jw)
            5'd26:   j_wd <= {ck ? {2'd0, plen, 6'd0} : 16'd0, 13'd0, pass, odd_q, spec};
            5'd27:   j_wd <= tex;
            5'd28:   j_wd <= padr;
            5'd29:   j_wd <= ck != cn ? {18'd0, plen, 6'd0} : size;
            5'd30:   j_wd <= efirst[je] ? {8'd0, je ? REC1_W : REC0_W} : 32'd0;
            5'd0:    j_wd <= {30'd0, jcmd};
            default: j_wd <= st_q;
          endcase
          if (jw == 5'd0) begin
            sbusy[je][wslot[je]] <= 1'b1;
            sseg[je][wslot[je]]  <= seg;
            wslot[je]  <= ~wslot[je];
            efirst[je] <= 1'b0;
            jb_adr[je]   <= padr[23:0];
            jb_size[je]  <= size == 32'd0 ? 16'hffff : size[15:0];
            jb_learn[je] <= jcmd == 2'd1 && !cn;
            seg <= seg + 10'd1;
            s <= iret;
          end else jw <= jw == 5'd30 ? 5'd0 : jw + 5'd1;
        end

        // the object's next piece, or the list's next command
        S_CHK: if (ck == cn) s <= S_CMD;
               else begin ck <= 1'b1; s <= S_ISSUE; end

        // ---------------------------------------------------------- an engine's report
        // words 28, 29 (what was left of the size), 30, 31 of the slot it finished; the RAM answers a
  // clock after the address
        S_C0: begin
          ce <= pend[0] == '0;
          j_e <= pend[0] == '0;
          j_adr <= {rslot[pend[0] == '0], 5'd28};
          s <= S_C1;
        end
        S_C1: begin j_adr <= {rslot[ce], 5'd29}; s <= S_C2; end
        S_C2: begin cstart <= j_rd[23:0]; j_adr <= {rslot[ce], 5'd30}; s <= S_C2B; end
        S_C2B: begin crem <= j_rd[15:0]; j_adr <= {rslot[ce], 5'd31}; s <= S_C3; end
        S_C3: begin ccount <= j_rd; s <= S_C4; end
        S_C4: begin
          // a whole object's length: 512 records and more are remembered (below that the
          // passing over cost more than the halves balanced, in every scene measured)
          if (jb_learn[ce] && used[15:9] != 7'd0 && !used[15]) begin
            if (lg_same != '0) begin
              for (int i = 0; i < NLONG; i++) if (lg_same[i]) lg_n[i] <= half[14:7];
            end else begin
              lg_v[lg_next] <= 1'b1; lg_adr[lg_next] <= jb_adr[ce]; lg_n[lg_next] <= half[14:7];
              lg_next <= lg_next + 1'b1;
            end
          end
          s_we  <= 1'b1;
          s_adr <= sseg[ce][rslot[ce]];
          s_wd  <= {cstart[23:3], ccount[13:0], ccount[31], j_rd};
          sbusy[ce][rslot[ce]] <= 1'b0;
          rslot[ce] <= ~rslot[ce];
          s <= cret;
        end

        // ---------------------------------------------------------- memory
        S_RD: if (cl_v && cl_tag == rwa[13:3]) begin
                rd2 <= !rd2;                                 // (the buffer answers in the second clock)
                if (rd2) begin rv <= cq; s <= ret; end
              end else begin
                rd2 <= 1'b0;
                m_valid <= 1'b1; m_write <= 1'b0; m_line <= 1'b1; m_mask <= 4'b1111;
                m_addr <= lbase + {10'd0, rwa};
                cn8 <= 4'd0; cl_v <= 1'b0;
                s <= S_RDW;
              end
        S_RDW: begin
          if (m_valid && m_ready) begin m_valid <= 1'b0; m_line <= 1'b0; end
          if (m_rvalid) cn8 <= cn8 + 4'd1;        // (cb_we)
          if (cn8[3]) begin cl_v <= 1'b1; cl_tag <= rwa[13:3]; s <= S_RD; end
        end
        S_WR: if (!m_valid) begin m_valid <= 1'b1; m_write <= 1'b1; end
              else if (m_ready) begin m_valid <= 1'b0; m_write <= 1'b0; s <= ret; end
        default: s <= S_IDLE;
      endcase
    end
  end

`ifndef ALTERA_RESERVED_QIS
  // the view state is not written while a job is being issued (st is read a clock ahead there)
  always @(posedge clk) if (st_we && (s == S_ISSUE || s == S_IW)) begin
    $display("g3d_walker: the view state is written while a job is issued"); $stop;
  end
`endif

endmodule
