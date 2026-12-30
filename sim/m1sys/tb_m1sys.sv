// The stage 1 system (rtl/m1/m1_sys.sv) from reset on the memory image of tools/make_image.py.
// The testbench is the memory behind the job port and the screen: it writes the pictures as
// PPM files and, with the last one, the tile RAM and the palette, to compare with what MAME
// has at the same frame (tools/mame/dump_mem.lua, tools/frame_cmp.py).
//   +frames=N   stop after frame N (default 240)
//   +every=K    also write every K-th frame's picture (default: only the last)
//   +lat=N      a read answers N clocks after its job was taken (default 6)
//   +coin=N     a coin at frame N (held for eight frames)
// The sound goes to build/sim/m1sys/sound.raw: 48,000 pairs a second, 16 bits, left first.
// The 3D layer: its PSRAMs are served from the same memory (the polygon ROM at 1C00000, the work
// area at 2E80000, as the engines address them), one burst word every second clock after 9;
// the 3D layer's own dots of a written frame go to build/sim/m1sys/g3d_<n>.txt (one a line:
// 1rrggbb or 0). Define NO_SOUND for a system without the sound board.
`timescale 1ns/1ps
module tb_m1sys;
  localparam int SIZE = 'h4000000;
`ifdef NO_SOUND
  localparam bit SOUND_BIT = 1'b0;
