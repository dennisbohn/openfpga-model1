// SPDX-License-Identifier: GPL-3.0-or-later
//
// g3d_top: the 3D layer (docs/stage4.md): stage A (g3d_geo: list walker, two geometry
// engines), B and C (g3d_sortedge: the sort, then the edge walk, on one small engine) one after
// the other on a list, D (g3d_rowfill) showing the last picture they finished.
//
// ONE PICTURE A LIST (2026-11-21): MAME renders the selected list at every `vb` (the end of the
// vertical blanking), also an unchanged one a second time, with the palette and the blink
// parity of that moment. The hardware draws a list once; so does this: at a vb where the list
// is new (another one is selected, or the V60 wrote into the one drawn last, or the 3D layer was
// switched on or off), stage A starts on it - the list and its palette are final then (Star Wars
// writes the next list's palette while this one is still being made: stage A works with the
// palette as it was at its start, g3d_geo's copy). Blinking colours change from one picture to the
// next. D takes a picture at the DUE-th start of a vertical blanking (`vd`) after its vb, a fixed
// delay (3: one frame more than before); one that is not finished then is shown at the first vd
// after it is (`missed`). When the 3D layer is off the chain builds an empty picture, so that the
// layer goes dark with the same delay.
//
// AFTER A LATE PICTURE (2026-12-01): the pictures that follow are shown a vd later as well (`slow`), also
// those that would have been in time, until SLOW_END pictures in a row were finished a whole vd before
// they were shown. A scene whose pictures need about the time they have (Star Wars' jump to light speed:
// 104 % on average, 114 % at most) otherwise shows them in turns on time and a vd late - for one, two or
// three vds each, where every picture should stay as long as the one before. `missed` then means late
// for the later vd.
//
// Two span areas: D shows one, the other takes the next picture; only C, which writes a span area
// and the row table, waits until D has taken the waiting picture and left the area it builds into.
// Stage A and the pair B, C are two steps of a pipeline: as soon as A has handed a picture to B
// and C it may start on the next list (the walker's tables and the record areas exist twice for
// that: sets `wa` and `bc_set`).
//
// The memory ports are the blocks' own; an arbiter outside puts them on the memories.
module g3d_top #(
    parameter logic [25:0] REC_BASE   = 26'h2E80000,
    parameter logic [25:0] WORK0_BASE = 26'h2F00000,
    parameter logic [25:0] WORK1_BASE = 26'h2F20000,   // (128 KB each)
    parameter logic [25:0] SPAN0_BASE = 26'h1000000,   // 1 MB each (g3d_mem's SPN_LO: on PSRAM 1; with p0_free the
                                                       // blocks with an even number on PSRAM 0)
    parameter logic [25:0] SPAN1_BASE = 26'h1100000,
    parameter logic [25:0] ORDER_BASE = 26'h2FA0000,
    parameter              SE_UCODE = "g3d_sortedge_ucode.mem",
    parameter int          DUE = 3,       // the vd after its vb at which a picture is shown
    parameter int          SLOW_END = 16  // pictures in time in a row that end the later showing (up to 16)
) (
    input  logic        clk,
    input  logic        rst,

    // from the system
    input  logic        vb,         // the vertical blanking ends: MAME renders now
    input  logic        vd,         // the vertical blanking begins: D may take a new picture
    input  logic        flip,       // the selected list changed (list1 is the new one)
    input  logic        lw0,        // the V60 wrote into display list 0
    input  logic        lw1,        // ... into display list 1
    input  logic        list1,      // the list selected (680000 as set_current_render_list has it)
    input  logic [13:0] list_top,   // the highest word of a list the V60 has written since the reset
    input  logic        enabled,    // 3D on
    input  logic        odd,        // MAME's frame number is odd
    input  logic        auto_flip,  // the lists change by themselves every second vd (680000 bit 2)
    input  logic        p0_free,    // PSRAM 0's last 4 MB are free: half the span lists, the sort's areas there
    input  logic        pal_we,
    input  logic [1:0]  pal_be,
    input  logic [12:0] pal_idx,
    input  logic [15:0] pal_wd,

    // the display: a row about to be shown, a dot of it ({hit, half, colour15} a clock later)
    input  logic        ln_go,
    input  logic [8:0]  ln_row,
    input  logic [8:0]  rd_x,
    output logic [17:0] rd_q,             // {above (the 0x41 pass), hit, half, colour15}
    output logic        late,       // a row was not finished in time
    output logic        d_urgent,   // D is close behind the display (g3d_mem: the chain waits)
    output logic        overflow,   // C ran out of span blocks
    output logic        busy,
    output logic [15:0] pictures,   // pictures finished, for a status display
    output logic        restart_a,  // stage A is reset to start over (g3d_mem's drop, clients 0-2)
    output logic        restart_bc, // ... B and C (client 3)
    output logic [1:0]  e_hi,       // an engine's job goes to the second set of record areas
    output logic        m_hi,       // ... B and C's (g3d_mem's c_hi)
    output logic        a_hi,       // ... the walker port's (g3d_colour's record writes go through it)
    // for a status display: the clocks a picture's A, B and C worked (waiting for D left out),
    // with work_valid when it is finished; missed a pulse when a picture was not finished at its
    // vd; taken a pulse when D takes a new picture
    output logic [23:0] work_clocks,
    output logic [23:0] budget_clocks,  // with work_valid: the clocks from its start to the vd it is due at
    output logic        work_valid,
    output logic        missed,
    output logic        taken,
    output logic        vb_restart,   // a pulse: an early picture was dropped at its vb and made again
    output logic        spec_go,      // a pulse: a speculative start
    // the sequencer's state for the Pocket's diagnostic strip: {qb 4, qa 3, loc 2, pend, early,
    // spec, recolouring, recolourings started (2 bits)}
    output logic [14:0] dbg,

    // stage A's memory ports: the walker's, the engines'
    output logic        a_valid,
    input  logic        a_ready,
    output logic        a_write,
    output logic        a_line,
    output logic [31:0] a_ldata,
    input  logic        a_ltake,
    output logic [23:0] a_addr,
    output logic        a_p1,             // stage A's job is the colour unit's: PSRAM 1 (g3d_mem's w_p1) ...
    output logic [23:0] a_wadr,           // ... else the walker's, with this address
    output logic [31:0] a_wdata,
    output logic [3:0]  a_mask,
    input  logic        a_rvalid,
    input  logic [31:0] a_rdata,
    output logic [1:0]        e_valid,
    input  logic [1:0]        e_ready,
    output logic [1:0]        e_write,
    output logic [1:0]        e_line,
    output logic [1:0][23:0]  e_addr,
    output logic [1:0][31:0]  e_ldata,
    input  logic [1:0]        e_ltake,
    input  logic [1:0]        e_rvalid,
    input  logic [1:0][31:0]  e_rdata,

    // the memory ports of B and C (0) and of D (1: span blocks with an even number, 2: with an odd one)
    output logic [2:0]        m_valid,
    input  logic [2:0]        m_ready,
    output logic [2:0]        m_write,
    output logic [2:0]        m_line,
    output logic [1:0]        m_p0,       // B and C's / D's port 1 job is for PSRAM 0 (g3d_mem's s_p0)
    output logic [31:0]       m_ldata,    // B and C's line write: a span block's words ...
    input  logic              m_ltake,    // ... as the memory takes them
    output logic [2:0][25:2]  m_addr,
    output logic [2:0][31:0]  m_wdata,
    output logic [1:0][5:0]   m_len,      // D's reads: words (8 to 32; g3d_mem's r_len)
    input  logic [2:0]        m_rvalid,
    input  logic [2:0][31:0]  m_rdata
);

  // ------------------------------------------------------------------ the blocks
  logic        a_start, a_busy, b_start, b_done, c_start, c_done, se_busy;
  logic        s_we, g_we;
  logic [9:0]  s_adr, b_st_addr;
  logic [67:0] s_wd, b_st_data;
  logic [5:0]  g_adr, b_gt_addr;
  logic [85:0] g_wd, b_gt_data;
  logic [10:0] n_seg;
  logic [6:0]  n_grp, ngrp_q;
  logic [10:0] rt_addr;
  logic [17:0] rt_data;
  logic        build_pic, show_pic, have_pic, d_go, list_q;
  logic        wa;                      // the set (tables, record areas) stage A writes
  logic        bc_set;                  // ... the one B and C work on

  // nothing starts over any more (g3d_mem's drop)
  assign restart_a  = 1'b0;
  assign restart_bc = 1'b0;
  logic        par;                     // the blink parity of the picture in stage A
  g3d_geo #(.REC0_W(REC_BASE[25:2]), .REC1_W(REC_BASE[25:2] + 24'h10000)) geo (
    .clk, .rst, .start(a_start), .list1(list_q), .list_top, .odd(par), .busy(a_busy),
    .pal_we, .pal_be, .pal_idx, .pal_wd,
    .m_valid(a_valid), .m_ready(a_ready), .m_write(a_write), .m_line(a_line), .m_ldata(a_ldata), .m_ltake(a_ltake), .m_addr(a_addr), .m_p1(a_p1), .m_wadr(a_wadr), .m_wdata(a_wdata),
    .m_mask(a_mask), .m_rvalid(a_rvalid), .m_rdata(a_rdata),
    .e_valid, .e_ready, .e_write, .e_line, .e_addr, .e_ldata, .e_ltake, .e_rvalid, .e_rdata,
    .s_we, .s_adr, .s_wd, .g_we, .g_adr, .g_wd, .n_seg, .n_grp
  );

  // The walker's tables, read by B and C (one clock, every clock), two sets: 512 objects and
  // direct lists and 32 groups a picture (Virtua Racing has at most 160 and 2; Star Wars' text
  // crawl 435 objects, which broke the 256 of before: the first ones were overwritten).
  logic [67:0] segt [0:1023];
  logic [85:0] grpt [0:63];
  always_ff @(posedge clk) begin
    if (s_we) segt[{wa, s_adr[8:0]}] <= s_wd;
    if (g_we) grpt[{wa, g_adr[4:0]}] <= g_wd;
    b_st_data <= segt[{bc_set, b_st_addr[8:0]}];
    b_gt_data <= grpt[{bc_set, b_gt_addr[4:0]}];
  end

  // The record areas (the engines write them, B and C read them) exist twice as well: the
  // second set lies 2 MB up in the work memory, which the arbiter does on these flags.
  wire [23:0] rec_lo = REC_BASE[25:2];
  function automatic logic in_rec(input logic [23:0] a);
    in_rec = a >= rec_lo && a < rec_lo + 24'h20000;
  endfunction
  assign e_hi[0] = wa && in_rec(e_addr[0]);
  assign e_hi[1] = wa && in_rec(e_addr[1]);
  assign m_hi    = bc_set && in_rec(m_addr[0]);
  assign a_hi    = wa && in_rec(a_addr);

  g3d_sortedge #(.REC_BASE(REC_BASE), .WORK0_BASE(WORK0_BASE), .WORK1_BASE(WORK1_BASE),
                 .SPAN0_BASE(SPAN0_BASE), .SPAN1_BASE(SPAN1_BASE), .ORDER_BASE(ORDER_BASE),
                 .UCODE(SE_UCODE)) sortedge (
    .clk, .rst, .p0_free, .start_sort(b_start), .start_edge(c_start), .pic(build_pic), .n_groups(ngrp_q),
    .busy(se_busy), .done_sort(b_done), .done_edge(c_done), .overflow,
    .gt_addr(b_gt_addr), .gt_data(b_gt_data), .st_addr(b_st_addr), .st_data(b_st_data),
    .rt_addr, .rt_data,
    .m_valid(m_valid[0]), .m_ready(m_ready[0]), .m_write(m_write[0]), .m_line(m_line[0]), .m_p0(m_p0[0]), .m_ldata, .m_ltake,
    .m_addr(m_addr[0]), .m_wdata(m_wdata[0]), .m_rvalid(m_rvalid[0]), .m_rdata(m_rdata[0])
  );

  logic [17:0] d_q;
  logic        d_pic, d_filling;
  g3d_rowfill #(.SPAN0_BASE(SPAN0_BASE), .SPAN1_BASE(SPAN1_BASE)) fill (
    .clk, .rst, .p0_free, .pic(show_pic), .frame_go(d_go), .ln_go, .ln_row, .rd_x, .rd_q(d_q), .late,
    .cur_pic(d_pic), .filling(d_filling), .urgent(d_urgent),
    .rt_addr, .rt_data,
    .m_valid(m_valid[2:1]), .m_ready(m_ready[2:1]), .m_p0(m_p0[1]),
    .m_addr(m_addr[2:1]), .m_len, .m_rvalid(m_rvalid[2:1]), .m_rdata(m_rdata[2:1])
  );
  assign m_write[2:1] = 2'b00;                // D reads span blocks in bursts
  assign m_line[2:1]  = 2'b11;
  assign m_wdata[2:1] = '0;
  logic have_q;
  always_ff @(posedge clk) have_q <= have_pic;
  assign rd_q = have_q ? d_q : 18'd0;

  // ------------------------------------------------------------------ the sequence
  // Two machines: qa runs stage A on a list and hands the picture over to qb (B, C) as soon
  // as that is free; then stage A may take the next list while B and C still work. The codes
  // of the states are those of before (rtl/m1/m1_log.sv and tools/m1_log.py read them).
  typedef enum logic [2:0] {A_IDLE, A_RUN, A_WAIT, A_HAND} qa_t;
  typedef enum logic [3:0] {B_IDLE, B_SORT, B_CW, B_C0, B_EDGE, B_FIN} qb_t;
  qa_t         qa;
  qb_t         qb;
  logic        en_q;                    // the 3D layer was on at the last start
  logic        lw_q;                    // the V60 wrote into the list started last since its start
  logic        req;                     // a vb found a new list: start when stage A is free
  logic [2:0]  r_age, a_age, c_age, p_age;  // vds since the vb of the request / of the pictures
                                        // in A, in B and C, waiting for D (up to 7)
  logic        slow;                    // pictures are shown a vd later (a picture was late)
  logic [3:0]  good;                    // pictures in a row since then that were finished a vd early
  logic        p_waited;                // the waiting picture was there at the vd before
  wire  [2:0]  dl = slow ? 3'(DUE) : 3'(DUE - 1);   // the age at which a picture is shown
  logic        pend;                    // a finished picture waits for D (in ~show_pic)
  logic        a_empty;                 // the picture in stage A is an empty one (3D off)
  logic [23:0] r_cnt, a_cnt, c_cnt;     // the pictures' clocks since their vb (waiting included)
  logic [23:0] vbc, vb_len, vb_vd;      // clocks since the vb; from vb to vb; from a vb to the next vd
  logic        vd_seen;
  wire         fresh = enabled ? (!en_q || list1 != list_q || lw_q) : en_q;
  // the clocks from a vb to the DUE-th vd after it
  wire  [23:0] due = vb_vd + 24'(DUE - 1) * vb_len;
  assign busy = qa != A_IDLE || qb != B_IDLE || req;
  // D still fills rows of the picture before (it was late at the vd): its span area, the one a
  // new picture would be built in, is not free yet
  wire         d_old = d_filling && d_pic != show_pic;
  assign dbg = {qb, qa, 2'd0, pend, 5'd0};
  assign pictures = '0;
  assign vb_restart = 1'b0;
  assign spec_go = 1'b0;
  function automatic logic [2:0] older(input logic [2:0] a);
    older = a == 3'd7 ? a : a + 3'd1;
  endfunction

  always_ff @(posedge clk) begin
    a_start <= 1'b0; b_start <= 1'b0; c_start <= 1'b0; d_go <= 1'b0;
    work_valid <= 1'b0; missed <= 1'b0; taken <= 1'b0;
    if (r_cnt != 24'hFFFFFF) r_cnt <= r_cnt + 24'd1;
    if (a_cnt != 24'hFFFFFF) a_cnt <= a_cnt + 24'd1;
    if (c_cnt != 24'hFFFFFF) c_cnt <= c_cnt + 24'd1;
    if (vbc != 24'hFFFFFF) vbc <= vbc + 24'd1;
    if (vd && !vd_seen) begin vb_vd <= vbc; vd_seen <= 1'b1; end
    if (vb) begin vb_len <= vbc; vbc <= '0; vd_seen <= 1'b0; end
    if (rst) begin
      qa <= A_IDLE; qb <= B_IDLE; have_pic <= 1'b0; show_pic <= 1'b0; pend <= 1'b0; req <= 1'b0;
      wa <= 1'b0; bc_set <= 1'b0; a_empty <= 1'b0; en_q <= 1'b0; lw_q <= 1'b0; list_q <= 1'b0;
      par <= 1'b0; slow <= 1'b0; good <= '0; p_waited <= 1'b0;
    end else begin
      if (list_q ? lw1 : lw0) lw_q <= 1'b1;
      // a new list at a vb: a request, which stage A takes when it is free (a later vb while it
      // waits changes nothing: stage A takes the list selected when it starts)
      if (vb && fresh && !req) begin req <= 1'b1; r_age <= 3'd0; r_cnt <= '0; end

      // D: a waiting picture at the DUE-th vd after its vb (or the first one after that, when it
      // was late), otherwise the one it shows; nothing before the first picture
      if (vd) begin
        if (req) r_age <= older(r_age);
        if (qa != A_IDLE) a_age <= older(a_age);
        if (qb != B_IDLE) c_age <= older(c_age);
        if (pend) p_age <= older(p_age);
        if (pend && p_age >= dl) begin
          show_pic <= ~show_pic; pend <= 1'b0; have_pic <= 1'b1; d_go <= 1'b1; taken <= 1'b1;
          // shown later: back to the vd it is due at after SLOW_END pictures that could have made it
          if (!p_waited) good <= '0;
          else if (good == 4'(SLOW_END - 1)) slow <= 1'b0;
          else good <= good + 4'd1;
        end else begin
          d_go <= have_pic;
          if (pend) p_waited <= 1'b1;
        end
        // a picture that is due now and not finished: it is late, and the next ones are shown a vd later
        if ((req && r_age == dl) || (qa != A_IDLE && a_age == dl) || (qb != B_IDLE && c_age == dl)) begin
          missed <= 1'b1; slow <= 1'b1; good <= '0;
        end
      end

      // ---- stage A
      unique case (qa)
        A_IDLE: if (req && !vd) begin
          req     <= 1'b0;
          list_q  <= list1;
          lw_q    <= 1'b0;
          en_q    <= enabled;
          a_empty <= !enabled;
          a_age   <= r_age;
          a_cnt   <= r_cnt;
          par     <= !par;
          if (enabled) begin a_start <= 1'b1; qa <= A_RUN; end
          else qa <= A_HAND;
        end
        A_RUN:  qa <= A_WAIT;               // the walker shows busy from the next clock
        A_WAIT: if (!a_busy) qa <= A_HAND;
        // to B and C when they are free (not in a clock of vd, which ages the pictures)
        A_HAND: if (qb == B_IDLE && !vd) begin
          ngrp_q  <= a_empty ? 7'd0 : n_grp;
          bc_set  <= wa;
          wa      <= ~wa;
          c_age   <= a_age;
          c_cnt   <= a_cnt;
          b_start <= 1'b1;
          qb      <= B_SORT;
          qa      <= A_IDLE;
        end
        default: qa <= A_IDLE;
      endcase

      // ---- B and C
      unique case (qb)
        B_SORT: if (b_done) qb <= B_CW;
        // C waits until D has taken the waiting picture and left the area it builds into
        B_CW:   if (!pend && !d_old) begin build_pic <= ~show_pic; qb <= B_C0; end
        B_C0:   begin c_start <= 1'b1; qb <= B_EDGE; end
        B_EDGE: if (c_done) qb <= B_FIN;
        // the picture waits for D (not in a clock of vd)
        B_FIN:  if (!vd) begin
          pend <= 1'b1; p_age <= c_age; p_waited <= 1'b0;
          work_clocks <= c_cnt; budget_clocks <= due; work_valid <= 1'b1;
          qb <= B_IDLE;
        end
        // (B_IDLE: nothing - stage A's hand-over above sets qb in the same clock)
        default: ;
      endcase
    end
  end

endmodule
