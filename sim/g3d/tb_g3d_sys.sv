// Testbench of the 3D layer with its memories (rtl/g3d/g3d_top.sv, rtl/g3d/g3d_mem.sv): the
// chain on one frame of MAME (sim/g3d/gen_chain.py) with the polygon ROM in PSRAM 0 and the
// work area in PSRAM 1 (rtl/psram/psram_burst.sv against sim/psram's chip model on the
// board model), everything else in an SDRAM that does one job at a time (+sd=N clocks a read,
// default 6; a write is taken at once). The clock is the Pocket's 74.25 MHz, because the chip
// model checks its times in nanoseconds.
// Out: build/sim/g3d_sys/picture.txt for gen_chain.py --check, and the chain's clocks.
`timescale 1ns/1ps
module tb_g3d_sys;
  localparam real TCLK = 13.468;
  logic clk = 1'b0, rst = 1'b1;
  always #(TCLK / 2.0) clk = !clk;

  logic        vd = 1'b0, vb = 1'b0, list1 = 1'b0, enabled = 1'b0, odd = 1'b0;
  logic        flip = 1'b0, lw = 1'b0, chain_restart, chain_restart_bc, m_hi, a_hi;
  logic        lwt0 = 1'b0, lwt1 = 1'b0, af = 1'b0;     // +timeline: the V60's list writes, the auto flip
  logic [1:0]  e_hi;
  logic        pal_we = 1'b0;
  logic [12:0] pal_idx = '0;
  logic [15:0] pal_wd = '0;
  logic        ln_go = 1'b0;
  logic [8:0]  ln_row = '0, rd_x = '0;
  logic [17:0] rd_q;
  logic        late, overflow, busy, d_urgent;
  logic [15:0] pictures;
  // the chain's ports
  logic        a_valid, a_ready, a_write, a_rvalid, a_line, a_ltake;
  logic [31:0] a_ldata;
  logic [23:0] a_addr, a_wadr;
  logic        a_p1;
  logic [31:0] a_wdata, a_rdata;
  logic [3:0]  a_mask;
  logic [1:0]        e_valid, e_ready, e_write, e_line, e_rvalid, e_ltake;
  logic [1:0][23:0]  e_addr;
  logic [1:0][31:0]  e_ldata, e_rdata;
  logic [2:0]        m_valid, m_ready, m_write, m_line, m_rvalid;
  logic [1:0]        m_p0;
  logic              m_ltake;
  logic [31:0]       m_ldata;
  logic [2:0][25:2]  m_addr;
  logic [2:0][31:0]  m_wdata, m_rdata;
  logic [1:0][5:0]   m_len;

  // +p0free: the game's configuration bit 5 (Star Wars: the 3D layer uses PSRAM 0's last 4 MB; tools/sim_g3d_sys.sh
  // gives it by the game's description)
  bit p0free;
  initial p0free = $test$plusargs("p0free");
  g3d_top #(.SE_UCODE("rtl/g3d/g3d_sortedge_ucode.mem")) dut (
    .clk, .rst, .p0_free(p0free), .vb, .vd, .flip, .lw0(lw || lwt0), .lw1(lw || lwt1), .list1, .list_top(tb_top), .enabled, .odd, .auto_flip(af), .pal_we, .pal_be(2'b11), .pal_idx, .pal_wd,
    .ln_go, .ln_row, .rd_x, .rd_q, .late, .d_urgent, .overflow, .busy, .pictures, .restart_a(chain_restart), .restart_bc(chain_restart_bc), .e_hi(e_hi), .m_hi(m_hi), .a_hi(a_hi),
    .a_valid, .a_ready, .a_write, .a_line, .a_ldata, .a_ltake, .a_addr, .a_p1, .a_wadr, .a_wdata, .a_mask, .a_rvalid, .a_rdata,
    .e_valid, .e_ready, .e_write, .e_line, .e_addr, .e_ldata, .e_ltake, .e_rvalid, .e_rdata,
    .m_valid, .m_ready, .m_write, .m_line, .m_p0, .m_ldata, .m_ltake, .m_addr, .m_wdata, .m_len, .m_rvalid, .m_rdata
  );

  // the arbiter: clients 0 walker, 1 and 2 engines, 3 sort and edge walk, 4 and 5 row fill
  logic        s_valid, s_ready, s_write, s_rvalid = 1'b0;
  logic [25:2] s_addr;
  logic [31:0] s_wdata, s_rdata = '0;
  logic [3:0]  s_mask;
  logic [1:0]        p_valid, p_ready, p_write, p_take, p_rvalid;
  logic [1:0][21:0]  p_addr;
  logic [1:0][6:0]   p_len;
  logic [1:0][3:0]   p_bskip;
  logic [1:0][31:0]  p_wdata, p_rdata;
  logic [5:0]        c_rvalid, c_ready;
  logic [5:0][31:0]  c_rdata;

  g3d_mem arb (
    .clk, .rst, .p0_free(p0free), .drop({1'b0, chain_restart_bc, {3{chain_restart}}}), .d_urgent, .c_hi({1'b0, m_hi, e_hi, a_hi}),
    .c_valid({m_valid[2], m_valid[1], m_valid[0], e_valid[1], e_valid[0], a_valid}),
    .c_ready,
    .c_write({m_write[2], m_write[1], m_write[0], e_write[1], e_write[0], a_write}),
    .c_line({m_line[2], m_line[1], m_line[0], e_line[1], e_line[0], a_line}), .l_data({m_ldata, e_ldata[1], e_ldata[0], a_ldata}), .l_take({m_ltake, e_ltake[1], e_ltake[0], a_ltake}), .s_p0(m_p0),
    .c_addr({m_addr[2], m_addr[1], m_addr[0], e_addr[1], e_addr[0], a_addr}),
    .c_wdata({m_wdata[2], m_wdata[1], m_wdata[0], 32'd0, 32'd0, a_wdata}), .r_len(m_len),
    .w_mask(a_mask), .w_p1(a_p1), .w_adr(a_wadr), .c_rvalid, .c_rdata,
    .s_valid, .s_ready, .s_write, .s_addr, .s_wdata, .s_mask, .s_rvalid, .s_rdata,
    .p_valid, .p_ready, .p_write, .p_addr, .p_len, .p_bskip, .p_take, .p_wdata, .p_rvalid, .p_rdata,
    .mw_valid(1'b0), .mw_addr(24'd0), .mw_data(32'd0), .mw_mask(4'd0), .mw_afull()
  );
  assign {m_ready[2], m_ready[1], m_ready[0], e_ready[1], e_ready[0], a_ready} = c_ready;
  assign {m_rvalid[2], m_rvalid[1], m_rvalid[0], e_rvalid[1], e_rvalid[0], a_rvalid} = c_rvalid;
  assign a_rdata = c_rdata[0];
  assign e_rdata[0] = c_rdata[1];
  assign e_rdata[1] = c_rdata[2];
  assign m_rdata[0] = c_rdata[3];
  assign m_rdata[1] = c_rdata[4];
  assign m_rdata[2] = c_rdata[5];

  // the two PSRAMs
  logic [1:0] init_done;
  for (genvar k = 0; k < 2; k++) begin : ps
    logic        ck_en, dq_oe, adv_n, cre, ce0_n, ce1_n, oe_n, we_n, ub_n, lb_n;
    logic [21:16] a;
    logic [15:0] dq_out, dq_h, dq_l;
    psram_burst ctl (
      .clk, .rst, .park(1'b0), .init_done(init_done[k]), .parked(), .cap(3'd1), .wr_adj(2'd0),
      .req_valid(p_valid[k]), .req_ready(p_ready[k]), .req_write(p_write[k]), .req_addr(p_addr[k]),
      .req_len(p_len[k]), .req_bskip(p_bskip[k]), .wd_take(p_take[k]), .wdata(p_wdata[k]), .rd_valid(p_rvalid[k]),
      .rd_data(p_rdata[k]),
      .ck_en, .cram_a(a), .cram_dq_out(dq_out), .cram_dq_oe(dq_oe), .cram_dq_h(dq_h), .cram_dq_l(dq_l),
      .cram_adv_n(adv_n), .cram_cre(cre), .cram_ce0_n(ce0_n), .cram_ce1_n(ce1_n), .cram_oe_n(oe_n),
      .cram_we_n(we_n), .cram_ub_n(ub_n), .cram_lb_n(lb_n)
    );
    psram_board #(.ID(k)) board (
      .clk, .ck_en, .a, .dq_out, .dq_oe, .adv_n, .cre, .ce0_n, .ce1_n, .oe_n, .we_n, .ub_n, .lb_n,
      .dq_h, .dq_l
    );
  end

  // the SDRAM: one job at a time, a read answering sd clocks after it was taken, a write taken at
  // once. +bg=N: another master with priority over the 3D layer (the V60 on the Pocket, m1_sys's
  // arbiter: video, TGP, sound, CPU, I/O board, then the 3D layer) wants a read of sd clocks every
  // N clocks on average (randomly spread); its reads are queued and served before the 3D layer's
  logic [31:0] mem [0:16777215];
  int  sd = 6, scnt = 0, bg = 0, bg_q = 0;
  longint bg_jobs = 0, s3_jobs = 0, s3_wait = 0;
  bit  sbusy = 1'b0, sbg = 1'b0;
  logic bg_take = 1'b0;              // a background job is taken (the recorder's "V60 jobs")
  logic [25:2] sa;
  // the 3D layer's SDRAM jobs by area (word addresses): lists 180000-187FFF, the walker's copy 188000-18FFFF,
  // the colour table 244000-246FFF, the polygon RAM C00000-FEFFFF, the rest
  int sa_list = 0, sa_copy = 0, sa_xlat = 0, sa_pram = 0, sa_rest = 0, sa_w = 0;
  always @(posedge clk) if (s_valid && s_ready) begin
    if (s_write) sa_w <= sa_w + 1;
    if (s_addr >= 24'h180000 && s_addr < 24'h188000) sa_list <= sa_list + 1;
    else if (s_addr >= 24'h188000 && s_addr < 24'h190000) sa_copy <= sa_copy + 1;
    else if (s_addr >= 24'h244000 && s_addr < 24'h247000) sa_xlat <= sa_xlat + 1;
    else if (s_addr >= 24'hC00000 && s_addr < 24'hFF0000) sa_pram <= sa_pram + 1;
    else sa_rest <= sa_rest + 1;
  end
  assign s_ready = !sbusy && bg_q == 0;
  always_ff @(posedge clk) begin
    int add;
    add = (bg != 0 && $urandom_range(bg - 1) == 0) ? 1 : 0;
    s_rvalid <= 1'b0;
    bg_take <= 1'b0;
    if (s_valid && !s_ready) s3_wait <= s3_wait + 1;
    if (s_valid && s_ready) begin
      s3_jobs <= s3_jobs + 1;
      if (s_write) begin
        for (int i = 0; i < 4; i++) if (s_mask[i]) mem[s_addr][8*i +: 8] <= s_wdata[8*i +: 8];
      end else begin sbusy <= 1'b1; sbg <= 1'b0; sa <= s_addr; scnt <= sd; end
      bg_q <= bg_q + add;
    end else if (!sbusy && bg_q != 0) begin
      sbusy <= 1'b1; sbg <= 1'b1; scnt <= sd; bg_jobs <= bg_jobs + 1; bg_take <= 1'b1;
      bg_q <= bg_q - 1 + add;
    end else bg_q <= bg_q + add;
    if (sbusy) begin
      scnt <= scnt - 1;
      if (scnt <= 1) begin sbusy <= 1'b0; if (!sbg) begin s_rvalid <= 1'b1; s_rdata <= mem[sa]; end end
    end
  end

  // the recorder of the Pocket (rtl/m1/m1_log.sv) on the same signals, its ring in logmem (always
  // ready); written to build/sim/g3d_sys/log.bin at the end of a +timeline run (tools/m1_log.py)
  logic [31:0] logmem [0:262143];
  logic        lg_valid;
  logic [25:2] lg_addr;
  logic [31:0] lg_wdata;
  initial for (int i = 0; i < 262144; i++) logmem[i] = 32'd0;
  m1_log logger (
    .clk, .rst, .vd, .vb, .flip, .list1, .odd, .auto_flip(af), .enabled,
    .lw0(lw || lwt0), .lw1(lw || lwt1),
    .pal_w(pal_we && (pal_idx == 13'd0 || pal_idx[12:10] == 3'b100)),
    .qa(dut.dbg[10:8]), .qb(dut.dbg[14:11]), .spec(dut.dbg[3]),
    .work_valid(dut.work_valid), .work_clocks(dut.work_clocks), .budget_clocks(dut.budget_clocks),
    .taken(dut.taken), .missed(dut.missed), .vb_restart(dut.vb_restart), .late_row(late),
    .sd_busy(sbusy), .w3d(s_valid), .t3d(s_valid && s_ready), .tcpu(bg_take), .tvid(1'b0), .tsnd(1'b0),
    .ttgp(1'b0), .tiob(1'b0), .p0_wait(p_valid[0] && !p_ready[0]), .p1_wait(p_valid[1] && !p_ready[1]),
    .m_valid(lg_valid), .m_addr(lg_addr), .m_wdata(lg_wdata), .m_ready(1'b1)
  );
  always @(posedge clk) if (lg_valid) logmem[lg_addr - 24'hBC0000] <= lg_wdata;

  logic [15:0] pal [0:8191];
  logic [15:0] palf [0:8191];
  // +timeline: the chain in the game's own rhythm, as on the Pocket (rtl/m1/m1_sys.sv): lines of 3160
  // clocks, 408 a frame, vb at the start of line 0, vd at line 384, D reading rows 0..383 (ln_go); at
  // every vd the frame parity turns and, every second vd (auto flip, SWA), the shown list; the V60
  // writes the back list in the frame before its flip (+lwn writes, lines +lwa..+lwb) and +paln
  // palette entries at line +pal of the frame after a flip: +palhit=1 entries the last picture has
  // used (worst case), 0 entries it has not. +frames=N frames. One line per vd (as tb_m1sys +evlog).
  bit          tl = 1'b0, tl_run = 1'b0;
  int          tl_frames = 24, tl_lwa = 347, tl_lwb = 375, tl_lwn = 672, tl_pal = 347, tl_paln = 45, tl_palhit = 1;
  // the list's writes in up to two bursts, each in the frame of a given parity (odd before the vd
  // turns it): burst 1 lines lwa..lwb (lwodd), burst 2 from line lw2v for lw2lines lines (lw2odd), and
  // the palette's at line pal (palodd). Defaults: Star Wars' first stage (build/mamerun_swa/
  // writes_play.txt). +pattern=corridor: the Super Star Destroyer's corridor (tools/mame/swa_corridor.lua):
  // 188 writes at MAME lines 385-423, 1,500 at lines 0-50 of the next frame, the palette at line 385
  // of that frame, before the flip (MAME line L = our line (384 + 0.962 L) mod 408)
  int          tl_lwodd = 1, tl_lw2v = 384, tl_lw2lines = 48, tl_lw2n = 0, tl_lw2odd = 0, tl_palodd = 0;
  int          tl_lw2_left = 0, tl_lw2_gap = 0, tl_lw2_cnt = 0;
  int          tl_lwfix = 0;                 // +lwfix=1: a burst keeps writing the list it began with, also after a flip
  logic        tl_lw2_l1 = 1'b0;
  int          rowgap;
  int          tl_h = 0, tl_v = 0, tl_f = 0, tl_flips = 0, tl_late = 0, tl_took = 0, tl_maxp = 0, tl_npic = 0;
  int          tl_vds = 0, tl_last_vd = 0;
  int          tl_stay [0:5] = '{0, 0, 0, 0, 0, 0};
  longint      tl_sump = 0, ev_t = 0, ev_all = 1;
  int          ev_sp = 0, ev_rc = 0, ev_vbr = 0, ev_ar = 0, ev_mis = 0, ev_tak = 0, ev_l0 = 0, ev_l1 = 0, ev_pn = 0;
  string       ev_pics = "";
  logic        ev_ar_d = 1'b0, tl_flip_next = 1'b0;
  int          tl_lw_left = 0, tl_lw_gap = 0, tl_lw_cnt = 0, tl_pal_left = 0, tl_pal_i = 0, tl_pal_gap = 0;
  always @(posedge clk) if (tl_run) begin
    vb <= 1'b0; vd <= 1'b0; ln_go <= 1'b0; flip <= 1'b0; lwt0 <= 1'b0; lwt1 <= 1'b0; pal_we <= 1'b0;
    ev_t <= ev_t + 1; ev_all <= ev_all + 1;
    // the dot and line counters
    tl_h <= tl_h == 3159 ? 0 : tl_h + 1;
    if (tl_h == 3159) tl_v <= tl_v == 407 ? 0 : tl_v + 1;
    if (tl_h == 0 && tl_v == 0) vb <= 1'b1;
    if (tl_h == 0 && tl_v < 384) begin ln_go <= 1'b1; ln_row <= tl_v[8:0]; end
    if (tl_h >= 1 && tl_h <= 497) rd_x <= 9'(tl_h - 1);
    // the vd: parity, auto flip
    if (tl_h == 0 && tl_v == 384) begin
      vd <= 1'b1;
      odd <= !odd;
      tl_flip_next <= odd;                                   // m1_sys: lc0[6] turns when frame_odd was set
      tl_f <= tl_f + 1;
    end
    if (tl_flip_next) begin tl_flip_next <= 1'b0; list1 <= !list1; flip <= 1'b1; tl_flips <= tl_flips + 1; end
    // the V60 writes the back list in the frame whose vd flips (odd set during it)
    if (tl_h == 0 && tl_v == tl_lwa && odd == tl_lwodd[0]) begin tl_lw_left <= tl_lwn; tl_lw_cnt <= 0; tl_lw_gap <= (tl_lwb - tl_lwa) * 3160 / tl_lwn; end
    if (tl_h == 0 && tl_v == tl_lw2v && odd == tl_lw2odd[0] && tl_lw2n != 0) begin
      tl_lw2_left <= tl_lw2n; tl_lw2_cnt <= 0; tl_lw2_gap <= tl_lw2lines * 3160 / tl_lw2n; tl_lw2_l1 <= !list1;
    end
    if (tl_lw2_left != 0) begin
      if (tl_lw2_cnt == 0) begin
        // (the back list: after the vd that begins this burst the shown one has not changed)
        if (tl_lwfix != 0) begin if (tl_lw2_l1) lwt1 <= 1'b1; else lwt0 <= 1'b1; end
        else if (list1) lwt0 <= 1'b1; else lwt1 <= 1'b1;
        tl_lw2_left <= tl_lw2_left - 1; tl_lw2_cnt <= tl_lw2_gap;
      end else tl_lw2_cnt <= tl_lw2_cnt - 1;
    end
    if (tl_lw_left != 0) begin
      if (tl_lw_cnt == 0) begin
        if (list1) lwt0 <= 1'b1; else lwt1 <= 1'b1;
        tl_lw_left <= tl_lw_left - 1; tl_lw_cnt <= tl_lw_gap;
      end else tl_lw_cnt <= tl_lw_cnt - 1;
    end
    // ... and palette entries in the frame after a flip (odd clear during it)
    if (tl_h == 0 && tl_v == tl_pal && odd == tl_palodd[0]) begin tl_pal_left <= tl_paln; tl_pal_i <= 0; tl_pal_gap <= 0; end
    if (tl_pal_left != 0 && !(tl_h == 0 && tl_v == tl_pal && odd == tl_palodd[0])) begin
      if (tl_pal_gap != 0) tl_pal_gap <= tl_pal_gap - 1;
      else if (tl_pal_i >= 1025) tl_pal_left <= 0;
      else begin
        // the next palette entry (index i of the engines' copy: 0-3FF = 1000-13FF, 400 = entry 0)
        if (1'b1) begin
          pal_we <= 1'b1; pal_idx <= tl_pal_i == 1024 ? 13'd0 : 13'(32'h1000 + tl_pal_i);
          pal_wd <= pal[tl_pal_i == 1024 ? 0 : 32'h1000 + tl_pal_i];
          tl_pal_left <= tl_pal_left - 1; tl_pal_gap <= 60;
        end
        tl_pal_i <= tl_pal_i + 1;
      end
    end
    // the events, printed at each vd
    if (lwt0) ev_l0 <= ev_l0 + 1;
    if (lwt1) ev_l1 <= ev_l1 + 1;
    if (pal_we) ev_pn <= ev_pn + 1;
    if (dut.a_start) ev_sp <= ev_sp + 1;
    if (dut.missed) begin ev_mis <= ev_mis + 1; tl_late <= tl_late + 1; end
    if (dut.taken) begin
      ev_tak <= ev_tak + 1; tl_took <= tl_took + 1;
      // the vds a picture stayed (the timeline's result line: every picture should stay as long as the others)
      if (tl_last_vd != 0 && tl_vds - tl_last_vd <= 5) tl_stay[tl_vds - tl_last_vd]++;
      tl_last_vd <= tl_vds;
    end
    if (vd) tl_vds <= tl_vds + 1;
    if (dut.work_valid && dut.budget_clocks != 0) begin
      int pc;
      pc = int'(dut.work_clocks) * 100 / int'(dut.budget_clocks);
      ev_pics = {ev_pics, $sformatf(" [%0d%% %0d/%0d @%0d]", pc, dut.work_clocks, dut.budget_clocks, ev_t)};
      if (tl_f >= 4) begin tl_npic <= tl_npic + 1; tl_sump <= tl_sump + pc; if (pc > tl_maxp) tl_maxp <= pc; end
    end
    if (vd) begin
      $display("vd %0d odd %0d list1 %0d | lw %0d/%0d pal %0d | starts %0d | done%s | took %0d missed %0d | qa %0d qb %0d req %0d pend %0d",
               tl_f, odd, list1, ev_l0, ev_l1, ev_pn, ev_sp, ev_pics, ev_tak, ev_mis,
               dut.qa, dut.qb, dut.req, dut.pend);
      if (dut.qa == 2)   // (stage A waits for the geometry: which part of it is busy)
        $display("    geo: cp_on %0d cp_i %0d w_start %0d w_busy %0d p_idle %b", dut.geo.cp_on, dut.geo.cp_i,
                 dut.geo.w_start, dut.geo.w_busy, dut.geo.p_idle);
      ev_t <= 0; ev_sp <= 0; ev_rc <= 0; ev_vbr <= 0; ev_ar <= 0; ev_mis <= 0; ev_tak <= 0; ev_l0 <= 0; ev_l1 <= 0; ev_pn <= 0;
      ev_pics = "";
    end
  end

  logic [31:0] wi [0:20];
  // +top=N: the highest list word the V60 has written (default: all of the list)
  logic [13:0] tb_top = 14'h3FFF;
  initial begin int t; if ($value$plusargs("top=%d", t)) tb_top = 14'(t); end
  // (2026-11-26) clocks per state of the B/C sequencer and of stage A's
  longint qb_clk [0:7], qa_clk [0:7];
  initial for (int i = 0; i < 8; i++) begin qb_clk[i] = 0; qa_clk[i] = 0; end
  always @(posedge clk) if (!rst) begin qb_clk[dut.qb[2:0]] <= qb_clk[dut.qb[2:0]] + 1; qa_clk[dut.qa] <= qa_clk[dut.qa] + 1; end
  final $display("clocks per state: B idle %0d sort %0d wait-for-D %0d edge %0d | A idle %0d run %0d hand-over wait %0d",
                 qb_clk[0], qb_clk[1], qb_clk[2], qb_clk[4], qa_clk[0], qa_clk[2], qa_clk[3]);
  // (2026-11-26) PSRAM 1 and PSRAM 0: clocks busy per owner, clocks each client waited for it
  longint p1_busy [0:5], p1_wait [0:5], p0_busy [0:5], p1_jobs [0:5], tot_clk = 0;
  initial for (int i = 0; i < 6; i++) begin p1_busy[i] = 0; p1_wait[i] = 0; p0_busy[i] = 0; p1_jobs[i] = 0; end
  always @(posedge clk) if (!rst) begin
    tot_clk <= tot_clk + 1;
    if (arb.busy[2] && arb.own[2] < 6) p1_busy[arb.own[2]] <= p1_busy[arb.own[2]] + 1;
    if (arb.busy[1] && arb.own[1] < 6) p0_busy[arb.own[1]] <= p0_busy[arb.own[1]] + 1;
    for (int c = 0; c < 6; c++) begin
      if (arb.c_valid[c] && !arb.cwait[c] && arb.tgt[c] == 2'd2 && !arb.c_ready[c]) p1_wait[c] <= p1_wait[c] + 1;
      if (arb.c_valid[c] && arb.tgt[c] == 2'd2 && arb.c_ready[c]) p1_jobs[c] <= p1_jobs[c] + 1;
    end
  end
  final begin
    $display("PSRAM 1 over %0d clocks: busy/jobs/waited per client (0 walker, 1 2 engines, 3 sort+edge, 4 5 row fill):", tot_clk);
    for (int c = 0; c < 6; c++) $display("  client %0d: busy %0d, jobs %0d, waited %0d; PSRAM 0 busy %0d", c, p1_busy[c], p1_jobs[c], p1_wait[c], p0_busy[c]);
  end
  // +tear=N: the game writes the next list over the one stage A walks, N clocks after the start
  // word w = {picture, block, word} of the span areas, from where g3d_mem puts it: with +p0free the blocks with an
  // even number on PSRAM 0 from its word 300000, the others (without it all) on PSRAM 1 from 200000, the block
  // number's lowest bit dropped (on PSRAM 1 it selects a half)
  function automatic logic [31:0] span_w(input int w);
    int a0, a1;
    a0 = 'h300000 + ((w >> 4) << 3) + (w & 7);
    a1 = 'h200000 + (((w >> 3) & 1) << 18) + ((w >> 4) << 3) + (w & 7);
    return p0free && !w[3] ? {ps[0].board.chip.mem[2 * a0 + 1], ps[0].board.chip.mem[2 * a0]}
                           : {ps[1].board.chip.mem[2 * a1 + 1], ps[1].board.chip.mem[2 * a1]};
  endfunction
  logic [31:0] tear_mem [0:32767];
  int tear_at = 0;
  longint tear_c = 0;
  initial if ($value$plusargs("tear=%d", tear_at)) $readmemh("build/sim/g3d_sys/tear.hex", tear_mem);
  always @(posedge clk) if (tear_at != 0 && (dut.qa == 1 || dut.qa == 2)) begin
    tear_c <= tear_c + 1;
    if (tear_c == tear_at) begin
      for (int i = 0; i < 'h4000; i++) begin
        mem[24'h180000 + (list1 ? 'h4000 : 0) + i] = tear_mem[(list1 ? 'h4000 : 0) + i];
        ps[1].board.chip.mem[2 * ('h140000 + (list1 ? 'h4000 : 0) + i)]     = tear_mem[(list1 ? 'h4000 : 0) + i][15:0];
        ps[1].board.chip.mem[2 * ('h140000 + (list1 ? 'h4000 : 0) + i) + 1] = tear_mem[(list1 ? 'h4000 : 0) + i][31:16];
      end
      $display("  the list was overwritten after %0d clocks of stage A", tear_at);
    end
  end
  longint clocks = 0;
  int fd;
  string gdir;
  initial begin
    void'($value$plusargs("sd=%d", sd));
    for (int i = 0; i < 16777216; i++) mem[i] = 32'd0;
    $readmemh("build/sim/g3d_sys/mem.hex", mem);
    $readmemh("build/sim/g3d_sys/pal.hex", pal);
    $readmemh("build/sim/g3d_sys/walker.hex", wi);
    // +geo=DIR: the geometry microprogram from DIR (default build/geo, tools/geo_ucode.py)
    if (!$value$plusargs("geo=%s", gdir)) gdir = "build/geo";
    $readmemh({gdir, "/g3d_div255.mem"}, dut.geo.walker.div255);
    $readmemh({gdir, "/geo_um.mem"}, dut.geo.urom);
    $readmemh({gdir, "/rf.mem"}, dut.geo.eng[0].engine.rfa);
    $readmemh({gdir, "/rf.mem"}, dut.geo.eng[0].engine.rfb);
    $readmemh({gdir, "/rf.mem"}, dut.geo.eng[1].engine.rfa);
    $readmemh({gdir, "/rf.mem"}, dut.geo.eng[1].engine.rfb);
    // the walker's view state as another game left it (junk, and Virtua Fighter's view shift 0,-30): the reset (a
    // game starts; the system holds it far longer than 40 clocks) must make it zero, as the FPGA's configuration
    // does (2026-11-29: Star Wars after Load Game had VF's view shift, its 3D 30 lines too low)
    for (int i = 0; i < 32; i++) dut.geo.walker.st[i] = 32'($urandom);
    dut.geo.walker.st[22] = 32'hC1F00000;
    dut.geo.walker.spec = 1'b1;
    dut.geo.walker.vx1 = 16'sd7; dut.geo.walker.vx2 = 16'sd300; dut.geo.walker.vy1 = -16'sd1; dut.geo.walker.vy2 = 16'sd350;
    repeat (40) @(posedge clk);
    rst = 1'b0;
    begin
      int nz;
      nz = 0;
      for (int i = 0; i < 32; i++) if (dut.geo.walker.st[i] != 32'd0) nz++;
      if (dut.geo.walker.spec || dut.geo.walker.vx1 != 0 || dut.geo.walker.vx2 != 0 || dut.geo.walker.vy1 != 0
          || dut.geo.walker.vy2 != 0) nz++;
      $display("the walker's view state after the reset: %s", nz == 0 ? "zero (as at power-up)" : "NOT ZERO - FAIL");
    end
    while (init_done != 2'b11) @(posedge clk);
    // +junk1: PSRAM 1 (the work area) starts with random words, as on the Pocket
    if ($test$plusargs("junk1")) begin
      for (int i = 0; i < (1 << 23); i++) ps[1].board.chip.mem[i] = 16'($urandom);
      $display("PSRAM 1 filled with random words");
    end
    // the colour RAM (words B00000..) and the light parameters (B80000..) of the frame into PSRAM 1,
    // 4 MB and 5 MB up, where g3d_mem has them
    for (int i = 0; i < 'h40000; i++) begin
      ps[1].board.chip.mem[2 * ('h100000 + i)]     = mem[24'hB00000 + i][15:0];
      ps[1].board.chip.mem[2 * ('h100000 + i) + 1] = mem[24'hB00000 + i][31:16];
    end
    for (int i = 0; i < 'h20000; i++) begin
      ps[1].board.chip.mem[2 * ('h180000 + i)]     = mem[24'hB80000 + i][15:0];
      ps[1].board.chip.mem[2 * ('h180000 + i) + 1] = mem[24'hB80000 + i][31:16];
    end
    // (2026-11-29) the display lists (words 180000..) and the colour table (244000..) too, where g3d_mem has
    // its copies (140000.., 154000..): on the Pocket the V60's writes put them there
    for (int i = 0; i < 'h8000; i++) begin
      ps[1].board.chip.mem[2 * ('h140000 + i)]     = mem[24'h180000 + i][15:0];
      ps[1].board.chip.mem[2 * ('h140000 + i) + 1] = mem[24'h180000 + i][31:16];
    end
    for (int i = 0; i < 'h3000; i++) begin
      ps[1].board.chip.mem[2 * ('h154000 + i)]     = mem[24'h244000 + i][15:0];
      ps[1].board.chip.mem[2 * ('h154000 + i) + 1] = mem[24'h244000 + i][31:16];
    end
    // the polygon ROM into PSRAM 0 (after the model's own start pattern): word w at halfwords
    // 2w (low) and 2w + 1 (high)
    for (int i = 0; i < 4194304; i++) begin
      ps[0].board.chip.mem[2 * i]     = mem[24'h700000 + i][15:0];
      ps[0].board.chip.mem[2 * i + 1] = mem[24'h700000 + i][31:16];
    end
    for (int i = 0; i < 8192; i++)
      if (i == 0 || (i >= 'h1000 && i < 'h1400)) begin
        pal_we <= 1'b1; pal_idx <= i[12:0]; pal_wd <= pal[i];
        @(posedge clk);
      end
    pal_we <= 1'b0;
    for (int i = 0; i < 13; i++) dut.geo.walker.st[13 + i] = wi[i];
    dut.geo.walker.spec = wi[13][0];
    dut.geo.walker.vx1 = wi[14][15:0];
    dut.geo.walker.vx2 = wi[15][15:0];
    dut.geo.walker.vy1 = wi[16][15:0];
    dut.geo.walker.vy2 = wi[17][15:0];
    list1 <= wi[18][0]; odd <= wi[19][0]; enabled <= wi[20][0];
    // the first picture's blink parity is the frame's (g3d_top turns it at every start)
    dut.par = !wi[19][0];
    if ($test$plusargs("timeline")) begin
      void'($value$plusargs("frames=%d", tl_frames));
      void'($value$plusargs("lwa=%d", tl_lwa)); void'($value$plusargs("lwb=%d", tl_lwb)); void'($value$plusargs("lwn=%d", tl_lwn));
      if ($test$plusargs("pattern=corridor")) begin
        // calibrated with tb_m1sys +evlog (SWA attract): MAME's line 385 is our line 385, one line
        // after vd; MAME line L of the next frame is our line 14 + 0.962 L. The list's writes begin
        // right after a flip, the palette's one frame later, the list is shown at the vd after that
        tl_lwa = 385; tl_lwb = 422; tl_lwn = 188; tl_lwodd = 0;
        tl_lw2v = 14; tl_lw2lines = 48; tl_lw2n = 1500; tl_lw2odd = 0;
        tl_pal = 385; tl_palodd = 1;
      end
      void'($value$plusargs("lwodd=%d", tl_lwodd)); void'($value$plusargs("lw2n=%d", tl_lw2n));
      void'($value$plusargs("lw2v=%d", tl_lw2v)); void'($value$plusargs("lw2lines=%d", tl_lw2lines)); void'($value$plusargs("lw2odd=%d", tl_lw2odd));
      void'($value$plusargs("palodd=%d", tl_palodd)); void'($value$plusargs("lwfix=%d", tl_lwfix));
      void'($value$plusargs("bg=%d", bg));
      void'($value$plusargs("pal=%d", tl_pal)); void'($value$plusargs("paln=%d", tl_paln)); void'($value$plusargs("palhit=%d", tl_palhit));
      $display("timeline: %0d frames, list writes %0d in lines %0d..%0d (parity %0d) + %0d from line %0d for %0d lines (parity %0d), palette %0d entries (%s) at line %0d (parity %0d)",
               tl_frames, tl_lwn, tl_lwa, tl_lwb, tl_lwodd, tl_lw2n, tl_lw2v, tl_lw2lines, tl_lw2odd, tl_paln, tl_palhit ? "used" : "unused", tl_pal, tl_palodd);
      af = 1'b1; tl_v = 300; tl_h = 0;            // start in the visible part, the list written soon
      tl_run = 1'b1;
      while (tl_f < tl_frames) @(posedge clk);
      $display("timeline result (frames 4..%0d): %0d pictures finished, average %0d %%, max %0d %%; D took %0d, missed %0d (LATE)",
               tl_frames, tl_npic, tl_npic ? int'(tl_sump / tl_npic) : 0, tl_maxp, tl_took, tl_late);
      $display("  pictures that stayed 1 / 2 / 3 / 4 vds: %0d / %0d / %0d / %0d", tl_stay[1], tl_stay[2], tl_stay[3], tl_stay[4]);
      $display("  3D SDRAM jobs by area: lists %0d, walker copy %0d, colour table %0d, polygon RAM %0d, other %0d (writes %0d)", sa_list, sa_copy, sa_xlat, sa_pram, sa_rest, sa_w);
      $display("  SDRAM: background reads %0d (%0d %% of the clocks), 3D jobs %0d, 3D clocks waiting %0d (%0.1f a job)",
               bg_jobs, int'(bg_jobs * sd * 100 / ev_all), s3_jobs, s3_wait, s3_jobs ? real'(s3_wait) / s3_jobs : 0.0);
      begin
        int fl;
        fl = $fopen("build/sim/g3d_sys/log.bin", "wb");
        for (int i = 0; i < 262144; i++)
          $fwrite(fl, "%c%c%c%c", logmem[i][7:0], logmem[i][15:8], logmem[i][23:16], logmem[i][31:24]);
        $fclose(fl);
      end
      $finish;
    end
    @(posedge clk); vb <= 1'b1; @(posedge clk); vb <= 1'b0;
    @(posedge clk);
    while (busy && clocks < 20000000) begin @(posedge clk); clocks++; end
    $display("chain: %0d clocks (%0.2f frames of 1,289,000), %0d pictures, span overflow %0d",
             clocks, clocks / 1289000.0, pictures, overflow);
    // D takes a picture at the DUE-th start of a blanking after the vb it belongs to
    for (int k = 0; k < 8 && !dut.have_pic; k++) begin
      @(posedge clk); vd <= 1'b1; @(posedge clk); vd <= 1'b0;
      repeat (100) @(posedge clk);
    end
    repeat (5000) @(posedge clk);
    // the span lists the chain left (spans.txt's format of tools/hw3d_dump.py): row table entry
    // {last block, words in it}, first block layer * 384 + row, a link and seven words a block
    begin
      int fs, blk, tail, fill, n, w, guard;
      logic [31:0] lst [0:8191];
      int ps_base;
      fs = $fopen("build/sim/g3d_sys/spans.txt", "w");
      ps_base = (dut.sortedge.pic_l ? 'h1100000 : 'h1000000) / 4 - 'h400000;     // (the word within the span areas)
      for (int layer = 0; layer < 2; layer++)
        for (int y = 0; y < 384; y++) begin
          tail = dut.sortedge.rowtab.m[(dut.sortedge.pic_l ? 768 : 0) + layer * 384 + y][17:3];
          fill = dut.sortedge.rowtab.m[(dut.sortedge.pic_l ? 768 : 0) + layer * 384 + y][2:0];
          blk = layer * 384 + y;
          n = 0;
          guard = 0;
          while (guard < 1100) begin
            for (int k = 0; k < ((blk == tail) ? fill : 7); k++) begin
              if (n < 8192) lst[n] = span_w(ps_base + blk * 8 + 1 + k);
              n++;
            end
            if (blk == tail) break;
            blk = span_w(ps_base + blk * 8) & 'h7fff;
            guard++;
          end
          if (n) begin
            $fwrite(fs, "r %0x %0x %0x\n", layer, y, n);
            for (int k = 0; k < n && k < 8192; k++) $fwrite(fs, "%08x\n", lst[k]);
          end
        end
      $fclose(fs);
      // the order stream the sort wrote (expect_order.txt's format of sim/g3d/gen_g3d.py b)
      fs = $fopen("build/sim/g3d_sys/order.txt", "w");
      // (with +p0free on PSRAM 0 from 380000, else on PSRAM 1 behind the records: g3d_mem)
      ps_base = p0free ? 2 * ('h380000 + 'h2FA0000 / 4 - 'hBC0000) : 2 * ('h2FA0000 / 4 - 'hBA0000);
      for (int k = 0; k < 8192; k++)
        $fwrite(fs, "%08x\n", p0free ? {ps[0].board.chip.mem[ps_base + 2 * k + 1], ps[0].board.chip.mem[ps_base + 2 * k]}
                                     : {ps[1].board.chip.mem[ps_base + 2 * k + 1], ps[1].board.chip.mem[ps_base + 2 * k]});
      $fclose(fs);
    end
    // +rowgap=N: clocks a row is shown (default 3160, a screen row); larger to check a picture whose rows
    // the row fill cannot paint in a row's time (2026-12-05, Star Wars' reactor corridor)
    if (!$value$plusargs("rowgap=%d", rowgap)) rowgap = 3160;
    fd = $fopen("build/sim/g3d_sys/picture.txt", "w");
    for (int y = 0; y < 384; y++) begin
      ln_go <= 1'b1; ln_row <= y[8:0];
      @(posedge clk); ln_go <= 1'b0;
      for (int x = 0; x <= 496; x++) begin
        rd_x <= x[8:0];
        @(posedge clk);
        if (x > 0) $fwrite(fd, "%05x\n", rd_q);
      end
      repeat (rowgap - 498) @(posedge clk);
    end
    $fclose(fd);
    $finish;
  end
  always @(posedge clk) if (late) $display("late row signalled");
  // (2026-11-22: per picture of stage A: its length and how long each engine worked, outside the JOB loop 2-7)
  longint pa_len = 0, pa_w0 = 0, pa_w1 = 0;
  always @(posedge clk) begin
    if (dut.qa == 1 || dut.qa == 2) begin
      pa_len <= pa_len + 1;
      if (!(dut.geo.eng[0].engine.upc >= 2 && dut.geo.eng[0].engine.upc <= 7)) pa_w0 <= pa_w0 + 1;
      if (!(dut.geo.eng[1].engine.upc >= 2 && dut.geo.eng[1].engine.upc <= 7)) pa_w1 <= pa_w1 + 1;
    end else if (pa_len != 0) begin
      $display("  stage A picture: %0d clocks, engine 0 worked %0d, engine 1 worked %0d (balanced: %0d)",
               pa_len, pa_w0, pa_w1, (pa_w0 + pa_w1) / 2);
      pa_len <= 0; pa_w0 <= 0; pa_w1 <= 0;
    end
  end
  // (debug 2026-11-22: clocks of stage A per walker state, printed at the end)
  longint wst [0:63];
  initial for (int i = 0; i < 64; i++) wst[i] = 0;
  always @(posedge clk) if (dut.geo.w_busy) wst[dut.geo.walker.s] <= wst[dut.geo.walker.s] + 1;
  final begin
    $write("walker clocks per state:");
    for (int i = 0; i < 64; i++) if (wst[i] > 20000) $write(" s%0d=%0d", i, wst[i]);
    $display("");
  end
  // (debug 2026-11-22: where the list walker stands, every 2 M clocks while it is busy)
  longint wdbg = 0;
  always @(posedge clk) if (dut.geo.w_busy) begin
    wdbg <= wdbg + 1;
    if (wdbg % 2000000 == 1000000)
      $display("    walker: s %0d m_valid %0d m_ready %0d m_addr %06x e_done %b", dut.geo.walker.s, dut.geo.walker.m_valid,
               dut.geo.walker.m_ready, dut.geo.walker.m_addr, dut.geo.walker.e_done);
  end
  // +prof: clocks per microprogram address of engine 0 (every clock, so waits count at their word),
  // written to build/sim/g3d_sys/prof.txt
  longint upc_hist [0:2047];
  longint mem_wait = 0, div_wait = 0, rep_wait = 0, idle_e = 0;
  initial for (int i = 0; i < 2048; i++) upc_hist[i] = 0;
  // (and how often each word of engine 0 completed: executions, without the clocks it waited)
  longint upc_exec [0:2047];
  initial for (int i = 0; i < 2048; i++) upc_exec[i] = 0;
  always @(posedge clk) if ((dut.qa == 1 || dut.qa == 2) && dut.geo.eng[0].engine.adv)
    upc_exec[dut.geo.eng[0].engine.upc] <= upc_exec[dut.geo.eng[0].engine.upc] + 1;
  always @(posedge clk) if (dut.qa == 1 || dut.qa == 2) begin
    upc_hist[dut.geo.eng[0].engine.upc] <= upc_hist[dut.geo.eng[0].engine.upc] + 1;
    if (dut.geo.eng[0].engine.m_act && !dut.geo.eng[0].engine.m_done) mem_wait <= mem_wait + 1;
    else if (dut.geo.eng[0].engine.is_div && dut.geo.eng[0].engine.dv_run) div_wait <= div_wait + 1;
    else if (dut.geo.eng[0].engine.rep_cnt != 0) rep_wait <= rep_wait + 1;
  end
  // idle clocks (the JOB loop, addresses 2-7) of both engines in bins of 100,000 clocks of stage A
  int idle_bin [2][32];
  longint a_clk = 0;
  always @(posedge clk) if (dut.qa == 1 || dut.qa == 2) begin
    a_clk <= a_clk + 1;
    if (dut.geo.eng[0].engine.upc >= 2 && dut.geo.eng[0].engine.upc <= 7) idle_bin[0][a_clk / 100000]++;
    if (dut.geo.eng[1].engine.upc >= 2 && dut.geo.eng[1].engine.upc <= 7) idle_bin[1][a_clk / 100000]++;
  end
  final if ($test$plusargs("prof")) for (int e = 0; e < 2; e++) begin
    $write("IDLE engine %0d (%% per 100k clocks):", e);
    for (int i = 0; i < 19; i++) $write(" %0d", idle_bin[e][i] / 1000);
    $display("");
  end
  final if ($test$plusargs("prof")) begin
    int fd;
    fd = $fopen("build/sim/g3d_sys/prof.txt", "w");
    $fdisplay(fd, "mem %0d div %0d rep %0d", mem_wait, div_wait, rep_wait);
    for (int i = 0; i < 2048; i++) if (upc_hist[i] != 0) $fdisplay(fd, "%0d %0d %0d", i, upc_hist[i], upc_exec[i]);
    $fclose(fd);
  end
  // +prof: clocks per microprogram address of the sort and edge walk (the fetch address; stalled clocks apart),
  // written to build/sim/g3d_sys/prof_se.txt: "<address> <edge clocks> <edge stalled> <sort clocks> <sort stalled>"
  longint se_hist [0:1023][4];
  initial for (int i = 0; i < 1024; i++) for (int j = 0; j < 4; j++) se_hist[i][j] = 0;
  always @(posedge clk) if (!dut.sortedge.eng_rst) begin
    se_hist[dut.sortedge.pc_f][dut.sortedge.bmode ? 2 : 0]++;
    if (dut.sortedge.stall) se_hist[dut.sortedge.pc_f][dut.sortedge.bmode ? 3 : 1]++;
  end
  final if ($test$plusargs("prof")) begin
    int fd;
    fd = $fopen("build/sim/g3d_sys/prof_se.txt", "w");
    for (int i = 0; i < 1024; i++) if (se_hist[i][0] != 0 || se_hist[i][2] != 0)
      $fdisplay(fd, "%0d %0d %0d %0d %0d", i, se_hist[i][0], se_hist[i][1], se_hist[i][2], se_hist[i][3]);
    $fclose(fd);
  end
  // +prof: the walker's long objects as it learns them, the pieces it hands out, and per picture
  // the clocks of stage A in which engine 0 / 1 had no job
  int n_piece = 0, a_idle0 = 0, a_idle1 = 0;
  logic [3:0] lgv_d = '0;
  always @(posedge clk) if ($test$plusargs("prof")) begin
    lgv_d <= dut.geo.walker.lg_v;
    if (dut.geo.walker.lg_v != lgv_d)
      for (int i = 0; i < 4; i++) if (dut.geo.walker.lg_v[i] && !lgv_d[i])
        $display("  long object %0d: address %06x, first half %0d records", i, dut.geo.walker.lg_adr[i], dut.geo.walker.lg_n[i] * 64);
    if (dut.geo.walker.j_we && dut.geo.walker.j_adr[4:0] == 5'd0 && dut.geo.walker.ck != 0) n_piece <= n_piece + 1;
    if (dut.qa == 1 || dut.qa == 2) begin
      a_idle0 <= a_idle0 + (dut.geo.walker.nb0 == 0); a_idle1 <= a_idle1 + (dut.geo.walker.nb1 == 0);
    end
    if (dut.qa == 3) begin
      if (a_idle0 != 0 || a_idle1 != 0)
        $display("  stage A: engines without a job %0d / %0d clocks, later pieces so far %0d", a_idle0, a_idle1, n_piece);
      a_idle0 <= 0; a_idle1 <= 0;
    end
  end
  // +nopieces: the walker never remembers a long object (the hand-out as before)
  initial if ($test$plusargs("nopieces")) force dut.geo.walker.lg_v = '0;
  // +noslow: a late picture does not make the next ones be shown later (g3d_top's slow), to compare
  initial if ($test$plusargs("noslow")) force dut.slow = 1'b0;
  // when each stage ends
  logic [5:0] q_d = '0;
  always @(posedge clk) begin
    q_d <= {dut.qb, dut.qa};
    if ({dut.qb, dut.qa} != q_d) $display("  sequencer A %0d BC %0d after %0d clocks", dut.qa, dut.qb, clocks);
  end
endmodule