`else
  localparam bit SOUND_BIT = 1'b1;
`endif
  logic clk = 1'b0, clk_40 = 1'b0, rst = 1'b1;
  // +rstlate=N: the system stays in reset N clocks longer than the picture's timing (as on the Pocket while a
  // game is loaded: the timing runs, the picture is black), then the timing is restarted as the system starts;
  // default: both end together
  logic rst_vt = 1'b1;
  // what the picture does while the system alone is in reset: its frames (vblanks) and the dots that are not black
  int   vt_vb = 0, vt_hs = 0, vt_lit = 0;
  logic vt_vb_d = 1'b1, vt_hs_d = 1'b0;
  always @(posedge clk) if (rst && !rst_vt && ce_pix) begin
    vt_vb_d <= vid_vb; vt_hs_d <= vid_hs;
    if (vid_vb && !vt_vb_d) vt_vb <= vt_vb + 1;
    if (vid_hs && !vt_hs_d) vt_hs <= vt_hs + 1;
    if (vid_rgb != 24'd0) vt_lit <= vt_lit + 1;
  end
  always @(negedge rst) if (vt_hs != 0) $display("system in reset with the timing running: %0d vblanks, %0d hsyncs, %0d dots not black", vt_vb, vt_hs, vt_lit);
  always #6.734 clk = ~clk;             // 74.25 MHz
  always #12.5 clk_40 = ~clk_40;      // 40 MHz
  // +tgpns=<half period in ns>: the coprocessor's clock (default 12.5: 40 MHz, as on the Pocket)
  logic clk_tgp = 1'b0;
  real  tgp_half = 12.5;
  initial void'($value$plusargs("tgpns=%f", tgp_half));
  always #(tgp_half) clk_tgp = ~clk_tgp;

  logic        mem_valid, mem_ready, mem_write, mem_rvalid = 1'b0;
  logic [25:2] mem_addr;
  logic [31:0] mem_wdata, mem_rdata = 32'd0;
  logic [3:0]  mem_mask;
  logic [2:0]  mem_tag, mem_rtag = 3'd0;
  logic        ce_pix, vid_hs, vid_vs, vid_hb, vid_vb, dbg_trap;
  logic [23:0] vid_rgb;
  logic [31:0] dbg_pc;
  logic signed [15:0] snd_l, snd_r;
  int   coin = 0, coin2 = 0;         // (+coin2=N: a second coin)
  int   frame = 0;
  wire  coin_now = (coin != 0 && frame >= coin && frame < coin + 8) || (coin2 != 0 && frame >= coin2 && frame < coin2 + 8);
  // +p0free: the game's configuration bit 5 (Star Wars: the 3D layer uses PSRAM 0's last 4 MB)
  bit   p0free;
  initial p0free = $test$plusargs("p0free");
  int   test = 0;                       // +test=N: the test switch (IN0 bit 2) held for frames N..N+11
  initial void'($value$plusargs("test=%d", test));
  wire  test_now = test != 0 && frame >= test && frame < test + 12;
  // +keys=<file>: the pad's keys by frame - lines "<frame> <key> <frames>", keys L R A X (the pad's), M (the core
  // menu's Test button) and S (Start). With it the test switch and SERVICE come from rtl/m1/m1_testkey.sv as on the
  // Pocket (+keyfree: the game leaves L and R free, Virtua Fighter; +keyracing: a racing game, no test-menu keys).
  // Printed: every change of "the game is in its test menu", every edge of the switch and of SERVICE, and when the
  // game starts or stops sending the coprocessor commands.
  bit   keys_on = 1'b0;
  int   kp_frame [0:255], kp_len [0:255], kp_n = 0;
  int   kp_key [0:255];
  // (+keysync=N: the file's frame N is the frame of the game's first coprocessor command - Wing War's first picture
  // is MAME's frame 490 - so that a game that starts some frames earlier or later here gets its keys at the same
  // place)
  int   kp_sync = 0, kp_base = 0;
  bit   kp_go = 1'b1;
  initial if ($value$plusargs("keysync=%d", kp_sync)) kp_go = 1'b0;
  function automatic bit key_now(input int k);
    if (!kp_go) return 1'b0;
    for (int i = 0; i < kp_n; i++)
      if (kp_key[i] == k && frame - kp_base >= kp_frame[i] && frame - kp_base < kp_frame[i] + kp_len[i]) return 1'b1;
    return 1'b0;
  endfunction
  initial begin
    string kn, ks;
    int kfd, kf, kl;
    if ($value$plusargs("keys=%s", kn)) begin
      kfd = $fopen(kn, "r");
      if (kfd == 0) begin $display("cannot open %s", kn); $finish; end
      while ($fscanf(kfd, "%d %s %d", kf, ks, kl) == 3) begin
        kp_frame[kp_n] = kf; kp_key[kp_n] = int'(ks.getc(0)); kp_len[kp_n] = kl; kp_n++;
      end
      $fclose(kfd);
      keys_on = 1'b1;
      $display("keys: %0d presses from %s", kp_n, kn);
    end
  end
  logic k_l = 1'b0, k_r = 1'b0, k_a = 1'b0, k_b = 1'b0, k_x = 1'b0, k_m = 1'b0, k_s = 1'b0;
  always @(posedge clk) begin
    k_l <= key_now("L"); k_r <= key_now("R"); k_a <= key_now("A"); k_b <= key_now("B"); k_x <= key_now("X");
    k_m <= key_now("M"); k_s <= key_now("S");
  end
  wire  tgp_cmd, io_init, tk_test, tk_in, tk_svc;
  // +race: a race as build/mamerun/race (coin with +coin=400): start at 700, 900, 1100, the pedal from 1300;
  // every 3D picture's clocks and its time are printed from frame 1450 on
  bit   race;
  bit   wwin;                           // +ww: Wing War's stick in the middle (ADC 1 = 80) and the throttle open (ADC 2 = C0)
  initial wwin = $test$plusargs("ww");
  initial race = $test$plusargs("race");
  int   start_at = 0;                   // +start=N: START held for eight frames from frame N
  initial void'($value$plusargs("start=%d", start_at));
  wire  start_now = (race && ((frame >= 700 && frame < 708) || (frame >= 900 && frame < 908) || (frame >= 1100 && frame < 1108)))
                    || (start_at != 0 && frame >= start_at && frame < start_at + 8);
  int   n_missed = 0;
  logic ar_d = 1'b0;
  always @(posedge clk) ar_d <= 1'b0;
  logic [2:0] qa_d, qb_d; logic pe_d, do_d;
  // per frame (1560..1640): where the 3D chain's clocks go
  int k_wb, k_e0, k_e1, k_w3, k_t3, k_tc, k_wc, k_cv [5];
  int h_s [40]; int k_n0, k_n1, k_h0, k_h1;
  logic vbq;
  always @(posedge clk) begin
    vbq <= vid_vb;
    k_wb <= k_wb + dut.g3d.chain.geo.w_busy; k_e0 <= k_e0 + !dut.g3d.chain.geo.p_idle[0]; k_e1 <= k_e1 + !dut.g3d.chain.geo.p_idle[1];
    k_w3 <= k_w3 + dut.want_3d; k_t3 <= k_t3 + dut.take_3d; k_tc <= k_tc + dut.take_cpu; k_wc <= k_wc + dut.want_cpu;
    for (int i = 0; i < 5; i++) k_cv[i] <= k_cv[i] + (dut.g3d.arb.c_valid[i] && !dut.g3d.arb.c_ready[i]);
    h_s[dut.g3d.chain.geo.walker.s] <= h_s[dut.g3d.chain.geo.walker.s] + 1;
    k_n0 <= k_n0 + (dut.g3d.chain.geo.walker.nb0 == 0); k_n1 <= k_n1 + (dut.g3d.chain.geo.walker.nb1 == 0);
    k_h0 <= k_h0 + dut.g3d.chain.geo.halted[0]; k_h1 <= k_h1 + dut.g3d.chain.geo.halted[1];
    if (vid_vb && !vbq) begin
      if (frame >= 1574 && frame < 1586) begin
        $write("hist frame %0d nojob %0d %0d halted %0d %0d s:", frame, k_n0, k_n1, k_h0, k_h1);
        for (int i = 0; i < 33; i++) if (h_s[i] > 2000) $write(" %0d=%0d", i, h_s[i]);
        $display("");
      end
      for (int i = 0; i < 40; i++) h_s[i] <= 0;
      k_n0 <= 0; k_n1 <= 0; k_h0 <= 0; k_h1 <= 0;
      if (frame >= 1560 && frame < 1640)
        $display("use frame %0d walker %0d eng %0d %0d want3d %0d take3d %0d wantcpu %0d takecpu %0d wait %0d %0d %0d %0d %0d", frame, k_wb, k_e0, k_e1,
                 k_w3, k_t3, k_wc, k_tc, k_cv[0], k_cv[1], k_cv[2], k_cv[3], k_cv[4]);
      k_wb <= 0; k_e0 <= 0; k_e1 <= 0; k_w3 <= 0; k_t3 <= 0; k_tc <= 0; k_wc <= 0;
      for (int i = 0; i < 5; i++) k_cv[i] <= 0;
    end
  end
  always @(posedge clk) if (race && frame >= 1450) begin
    if (dut.g3d.chain.work_valid) $display("pic frame %0d work %0d budget %0d", frame, dut.g3d.chain.work_clocks, dut.g3d.chain.budget_clocks);
    if (dut.g3d.chain.missed) begin n_missed <= n_missed + 1; $display("MISSED frame %0d (%0d)", frame, n_missed + 1); end
    qa_d <= dut.g3d.chain.qa; qb_d <= dut.g3d.chain.qb; pe_d <= dut.g3d.chain.pend; do_d <= dut.g3d.chain.d_old;
    if (frame >= 1560 && frame < 1720 && (qa_d != dut.g3d.chain.qa || qb_d != dut.g3d.chain.qb || pe_d != dut.g3d.chain.pend || do_d != dut.g3d.chain.d_old))
      $display("st frame %0d vbc %0d qa %0d qb %0d pend %0d d_old %0d a_cnt %0d c_cnt %0d", frame, dut.g3d.chain.vbc,
               dut.g3d.chain.qa, dut.g3d.chain.qb, dut.g3d.chain.pend, dut.g3d.chain.d_old, dut.g3d.chain.a_cnt, dut.g3d.chain.c_cnt);
  end

  logic [1:0]       p_valid, p_ready, p_write, p_take, p_rvalid;
  logic [1:0][21:0] p_addr;
  logic [1:0][6:0]  p_len;
  logic [1:0][3:0]  p_bskip;
  logic [1:0][31:0] p_wdata, p_rdata;
  logic [15:0]      g3d_pictures;
  logic [2:0]       g3d_flags;
`ifdef SND_SRAM
  localparam bit SRAM_BIT = 1'b1;
`else
  localparam bit SRAM_BIT = 1'b0;
`endif
  // the SRAM (define SND_SRAM: the sound board's program in it), 55 ns after the address
  logic [16:0] sram_a;
  logic [15:0] sram_dq_out, sram_dq_in;
  logic        sram_dq_oe, sram_oe_n, sram_we_n, snd_rom_ok;
  logic [15:0] sram [0:131071];
  initial for (int i = 0; i < 131072; i++) sram[i] = 16'($urandom);
  always @(negedge sram_we_n) #45 if (!sram_we_n) sram[sram_a] = sram_dq_out; else $display("SRAM: short write pulse");
  always @(sram_a or sram_oe_n) begin sram_dq_in = 16'hxxxx; if (!sram_oe_n) sram_dq_in <= #55 sram[sram_a]; end
  always @(sram_a) if (!sram_we_n) $display("SRAM: address changed in a write");
  // +fast60: the lines of 607 dots (the core's setting "Refresh rate")
  bit   fast60;
  // +vfmenu: Virtua Fighter's test menu by stick and button, as on the Pocket (with +test=300):
  // up five times to GAME ASSIGNMENT, button 1, down twice to DIFFICULTY, button 1 at 700
  bit   vfmenu;
  initial vfmenu = $test$plusargs("vfmenu");
  function automatic bit at(input int f); return frame >= f && frame < f + 8; endfunction
  wire  vf_up   = vfmenu && (at(420) || at(440) || at(460) || at(480) || at(500));
  wire  vf_down = vfmenu && (at(600) || at(620));
  wire  vf_b1   = vfmenu && (at(530) || at(700));
`ifdef M1_SOUND_M68U
`ifndef NO_SOUND
  // every access of the sound CPU to its devices (C00000 and above, below F00000), to compare
  // with MAME's (build/m68ref*/dev.txt): build/sim/m1sys/snd_dev.txt, "W|R address data"
  int fd_sdev;
  logic sas_d = 1'b0;
  initial fd_sdev = $fopen("build/sim/m1sys/snd_dev.txt", "w");
  always @(posedge clk_40) begin
    sas_d <= dut.snd.sound.as && !dut.snd.sound.dtackn;
    if (dut.snd.sound.as && !dut.snd.sound.dtackn && !sas_d && dut.snd.sound.addr[23:20] >= 4'hC && dut.snd.sound.addr[23:20] != 4'hF)
      $fwrite(fd_sdev, "%s %06X %04X\n", dut.snd.sound.rwn ? "R" : "W", dut.snd.sound.addr, dut.snd.sound.rwn ? dut.snd.sound.iedb : dut.snd.sound.oedb);
  end
  // +sndpc: the sound CPU's instruction addresses (the board's dbg_pc) to build/sim/m1sys/snd_pc.txt
  int fd_spc; bit sndpc; logic [31:0] spc_d = '0;
  initial begin sndpc = $test$plusargs("sndpc"); if (sndpc) fd_spc = $fopen("build/sim/m1sys/snd_pc.txt", "w"); end
  always @(posedge clk_40) if (sndpc) begin
    spc_d <= dut.snd.sound.dbg_pc;
    if (dut.snd.sound.dbg_pc != spc_d) $fwrite(fd_spc, "%06X\n", dut.snd.sound.dbg_pc[23:0]);
  end
  // +sndpc: also the serial port's events
  logic urx_d = 1'b0; logic [2:0] uipl_d = 3'b111;
  always @(posedge clk_40) if (sndpc) begin
    urx_d <= dut.snd.sound.u_uart.rxrdy; uipl_d <= dut.snd.sound.ipl_n;
    if (dut.snd.sound.u_uart.rx_ack) $display("uart: byte %02x taken, cmd %02x, at %0d", dut.snd.sound.u_uart.rx_data, dut.snd.sound.u_uart.cmd_r, pcm_clk);
    if (dut.snd.sound.u_uart.rd_data) $display("uart: data read at %0d (addr %06x)", pcm_clk, dut.snd.sound.addr);
    if (dut.snd.sound.u_uart.wr_ctrl) $display("uart: control <- %02x at %0d", dut.snd.sound.oedb[7:0], pcm_clk);
    if (dut.snd.sound.u_uart.rxrdy != urx_d) $display("uart: rxrdy %0d at %0d", dut.snd.sound.u_uart.rxrdy, pcm_clk);
    if (dut.snd.sound.ipl_n != uipl_d) $display("ipl_n %b at %0d", dut.snd.sound.ipl_n, pcm_clk);
  end
  // the sound CPU met an instruction without microprogram
  logic strap_d = 1'b0;
  always @(posedge clk_40) begin
    strap_d <= dut.snd.sound.u_cpu.dbg_trap;
    if (dut.snd.sound.u_cpu.dbg_trap && !strap_d)
      $display("SOUND TRAP: m68u stopped, ird %04x, frame %0d", dut.snd.sound.u_cpu.ird, frame);
  end
`endif
`endif
  bit   snd_big;                        // +sndbig: two sound program ROMs, 4 MB of samples a chip
  initial snd_big = $test$plusargs("sndbig");
  string img_name;
  initial fast60 = $test$plusargs("fast60");
  m1_sys #(.SOUND(SOUND_BIT), .SND_SRAM(SRAM_BIT)) dut (
    .sram_a, .sram_dq_out, .sram_dq_oe, .sram_dq_in, .sram_oe_n, .sram_we_n, .snd_rom_ok,
    .vclr(1'b0), .snd_big(snd_big), .dsb_on($test$plusargs("dsb")), .io2($test$plusargs("io2")), .g3d_p0free(p0free),      // the game from the image, without the loader (sim/boot)
    .clk, .rst, .rst_vt, .clk_40, .clk_tgp, .vb_hold_off($test$plusargs("nohold")), .dbg_vbhold(), .mem_valid, .mem_ready, .mem_write, .mem_addr, .mem_wdata, .mem_mask, .mem_tag,
    .mem_rvalid, .mem_rdata, .mem_rtag,
    .fast60(fast60), .ce_pix, .vid_rgb, .vid_hs, .vid_vs, .vid_hb, .vid_vb,
    .tgp_cmd(tgp_cmd), .io_init(io_init),
    .in0({3'h7, !(start_now || k_s), !(keys_on && tk_svc), !(test_now || (keys_on && tk_test)), 1'b1, !coin_now}), .in1({2'b11, !vf_up, !vf_down, 3'b111, !vf_b1}), .in2(8'hff), .adc3(8'h00), .adc4(8'hff), .adc5(8'hff), .adc_wheel(8'h80), .adc_accel(wwin ? 8'h80 : race && frame >= 1300 ? 8'hff : 8'h00), .adc_brake(wwin ? 8'hC0 : 8'h00),
    .snd_l, .snd_r, .au_take(au_take),
    .p_valid, .p_ready, .p_write, .p_addr, .p_len, .p_bskip, .p_take, .p_wdata, .p_rvalid, .p_rdata,
    .g3d_pictures, .g3d_flags,
    .dbg_pc, .dbg_trap
  );

  // the test switch and SERVICE as the Pocket makes them from the keys (+keys)
  logic tk_vb_d = 1'b1, tk_in_d = 1'b0, tk_test_d = 1'b0, tk_svc_d = 1'b0, tk_busy_d = 1'b0;
  int   tk_cmds = 0, tk_cmds_all = 0;
  m1_testkey testkey (.clk, .rst, .tick(vid_vb && !tk_vb_d), .busy(tgp_cmd), .boot(io_init), .layer(!$test$plusargs("keyracing")),
                      .k_a, .k_b, .start(start_now || k_s), .menu(k_m),
                      .test_sw(tk_test), .inmenu(tk_in), .service(tk_svc));
  always @(posedge clk) begin
    tk_vb_d <= vid_vb;
    if (keys_on && !rst) begin
      tk_in_d <= tk_in; tk_test_d <= tk_test; tk_svc_d <= tk_svc;
      if (tk_in != tk_in_d)     $display("frame %0d: the keys take the game for %s its test menu", frame, tk_in ? "IN" : "OUT OF");
      if (tk_test != tk_test_d) $display("frame %0d: test switch %0d", frame, tk_test);
      if (tk_svc != tk_svc_d)   $display("frame %0d: SERVICE %0d", frame, tk_svc);
      if (tgp_cmd) begin tk_cmds <= tk_cmds + 1; tk_cmds_all <= tk_cmds_all + 1; end
      if (io_init) $display("frame %0d: the game sets up the I/O board (it starts)", frame);
      if (tgp_cmd && !kp_go) begin
        kp_go = 1'b1; kp_base = frame - kp_sync;
        $display("frame %0d: the first coprocessor command - the keys' frame %0d (their frames are %0d later here)", frame, kp_sync, kp_base);
      end
      if (vid_vb && !tk_vb_d) begin
        tk_busy_d <= tk_cmds != 0;
        if ((tk_cmds != 0) != tk_busy_d || (tk_cmds != 0 && tk_cmds < 200))
          $display("frame %0d: %0d coprocessor command words in this frame (%0d so far)", frame, tk_cmds, tk_cmds_all);
        tk_cmds <= tgp_cmd ? 1 : 0;
      end
    end
  end

  // ------------------------------------------------------------ the memory
  logic [7:0] mem [0:SIZE-1];
  int         lat = 6, cnt = 0;
  bit         busy = 1'b0;
  logic [25:0] ja;
  logic [2:0]  jt;
  // +cheat=FILE: the core menu's cheats (rtl/m1/m1_cheat.sv with a rules file of tools/cheats.py) at the memory's
  // port as rtl/m1/m1_pocket.sv has them: during a pass the system gets no job. +cheatset=HEX (default 1): the
  // cheats that are on from frame +cheaton=N (default 1) until +cheatoff=M (default: for good).
  logic        ch_hold, ch_job, ch_clear = 1'b0, ch_cfg_we = 1'b0, ch_vb_d = 1'b1;
  logic [21:0] ch_addr;
  logic [31:0] ch_wdata, ch_cfg_d;
  logic [3:0]  ch_mask;
  logic [6:0]  ch_cfg_a;
  logic [15:0] ch_en = 16'd0;
  int          ch_set = 1, ch_on = 1, ch_off = 0, ch_writes = 0;
  bit          ch_have = 1'b0;
  m1_cheat cheat (
    .clk, .rst, .clear(ch_clear), .cfg_we(ch_cfg_we), .cfg_addr(ch_cfg_a), .cfg_data(ch_cfg_d),
    .enable(ch_en), .tick(vid_vb && !ch_vb_d), .hold(ch_hold),
    .job_valid(ch_job), .job_ready(!busy), .job_addr(ch_addr), .job_wdata(ch_wdata), .job_mask(ch_mask));
  always @(posedge clk) begin
    ch_vb_d <= vid_vb;
    ch_en   <= (ch_have && frame + 1 >= ch_on && (ch_off == 0 || frame + 1 < ch_off)) ? 16'(ch_set) : 16'd0;
    if (ch_job && !busy) begin
      ch_writes <= ch_writes + 1;
      for (int i = 0; i < 4; i++) if (ch_mask[i]) mem[{2'b00, ch_addr, 2'b00} + i] <= ch_wdata[8*i +: 8];
    end
  end
  assign mem_ready = !busy && !ch_hold;
  // +pclog=N: from frame N on, every change of the V60's instruction address -> build/sim/m1sys/pclog.txt
  // ("<frame> <pc>"), to lay beside MAME's trace of the same frames (build/pc_trace.lua)
  int pclog = 0, pcfd = 0;
  logic [31:0] pclast = 32'hFFFFFFFF;
  string pctag = "";
  initial begin
    void'($value$plusargs("tag=%s", pctag));
    if ($value$plusargs("pclog=%d", pclog)) pcfd = $fopen({"build/sim/m1sys/pclog", pctag, ".txt"}, "w");
  end
  // the blanking interrupt held back for string instructions (m1_sys vb_hold): when, and how long
  int vbh_t0 = 0;
  always @(posedge clk) if (!rst) begin
    if (dut.vblank_irq && (dut.vb_big || dut.vb_hold)) begin
      if (!dut.vb_hold)
        vbh_t0 <= clocks;
      $display("VBHOLD frame %0d: %0d clocks in string instructions, pc %06x%s", frame + 1, dut.s_debt, dbg_pc[23:0], dut.vb_hold ? " (still holding: none raised)" : "");
    end
    if (dut.vb_rise && dut.vb_hold) $display("VBHOLD raised after %0d clocks, pc %06x", clocks - vbh_t0, dbg_pc[23:0]);
  end
  int pclogto = 1 << 30;      // +pclogto=M: up to frame M
  initial void'($value$plusargs("pclogto=%d", pclogto));
  always @(posedge clk) if (pclog != 0 && frame + 1 >= pclog && frame + 1 <= pclogto && dbg_pc != pclast) begin
    pclast <= dbg_pc;
    $fwrite(pcfd, "%0d %06x %0d\n", frame + 1, dbg_pc[23:0], clocks);
  end
  // +hangat=N: the system bus as frame N begins, and every V60 bus request over the frame before (where the
  // V60 waits when it hangs: the request it has out, the state of m1_sys's bus sequencer)
  int hangat = 0;
  initial void'($value$plusargs("hangat=%d", hangat));
  logic hang_vb = 1'b1;
  int   hang_n = 0;
  always @(posedge clk) if (hangat != 0) begin
    hang_vb <= vid_vb;
    if (frame + 1 == hangat - 1 && dut.bus_req && hang_n < 40 && dut.st == 3'd0) begin
      hang_n <= hang_n + 1;
      $display("HANG req %s %s %06x (code %0d) pc %06x", dut.bus_we ? "W" : "R", dut.bus_io ? "io " : "mem", {dut.bus_addr[21:0], 2'b00}, dut.bus_code, dbg_pc[23:0]);
    end
    if (vid_vb && !hang_vb && frame + 1 == hangat)
      $display("HANG at frame %0d: req %0d we %0d io %0d addr %06x st %0d ack %0d pc %06x", frame + 1, dut.bus_req, dut.bus_we, dut.bus_io,
               {dut.bus_addr[21:0], 2'b00}, dut.st, dut.bus_ack, dbg_pc[23:0]);
  end
  always @(posedge clk) begin
    mem_rvalid <= 1'b0;
    if (mem_valid && mem_ready) begin
      ja = {mem_addr, 2'b00};
      if (ja + 3 >= SIZE) begin
        $display("FAIL memory job beyond the image: %07x", ja);
        $finish;
      end
      if (mem_write) begin
        for (int i = 0; i < 4; i++) if (mem_mask[i]) mem[ja + i] <= mem_wdata[8*i +: 8];
      end else begin
        busy <= 1'b1;
        jt   <= mem_tag;
        cnt  <= lat;
      end
    end
    if (busy) begin
      cnt <= cnt - 1;
      if (cnt <= 1) begin
        busy       <= 1'b0;
        mem_rvalid <= 1'b1;
        mem_rtag   <= jt;
        mem_rdata  <= {mem[ja + 3], mem[ja + 2], mem[ja + 1], mem[ja]};
      end
    end
  end

  // ------------------------------------------------------------ the PSRAMs
`ifdef REAL_PSRAM
  // REAL_PSRAM: the Pocket's controllers (rtl/psram/psram_burst.sv) against the chip model of
  // sim/psram, the polygon ROM put into PSRAM 0's model before the system leaves reset (on the
  // Pocket psram_copy does that); PSRAM 1 starts with the model's power-up pattern
  logic       ps_rst = 1'b1;
  logic [1:0] ps_init;
  for (genvar k = 0; k < 2; k++) begin : ps
    logic        ck_en, dq_oe, adv_n, cre, ce0_n, ce1_n, oe_n, we_n, ub_n, lb_n;
    logic [21:16] a;
    logic [15:0] dq_out, dq_h, dq_l;
    psram_burst ctl (
      .clk, .rst(ps_rst), .park(1'b0), .init_done(ps_init[k]), .parked(), .cap(3'd1), .wr_adj(2'd0),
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
`else
  // one job at a time each; a write's words are taken one every second clock from the third, a
  // read's words come one every second clock from the ninth
  int          pc [2] = '{0, 0}, pn [2] = '{0, 0};
  bit          pb [2] = '{0, 0}, pw [2] = '{0, 0};
  logic [25:0] pa [2];
  localparam logic [25:0] PBASE [2] = '{26'h1C00000, 26'h0};
  logic [3:0] phs [2];
  logic [7:0] pmem1 [0:(1<<24)-1];       // PSRAM 1 (the 3D work memory, its own 16 MB)
  // PSRAM 0's last 4 MB when the 3D layer uses them (+p0free): its own bytes - in the image that part of the
  // SDRAM holds the music board's stream, which the chip's copy may overwrite, not this
  logic [7:0] pmem0h [0:(1<<22)-1];
  wire        p0h = p0free && pa[0] - PBASE[0] >= 26'hC00000;
  always_comb for (int k = 0; k < 2; k++) p_ready[k] = !pb[k];
  always @(posedge clk) begin
    for (int k = 0; k < 2; k++) begin
      p_take[k] <= 1'b0;
      p_rvalid[k] <= 1'b0;
      if (p_valid[k] && p_ready[k]) begin
        pb[k] <= 1'b1; pw[k] <= p_write[k]; pn[k] <= p_len[k]; phs[k] <= p_bskip[k];
        pa[k] <= PBASE[k] + {p_addr[k], 2'b00};
        pc[k] <= p_write[k] ? 2 : 9;
      end else if (pb[k]) begin
        if (pc[k] > 1) pc[k] <= pc[k] - 1;
        else if (pn[k] == 0) pb[k] <= 1'b0;
        else if (!p_take[k] && !p_rvalid[k]) begin
          if (pw[k]) begin
            p_take[k] <= 1'b1;
            for (int i = 0; i < 4; i++)
              if (phs[k][i]) ; else if (k == 1) pmem1[pa[k][23:0] + i] <= p_wdata[k][8*i +: 8];
              else if (p0h) pmem0h[pa[k][21:0] + i] <= p_wdata[k][8*i +: 8]; else mem[pa[k] + i] <= p_wdata[k][8*i +: 8];
          end else begin
            p_rvalid[k] <= 1'b1;
            p_rdata[k] <= k == 1 ? {pmem1[pa[k][23:0] + 3], pmem1[pa[k][23:0] + 2], pmem1[pa[k][23:0] + 1], pmem1[pa[k][23:0]]}
                                 : p0h ? {pmem0h[pa[k][21:0] + 3], pmem0h[pa[k][21:0] + 2], pmem0h[pa[k][21:0] + 1], pmem0h[pa[k][21:0]]}
                                 : {mem[pa[k] + 3], mem[pa[k] + 2], mem[pa[k] + 1], mem[pa[k]]};
          end
          pa[k] <= pa[k] + 26'd4;
          pn[k] <= pn[k] - 1;
        end
      end
    end
  end
`endif

  // ------------------------------------------------------------ the screen
  localparam int W = 496, H = 384;
  logic [23:0] pic [0:W*H-1];
  int   px = 0, frames = 240, every = 0, first = 0;   // +first=N: write no frame before N
  logic vb_d = 1'b0;
  longint clocks = 0;
  int     g3d_restarts = 0;
  // +seqlog=N: the 3D sequencer's events from frame N on
  int seqlog = 0;
  initial void'($value$plusargs("seqlog=%d", seqlog));
  logic [6:0] sq_d;
  always @(posedge clk) if (seqlog != 0 && frame >= seqlog) begin
    sq_d <= {1'b0, dut.g3d.chain.qa} + {dut.g3d.chain.qb, 3'b0};
    if (dut.g3d.chain.vb || dut.g3d.chain.vd || dut.g3d.chain.flip || ({1'b0, dut.g3d.chain.qa} + {dut.g3d.chain.qb, 3'b0}) != sq_d)
      $display("SEQ f%0d c%0d: vb %0d vd %0d flip %0d list1 %0d | q %0d->%0d req %0d pend %0d p_age %0d show %0d build %0d",
               frame, clocks, dut.g3d.chain.vb, dut.g3d.chain.vd, dut.g3d.chain.flip, dut.g3d.chain.list1,
               sq_d, {dut.g3d.chain.qb, dut.g3d.chain.qa}, dut.g3d.chain.req, dut.g3d.chain.pend, dut.g3d.chain.p_age,
               dut.g3d.chain.show_pic, dut.g3d.chain.build_pic);
  end
  // the last 16 jobs on PSRAM 1 (for the hang report)
  longint p1_t [16];
  bit     p1_w [16];
  logic [21:0] p1_a [16];
  int     p1_l [16], p1_d [16];
  int     p1_n = 0;
  always @(posedge clk) begin
    if (p_valid[1] && p_ready[1]) begin
      p1_t[p1_n] <= clocks; p1_w[p1_n] <= p_write[1]; p1_a[p1_n] <= p_addr[1]; p1_l[p1_n] <= p_len[1];
      p1_d[p1_n] <= 0;
      p1_n <= (p1_n + 1) % 16;
    end
    if (p_rvalid[1]) p1_d[(p1_n + 15) % 16] <= p1_d[(p1_n + 15) % 16] + 1;
  end
  // the 3D chain busy for more than three frames: its blocks' states, once
  longint g3d_busy_for = 0;
  bit     g3d_reported = 1'b0;
  always @(posedge clk) begin
    g3d_busy_for <= dut.g3d.chain.busy ? g3d_busy_for + 1 : 0;
    if (g3d_busy_for == 4000000 && !g3d_reported) begin
      g3d_reported <= 1'b1;
      $display("3D HANG at frame %0d: sequencer %0d, A busy %0d, walker state %0d pend %0d/%0d sbusy %b wslot %b rslot %b",
               frame, {dut.g3d.chain.qb, dut.g3d.chain.qa}, dut.g3d.chain.a_busy, dut.g3d.chain.geo.walker.s,
               dut.g3d.chain.geo.walker.pend[0], dut.g3d.chain.geo.walker.pend[1], dut.g3d.chain.geo.walker.sbusy,
               dut.g3d.chain.geo.walker.wslot, dut.g3d.chain.geo.walker.rslot);
      $display("  engines upc %0d %0d, ports %0d %0d; sortedge ms %0d uaddr %0d spec %0d f_run %0d tg_cnt %0d ej_v %0d sv %b",
               dut.g3d.chain.geo.eng[0].engine.upc, dut.g3d.chain.geo.eng[1].engine.upc,
               dut.g3d.chain.geo.eng[0].port.mk, dut.g3d.chain.geo.eng[1].port.mk,
               dut.g3d.chain.sortedge.ms, dut.g3d.chain.sortedge.raddr, dut.g3d.chain.sortedge.x_spec,
               dut.g3d.chain.sortedge.f_run, dut.g3d.chain.sortedge.tg_cnt, dut.g3d.chain.sortedge.ej_v,
               dut.g3d.chain.sortedge.sv);
      $display("  arbiter busy %b sent %b own %h left %h cwait %b orphan %b; clients valid %b; n_grp %0d n_seg %0d",
               dut.g3d.arb.busy, dut.g3d.arb.sent, dut.g3d.arb.own, dut.g3d.arb.left, dut.g3d.arb.cwait,
               dut.g3d.arb.orphan, dut.g3d.arb.c_valid, dut.g3d.chain.ngrp_q, dut.g3d.chain.geo.n_seg);
`ifndef REAL_PSRAM
      $display("  PSRAM 1 model: busy %0d write %0d words left %0d wait %0d; p_valid %b p_ready %b p_len %0d",
               pb[1], pw[1], pn[1], pc[1], p_valid, p_ready, p_len[1]);
`endif
      $display("  row fill: state %0d r_pend %b r_blk %h %h q_cnt %0d %0d q_room %0d %0d cur %h nblk %0d fr %0d",
               dut.g3d.chain.fill.st, dut.g3d.chain.fill.r_pend, dut.g3d.chain.fill.r_blk[0], dut.g3d.chain.fill.r_blk[1],
               dut.g3d.chain.fill.q_cnt[0], dut.g3d.chain.fill.q_cnt[1], dut.g3d.chain.fill.q_room[0],
               dut.g3d.chain.fill.q_room[1], dut.g3d.chain.fill.cur, dut.g3d.chain.fill.nblk, dut.g3d.chain.fill.fr);
      for (int i = 0; i < 16; i++) begin
        int j;
        j = (p1_n + i) % 16;
        $display("  PSRAM 1 job %0d clocks ago: %s addr %06x len %0d, words delivered %0d",
                 clocks - p1_t[j], p1_w[j] ? "write" : "read ", p1_a[j], p1_l[j], p1_d[j]);
      end
    end
  end
  logic   crst_d = 1'b0;
  int     g3d_missed = 0, g3d_specs = 0, g3d_pct_max = 0;
  always @(posedge clk) begin
    crst_d <= 1'b0;
    // the overlay's numbers: pictures not finished at their vd, the largest share of the budget
    if (dut.g3d.chain.missed) g3d_missed <= g3d_missed + 1;
    if (dut.g3d.chain.a_start) g3d_specs <= g3d_specs + 1;     // (now: every start)
    if (dut.g3d.chain.work_valid && dut.g3d.chain.budget_clocks != 0 &&
        int'(dut.g3d.chain.work_clocks) * 100 / int'(dut.g3d.chain.budget_clocks) > g3d_pct_max)
      g3d_pct_max <= int'(dut.g3d.chain.work_clocks) * 100 / int'(dut.g3d.chain.budget_clocks);
  end

  // +evlog=N: from frame N on, one line at each vd with the 3D layer's inputs and events in the frame before
  // it, in clocks from the previous vd: display list writes (count, first, last), palette writes, the
  // flip, the vb, speculative starts, stage A restarts, recolourings, vb restarts, the pictures that
  // were finished (work / budget clocks, when), and the pictures D took or missed at this vd
  int     evlog = -1;
  initial void'($value$plusargs("evlog=%d", evlog));
  longint ev_t = 0;
  int     ev_l0n = 0, ev_l0a = -1, ev_l0b = -1, ev_l1n = 0, ev_l1a = -1, ev_l1b = -1;
  int     ev_pn = 0, ev_pa = -1, ev_pb = -1, ev_fl = -1, ev_vb = -1, ev_sp = 0, ev_spt = -1;
  int     ev_rc = 0, ev_rct = -1, ev_vbr = 0, ev_ar = 0, ev_mis = 0, ev_tak = 0;
  string  ev_pics = "";
  logic   ev_ar_d = 1'b0;
  always @(posedge clk) if (evlog >= 0) begin
    ev_t <= ev_t + 1;
    ev_ar_d <= 1'b0;
    if (dut.g3d.chain.lw0) begin if (ev_l0n == 0) ev_l0a <= int'(ev_t); ev_l0b <= int'(ev_t); ev_l0n <= ev_l0n + 1; end
    if (dut.g3d.chain.lw1) begin if (ev_l1n == 0) ev_l1a <= int'(ev_t); ev_l1b <= int'(ev_t); ev_l1n <= ev_l1n + 1; end
    if (dut.g3d.chain.pal_we && (dut.g3d.chain.pal_idx == 13'd0 || dut.g3d.chain.pal_idx[12:10] == 3'b100)) begin
      if (ev_pn == 0) ev_pa <= int'(ev_t); ev_pb <= int'(ev_t); ev_pn <= ev_pn + 1;
    end
    if (dut.g3d.chain.flip) ev_fl <= int'(ev_t);
    if (dut.g3d.chain.vb) ev_vb <= int'(ev_t);
    if (dut.g3d.chain.a_start) begin ev_sp <= ev_sp + 1; ev_spt <= int'(ev_t); end
    if (dut.g3d.chain.vb_restart) ev_vbr <= ev_vbr + 1;
    if (dut.g3d.chain.missed) ev_mis <= ev_mis + 1;
    if (dut.g3d.chain.taken) ev_tak <= ev_tak + 1;
    if (dut.g3d.chain.work_valid)
      ev_pics = {ev_pics, $sformatf(" [%0d/%0d @%0d]", dut.g3d.chain.work_clocks, dut.g3d.chain.budget_clocks, ev_t)};
    if (dut.g3d.chain.vd) begin
      if (frame >= evlog)
        $display("ev %0d odd %0d list1 %0d | l0 %0d,%0d,%0d l1 %0d,%0d,%0d pal %0d,%0d,%0d | flip %0d vb %0d | spec %0d@%0d arst %0d rc %0d@%0d vbr %0d | done%s | took %0d missed %0d | qa %0d qb %0d loc %0d pend %0d early %0d",
                 frame, dut.g3d.chain.odd, dut.g3d.chain.list1, ev_l0n, ev_l0a, ev_l0b, ev_l1n, ev_l1a, ev_l1b,
                 ev_pn, ev_pa, ev_pb, ev_fl, ev_vb, ev_sp, ev_spt, ev_ar, ev_rc, ev_rct, ev_vbr, ev_pics, ev_tak, ev_mis,
                 dut.g3d.chain.qa, dut.g3d.chain.qb, dut.g3d.chain.req, dut.g3d.chain.pend, 1'b0);
      ev_t <= 0; ev_l0n <= 0; ev_l0a <= -1; ev_l0b <= -1; ev_l1n <= 0; ev_l1a <= -1; ev_l1b <= -1;
      ev_pn <= 0; ev_pa <= -1; ev_pb <= -1; ev_fl <= -1; ev_vb <= -1; ev_sp <= 0; ev_spt <= -1;
      ev_rc <= 0; ev_rct <= -1; ev_vbr <= 0; ev_ar <= 0; ev_mis <= 0; ev_tak <= 0;
      ev_pics = "";
    end
  end

  string out_tag = "";               // +tag=X: frames and 3D dots as frame_X<n>.ppm, g3d_X<n>.txt
  task automatic write_ppm(input int n);
    int fd;
    fd = $fopen($sformatf("build/sim/m1sys/frame_%s%0d.ppm", out_tag, n), "wb");
    $fwrite(fd, "P6\n%0d %0d\n255\n", W, H);
    for (int i = 0; i < W * H; i++) $fwrite(fd, "%c%c%c", pic[i][23:16], pic[i][15:8], pic[i][7:0]);
    $fclose(fd);
    fd = $fopen($sformatf("build/sim/m1sys/g3d_%s%0d.txt", out_tag, n), "w");
    for (int i = 0; i < W * H; i++) $fwrite(fd, "%07x\n", pic3d[i]);
    $fclose(fd);
  endtask

  task automatic write_rams;
    int fd;
    fd = $fopen("build/sim/m1sys/tile.bin", "wb");
    for (int i = 0; i < 32768; i++) $fwrite(fd, "%c%c", dut.lane[0].tile.m[i], dut.lane[1].tile.m[i]);
    $fclose(fd);
    fd = $fopen("build/sim/m1sys/pal.bin", "wb");
    for (int i = 0; i < 8192; i++) $fwrite(fd, "%c%c", dut.lane[0].pal.m[i], dut.lane[1].pal.m[i]);
    $fclose(fd);
    fd = $fopen("build/sim/m1sys/mem.bin", "wb");
    for (int i = 0; i < 'h1000000; i++) $fwrite(fd, "%c", mem[i]);
    $fclose(fd);
  endtask

  // memory jobs per requester (tags of m1_sys: 0 2D characters, 1 V60, 2 I/O board, 3 TGP,
  // 4 sound), counted over the 20 frames before each frame report
  longint jr [8], jw [8];
  always @(posedge clk) if (!rst && mem_valid && mem_ready) begin
    if (mem_write) jw[mem_tag] = jw[mem_tag] + 1;
    else           jr[mem_tag] = jr[mem_tag] + 1;
  end

  always @(posedge clk) if (!rst) begin
    clocks <= clocks + 1;
    if (ce_pix) begin
      vb_d <= vid_vb;
      if (!vid_hb && !vid_vb && px < W * H) begin
        pic[px] <= vid_rgb;
        px <= px + 1;
      end
      if (vid_vb && !vb_d) begin                   // a picture is complete
        frame <= frame + 1;
        px <= 0;
        if ((frame + 1) % 20 == 0)
          begin
`ifndef NO_SOUND
            // the PCM chips' rate buffers: values missing when the output wanted one (heard as crackle), fill
            $display("  pcm buffers: underruns %0d and %0d, levels %0d and %0d", dut.snd.sound.u_rate1.dbg_underruns,
                     dut.snd.sound.u_rate2.dbg_underruns, dut.snd.sound.u_rate1.dbg_level, dut.snd.sound.u_rate2.dbg_level);
`endif
            $display("frame %0d, V60 at %06x, %0d clocks, 3D pictures %0d, restarts %0d, flags %03b, late %0d, max %0d %%, spec starts %0d", frame + 1,
                     dbg_pc[23:0], clocks, g3d_pictures, g3d_restarts, g3d_flags, g3d_missed, g3d_pct_max, g3d_specs);
            $display("  jobs read/write: chr %0d/%0d v60 %0d/%0d iob %0d/%0d tgp %0d/%0d snd %0d/%0d",
                     jr[0], jw[0], jr[1], jw[1], jr[2], jw[2], jr[3], jw[3], jr[4], jw[4]);
            for (int i = 0; i < 8; i++) begin jr[i] = 0; jw[i] = 0; end
          end
        if (px != W * H) $display("frame %0d has %0d dots", frame + 1, px);
        if ((every != 0 && (frame + 1) % every == 0 && frame + 1 >= first) || frame + 1 == frames) write_ppm(frame + 1);
        if (frame + 1 == frames) begin
          write_rams();
`ifdef M1_LOG
          // the recorder's ring (byte 2F00000, 1 MB), as the Pocket writes the "Log" save file
          begin
            int fl;
            fl = $fopen($sformatf("build/sim/m1sys/log_%s.bin", out_tag), "wb");
            for (int i = 'h2F00000; i < 'h3000000; i++) $fwrite(fl, "%c", mem[i]);
            $fclose(fl);
          end
`endif
          if (ch_have) $display("cheats: %0d writes", ch_writes);
`ifndef REAL_PSRAM
          // +listhead: the first 16 words of both display lists, in the SDRAM (where the V60 writes them) and in
          // PSRAM 1's mirror the 3D layer reads (g3d_mem: list word k at PSRAM 1 word 140000 + k)
          if ($test$plusargs("listhead"))
            for (int l = 0; l < 2; l++)
              for (int k = 0; k < 16; k++) begin
                int sa, pa;
                sa = 'h600000 + l * 'h10000 + 4 * k;
                pa = 'h500000 + l * 'h10000 + 4 * k;
                $display("list %0d word %2d: SDRAM %02x%02x%02x%02x  PSRAM 1 %02x%02x%02x%02x%s", l, k,
                         mem[sa + 3], mem[sa + 2], mem[sa + 1], mem[sa], pmem1[pa + 3], pmem1[pa + 2], pmem1[pa + 1], pmem1[pa],
                         {mem[sa + 3], mem[sa + 2], mem[sa + 1], mem[sa]} == {pmem1[pa + 3], pmem1[pa + 2], pmem1[pa + 1], pmem1[pa]} ? "" : "  <- DIFFERENT");
              end
`endif
          $display("stopped after frame %0d, V60 at %06x", frame + 1, dbg_pc[23:0]);
          $finish;
        end
      end
    end
    if (dbg_trap) begin
      $display("TRAP: v60u has no microprogram for opcode %02x (at %06x), frame %0d",
               dut.cpu.opc, dbg_pc[23:0], frame);
      $finish;
    end
  end

  // every half word the V60 takes from the result FIFO, for tools/fifo_cmp.py
  int fd_pop;
  always @(posedge clk) if (!rst && dut.dbg_pop)
    $fwrite(fd_pop, "%0d %04x\n", dut.da[1], dut.cop_q);

  // +iobgap=N: from frame N on a line a frame - how long the last place but one in the memory's order (the I/O
  // board's user, through which the music board reads its stream) found no free turn, and, with the music board,
  // the pairs its player wanted and did not get while music plays (2026-12-02: music dropouts in a heavy scene)
  int   gap_from = 0;
  initial void'($value$plusargs("iobgap=%d", gap_from));
  int   g_len = 0, g_max = 0, g_tgp = 0, g_cpu = 0, g_mt = 0, g_mc = 0, g_n05 = 0, g_n1 = 0, g_n2 = 0, g_n5 = 0, g_fr = -1;
  int   d_under = 0, d_pairs = 0;
`ifdef M1_IO_Z80U
  always @(posedge clk) if (gap_from != 0 && dut.music.dsb.rs == 5'd20 && dut.music.dsb.ph != 2'd0 && dut.music.dsb.mp_state != 2'd0) begin
    d_pairs = d_pairs + 1;
    if (dut.music.dsb.q_count == 0) d_under = d_under + 1;
  end
`endif
  always @(posedge clk) if (gap_from != 0) begin
    if (dut.mem_ready && !(dut.want_vid || dut.want_tgp || dut.want_snd || dut.want_log || dut.want_cpu)) begin
      if (g_len > g_max) begin g_max = g_len; g_mt = g_tgp; g_mc = g_cpu; end
      if (g_len > 37125) g_n05 = g_n05 + 1;
      if (g_len > 74250) g_n1 = g_n1 + 1;
      if (g_len > 148500) g_n2 = g_n2 + 1;
      if (g_len > 371250) g_n5 = g_n5 + 1;
      g_len = 0; g_tgp = 0; g_cpu = 0;
    end else begin
      g_len = g_len + 1;
      if (dut.want_tgp) g_tgp = g_tgp + 1; else if (dut.want_cpu) g_cpu = g_cpu + 1;
    end
    if (frame != g_fr) begin
      if (frame >= gap_from)
        $display("IOBGAP frame %0d: longest wait %0d clocks (the coprocessor asking in %0d, the V60 in %0d), waits over 0.5/1/2/5 ms: %0d %0d %0d %0d; music: %0d pairs wanted, %0d missing",
                 g_fr, g_max, g_mt, g_mc, g_n05, g_n1, g_n2, g_n5, d_pairs, d_under);
      g_fr = frame; g_max = 0; g_n05 = 0; g_n1 = 0; g_n2 = 0; g_n5 = 0; d_pairs = 0; d_under = 0;
    end
  end

  // +dsblog: what the music board's Z80 writes to its ports and reads from its receiver (needs IOZ80U=1)
`ifdef M1_IO_Z80U
  always @(posedge clk) if (!rst && $test$plusargs("dsblog")) begin
    if (dut.music.dsb.io_w && dut.music.dsb.wa[7:0] != 8'hE8)
      $display("dsb frame %0d: port %02x <- %02x", frame, dut.music.dsb.wa[7:0], dut.music.dsb.wd);
    if (dut.music.dsb.f0_pend && dut.music.dsb.ctx && !dut.music.dsb.mreq_n)
      $display("dsb frame %0d: byte %02x read", frame, dut.music.dsb.rxd);
  end
`endif

  // the sound, sampled 48,000 times a second
  int fd_snd, s_acc = 0;
  logic au_take = 1'b0;                 // (the pair asked for now is written with the next request)
  always @(posedge clk_40) au_take <= !rst && s_acc + 48000 >= 40000000;
  always @(posedge clk_40) if (!rst) begin
    if (s_acc + 48000 >= 40000000) begin
      s_acc <= s_acc + 48000 - 40000000;
      $fwrite(fd_snd, "%c%c%c%c", snd_l[7:0], snd_l[15:8], snd_r[7:0], snd_r[15:8]);
    end else s_acc <= s_acc + 48000;
  end

  // every clock on which the sound program writes a MultiPCM register, and the two sample
  // banks, for sim/mpcm2/tb_mpcm2.sv: "clock chip addr data bank1 bank2", clocks of clk_40
  // counted from the end of the sound board's reset
  int fd_pcm;
  longint pcm_clk = 0;
`ifndef NO_SOUND
  always @(posedge clk_40) if (dut.snd.sound.rst_n) begin
    pcm_clk <= pcm_clk + 1;
    if (dut.snd.sound.u_pcm.cs1 && dut.snd.sound.u_pcm.we1)
      $fwrite(fd_pcm, "%0d 1 %0d %02x %0d %0d\n", pcm_clk, dut.snd.sound.u_pcm.addr1, dut.snd.sound.u_pcm.wdata1, dut.snd.sound.bank1, dut.snd.sound.bank2);
    if (dut.snd.sound.u_pcm.cs2 && dut.snd.sound.u_pcm.we2)
      $fwrite(fd_pcm, "%0d 2 %0d %02x %0d %0d\n", pcm_clk, dut.snd.sound.u_pcm.addr2, dut.snd.sound.u_pcm.wdata2, dut.snd.sound.bank1, dut.snd.sound.bank2);
  end
`endif

  // every byte the sound board's input FIFO takes from the V60's serial port, for
  // sim/m68u/tb_board2.sv: "clock byte", clocks of clk_40 counted from the end of the sound
  // board's reset (it does not depend on the board: also with NO_SOUND)
  int fd_rx;
  longint rx_clk = 0;
  always @(posedge clk_40) if (dut.rst40_n) begin
    rx_clk <= rx_clk + 1;
    if (dut.sb_tog_s[2] != dut.sb_tog_s[1]) $fwrite(fd_rx, "%0d %02x\n", rx_clk, dut.sb_data);
  end

  // the 3D layer's own dots, as the 2D layer takes them (the column of the dot)
  logic [24:0] pic3d [0:496*384-1];
  always @(posedge clk) if (!rst && ce_pix && dut.vpos < 10'd384 && dut.hpos < 10'd496)
    pic3d[dut.vpos * 496 + dut.hpos] <= {dut.poly_hit, dut.poly_rgb};

  string gdir;
  initial begin
    int fd, n;
    fd_pcm = $fopen("build/sim/m1sys/pcm_writes.txt", "w");
    fd_rx = $fopen("build/sim/m1sys/sound_rx.txt", "w");
    begin                                   // +snd=NAME: the sound file's name (default sound: sound.raw)
      string sn;
      if (!$value$plusargs("snd=%s", sn)) sn = "sound";
      fd_snd = $fopen($sformatf("build/sim/m1sys/%s.raw", sn), "wb");
    end
    void'($value$plusargs("coin=%d", coin));
    void'($value$plusargs("coin2=%d", coin2));
    fd_pop = $fopen("build/sim/m1sys/pops.txt", "w");
    void'($value$plusargs("frames=%d", frames));
    void'($value$plusargs("every=%d", every));
    void'($value$plusargs("first=%d", first));
    void'($value$plusargs("lat=%d", lat));
`ifdef M1_SOUND_M68U
`ifndef NO_SOUND
    $readmemh("rtl/m68u/m68u_um0.mem", dut.snd.sound.u_cpu.um0);
    $readmemh("rtl/m68u/m68u_um1.mem", dut.snd.sound.u_cpu.um1);
    $readmemh("rtl/m68u/m68u_um2.mem", dut.snd.sound.u_cpu.um2);
    $readmemh("rtl/m68u/m68u_um3.mem", dut.snd.sound.u_cpu.um3);
    $readmemh("rtl/m68u/m68u_sync.mem", dut.snd.sound.u_cpu.stab);
    $readmemh("rtl/m68u/m68u_dtab.mem", dut.snd.sound.u_cpu.dtab);
`endif
`endif
    $readmemh("rtl/v60u/um0.mem", dut.cpu.um0);
    $readmemh("rtl/v60u/um1.mem", dut.cpu.um1);
    $readmemh("rtl/v60u/um2.mem", dut.cpu.um2);
    $readmemh("rtl/v60u/um3.mem", dut.cpu.um3);
    $readmemh("rtl/v60u/optab.mem", dut.cpu.optab);
    $readmemh("rtl/v60u/rf.mem", dut.cpu.rfa);
    $readmemh("rtl/v60u/rf.mem", dut.cpu.rfb);
    // +geo=DIR: the geometry microprogram from DIR (default build/geo, tools/geo_ucode.py)
    if (!$value$plusargs("geo=%s", gdir)) gdir = "build/geo";
    $readmemh({gdir, "/geo_um.mem"}, dut.g3d.chain.geo.urom);
    $readmemh({gdir, "/rf.mem"}, dut.g3d.chain.geo.eng[0].engine.rfa);
    $readmemh({gdir, "/rf.mem"}, dut.g3d.chain.geo.eng[0].engine.rfb);
    $readmemh({gdir, "/rf.mem"}, dut.g3d.chain.geo.eng[1].engine.rfa);
    $readmemh({gdir, "/rf.mem"}, dut.g3d.chain.geo.eng[1].engine.rfb);
    $readmemh({gdir, "/g3d_div255.mem"}, dut.g3d.chain.geo.walker.div255);
    if (!$value$plusargs("img=%s", img_name)) img_name = "build/image/vr.img";    // +img=build/image/vf.img +sndbig: Virtua Fighter
    fd = $fopen(img_name, "rb");
    n = $fread(mem, fd);
    $fclose(fd);
    if (n < 'h2C00000) begin
      $display("FAIL %s: %0d bytes read", img_name, n);
      $finish;
    end
    void'($value$plusargs("tag=%s", out_tag));
    // +junk: the memory behind the image (colour RAM, light parameters, polygon RAM, ...) not
    // zero but random, as the Pocket's SDRAM is after power-up or another core
    // (+junkfrom=<hex> +junkto=<hex>: only that byte range)
    if ($test$plusargs("junk")) begin
      int jf, jt;
      jf = 'h2C00000; jt = SIZE;
      void'($value$plusargs("junkfrom=%h", jf));
      void'($value$plusargs("junkto=%h", jt));
      for (int i = jf; i < jt; i++) mem[i] = 8'($urandom);
`ifndef REAL_PSRAM
      for (int i = 0; i < (1 << 24); i++) pmem1[i] = (i >= 'h400000 && i < 'h680000) ? 8'd0 : 8'($urandom);
`endif
      $display("memory %07x-%07x filled with random bytes", jf, jt - 1);
    end
    repeat (100) @(posedge clk);     // (z80u's register file is set in reset: 27 clocks; the Pocket's resets are 255 and more)
`ifdef REAL_PSRAM
    ps_rst = 1'b0;
    while (ps_init != 2'b11) @(posedge clk);
    // ROM word i (image bytes 1C00000 + 4i) at the model's halfwords 2i (low) and 2i + 1
    for (int i = 0; i < 4194304; i++) begin
      ps[0].board.chip.mem[2 * i]     = {mem['h1C00000 + 4 * i + 1], mem['h1C00000 + 4 * i]};
      ps[0].board.chip.mem[2 * i + 1] = {mem['h1C00000 + 4 * i + 3], mem['h1C00000 + 4 * i + 2]};
    end
    $display("PSRAMs ready, ROM in PSRAM 0");
    // (the Pocket writes zeros over the colour RAM and the light parameters in PSRAM 1)
    for (int i = 'h200000; i < 'h340000; i++) ps[1].board.chip.mem[i] = 16'd0;
    // +junk1: PSRAM 1 (the 3D layer's work area) starts with random words, as on the Pocket
    if ($test$plusargs("junk1")) begin
      for (int i = 0; i < (1 << 23); i++) ps[1].board.chip.mem[i] = (i >= 'h200000 && i < 'h340000) ? 16'd0 : 16'($urandom);
      $display("PSRAM 1 filled with random words");
    end
`endif
    begin
      string cn;
      if ($value$plusargs("cheat=%s", cn)) begin
        logic [7:0] cf [0:511];
        int cfd, cnb;
        for (int i = 0; i < 512; i++) cf[i] = 8'd0;
        cfd = $fopen(cn, "rb");
        if (cfd == 0) begin $display("cannot open %s", cn); $finish; end
        cnb = $fread(cf, cfd);
        $fclose(cfd);
        void'($value$plusargs("cheatset=%h", ch_set));
        void'($value$plusargs("cheaton=%d", ch_on));
        void'($value$plusargs("cheatoff=%d", ch_off));
        for (int w = 0; w < (cnb + 3) / 4; w++) begin
          ch_cfg_we = 1'b1; ch_cfg_a = 7'(w); ch_cfg_d = {cf[4 * w + 3], cf[4 * w + 2], cf[4 * w + 1], cf[4 * w]};
          @(posedge clk);
        end
        ch_cfg_we = 1'b0;
        ch_have = 1'b1;
        $display("cheats: %0d bytes of rules, set %04x on from frame %0d", cnb, ch_set, ch_on);
      end
    end
    begin
      int late;
      late = 0;
      void'($value$plusargs("rstlate=%d", late));
      rst_vt = 1'b0;
      repeat (late) @(posedge clk);
      // as rtl/m1/m1_pocket.sv does: the timing is restarted for a clock as the system starts (+vtfree: it is
      // not - the system starts with the timing wherever it is; Virtua Racing then stays in its TEST MODE screen)
      if (late != 0 && !$test$plusargs("vtfree")) begin
        rst_vt = 1'b1;
        @(posedge clk);
        rst_vt = 1'b0;
      end
    end
    rst = 1'b0;
  end
endmodule
