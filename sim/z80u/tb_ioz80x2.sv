// SPDX-License-Identifier: GPL-3.0-or-later
//
// The I/O board twice, running its real firmware: m1_ioz80 with tv80s (the MiSTer module as it
// is) and m1_ioz80_u with z80u (tools/z80u_board.py), compared on every clock: the Z80's pins
// inside (m1_n, mreq_n, iorq_n, rd_n, wr_n, A) and all of the board's outputs - the dual-port
// RAM port, the firmware/EEPROM fetch port with its write-through, and the debug outputs except
// dbg_dout (tv80s's data bus outside write cycles, see z80u.sv).
//
// Each board has its own firmware port (six clocks of latency, as the MiSTer bench), its own
// EEPROM block (erased: the firmware writes its defaults) and its own dual-port RAM. The V60's
// side is played to both alike: "SEGA" and command 1 first, then, whenever board A has cleared
// the command flag (or after a while), a new command 1, 2 or 3 with a fresh settings block now
// and then; the cabinet inputs and the analog channels change at random.
//
//   +fw=FILE      the firmware (the first 16 KB of the EPROM image are used)
//   +clocks=N     how long (default 40,000,000)
//   +io2=1        the second board (needs its own firmware, EPR-16891)
// Parameters: CEN_NUM/CEN_DEN, the Z80's enables per clock (16/297 on the Pocket; 1/8 is the
// fastest at which z80u equals tv80s).
`timescale 1ns/1ps
module tb_ioz80x2 #(
  parameter int unsigned CEN_NUM = 16,
  parameter int unsigned CEN_DEN = 297
);
  logic clk = 1'b0, rst_n = 1'b0;
  always #5 clk = ~clk;

  string  fw_name;
  longint cyc = 0, stop_at = 40000000;
  bit     io2 = 1'b0;
  logic [7:0] fw [0:65535];

  logic [7:0]  in0 = 8'hff, in1 = 8'hff, in2 = 8'hff, adc0 = 8'h80, adc1 = 8'h20, adc2 = 8'h20, adc3 = 8'hff;
  logic [7:0]  dsw1 = 8'hff, dsw2 = 8'hff, dsw3 = 8'hff;

  // what is compared
  logic        fw_req [2], fw_we [2], z_we [2], dbg_wr_stb [2], dbg_rd_end [2], dbg_m1_n [2];
  logic [13:0] fw_word [2];
  logic [15:0] fw_wdata [2], dbg_wrcnt [2], dbg_ra [2], dbg_a [2], dbg_last_wr [2], dbg_seccnt [2];
  logic [10:0] z_addr [2];
  logic [7:0]  z_wdata [2], z_rdata [2], dbg_ee [2], dbg_di [2], dbg_rdat [2], dbg_pf [2], dbg_pa [2];
  logic        fw_ack [2];
  logic [15:0] fw_din [2];
  logic [7:0]  dp [2][2048];
  logic [15:0] ee [2][64];
  int          fw_lat [2];
  longint      n_eew = 0, n_dpw = 0, n_fetch = 0, n_cmd = 0, n_int = 0;

  // the V60's writes, to both boards on the same clock
  logic        v_we = 1'b0;
  logic [10:0] v_a;
  logic [7:0]  v_d;

  for (genvar k = 0; k < 2; k++) begin : side
    always_ff @(posedge clk) begin
      fw_ack[k] <= 1'b0;
      if (fw_req[k] && !fw_ack[k]) begin
        if (fw_lat[k] == 6) begin
          fw_ack[k] <= 1'b1; fw_lat[k] <= 0;
          if (fw_we[k]) ee[k][fw_word[k][5:0]] <= fw_wdata[k];
          fw_din[k] <= (fw_word[k] < 14'h2000) ? {fw[{2'b00, fw_word[k][12:0], 1'b1}], fw[{2'b00, fw_word[k][12:0], 1'b0}]}
                                               : ee[k][fw_word[k][5:0]];
        end else fw_lat[k] <= fw_lat[k] + 1;
      end else fw_lat[k] <= 0;
      if (z_we[k]) dp[k][z_addr[k]] <= z_wdata[k];
      else if (v_we) dp[k][v_a] <= v_d;
      z_rdata[k] <= dp[k][z_addr[k]];
    end
  end

  m1_ioz80 #(.CEN_NUM(CEN_NUM), .CEN_DEN(CEN_DEN), .CEN_NUM2(1), .CEN_DEN2(8)) a (
    .clk, .rst_n, .io2, .fw_req(fw_req[0]), .fw_word(fw_word[0]), .fw_we(fw_we[0]), .fw_wdata(fw_wdata[0]),
    .fw_ack(fw_ack[0]), .fw_din(fw_din[0]), .ee_img(1'b1),
    .in0, .in1, .in2, .dsw1, .dsw2, .dsw3, .dp_busy(1'b0), .adc0, .adc1, .adc2, .adc3, .adc4(8'hff), .adc5(8'hff), .adc6(8'hff), .adc7(8'hff),
    .z_we(z_we[0]), .z_addr(z_addr[0]), .z_wdata(z_wdata[0]), .z_rdata(z_rdata[0]),
    .dbg_ee(dbg_ee[0]), .dbg_wrcnt(dbg_wrcnt[0]), .dbg_wr_stb(dbg_wr_stb[0]), .dbg_dout(), .dbg_di(dbg_di[0]),
    .dbg_rd_end(dbg_rd_end[0]), .dbg_ra(dbg_ra[0]), .dbg_rdat(dbg_rdat[0]), .dbg_m1_n(dbg_m1_n[0]),
    .dbg_a(dbg_a[0]), .dbg_last_wr(dbg_last_wr[0]), .dbg_pf(dbg_pf[0]), .dbg_pa(dbg_pa[0]), .dbg_seccnt(dbg_seccnt[0])
  );
  m1_ioz80_u #(.CEN_NUM(CEN_NUM), .CEN_DEN(CEN_DEN), .CEN_NUM2(1), .CEN_DEN2(8)) b (
    .clk, .rst_n, .io2, .fw_req(fw_req[1]), .fw_word(fw_word[1]), .fw_we(fw_we[1]), .fw_wdata(fw_wdata[1]),
    .fw_ack(fw_ack[1]), .fw_din(fw_din[1]), .ee_img(1'b1),
    .in0, .in1, .in2, .dsw1, .dsw2, .dsw3, .dp_busy(1'b0), .adc0, .adc1, .adc2, .adc3, .adc4(8'hff), .adc5(8'hff), .adc6(8'hff), .adc7(8'hff),
    .z_we(z_we[1]), .z_addr(z_addr[1]), .z_wdata(z_wdata[1]), .z_rdata(z_rdata[1]),
    .dbg_ee(dbg_ee[1]), .dbg_wrcnt(dbg_wrcnt[1]), .dbg_wr_stb(dbg_wr_stb[1]), .dbg_dout(), .dbg_di(dbg_di[1]),
    .dbg_rd_end(dbg_rd_end[1]), .dbg_ra(dbg_ra[1]), .dbg_rdat(dbg_rdat[1]), .dbg_m1_n(dbg_m1_n[1]),
    .dbg_a(dbg_a[1]), .dbg_last_wr(dbg_last_wr[1]), .dbg_pf(dbg_pf[1]), .dbg_pa(dbg_pa[1]), .dbg_seccnt(dbg_seccnt[1])
  );

  // ------------------------------------------------------------------ the V60's side
  logic [31:0] lfsr = 32'h2468ace1;
  function automatic int rnd(input int n);
    lfsr = {lfsr[30:0], lfsr[31] ^ lfsr[21] ^ lfsr[1] ^ lfsr[0]};
    lfsr = {lfsr[30:0], lfsr[31] ^ lfsr[21] ^ lfsr[1] ^ lfsr[0]};
    lfsr = {lfsr[30:0], lfsr[31] ^ lfsr[21] ^ lfsr[1] ^ lfsr[0]};
    return int'(lfsr[30:8] % n);
  endfunction
  task automatic v60_wr(input int adr, input logic [7:0] v);
    @(posedge clk);
    v_we <= 1'b1; v_a <= adr[10:0]; v_d <= v;
    @(posedge clk);
    v_we <= 1'b0;
  endtask
  initial begin
    int c, waited;
    if (!$value$plusargs("fw=%s", fw_name)) fw_name = "mame/roms/vr/epr-14869.25";
    void'($value$plusargs("clocks=%d", stop_at));
    void'($value$plusargs("io2=%d", io2));
    for (int i = 0; i < 65536; i++) fw[i] = 8'hff;
    begin
      int fd, n;
      fd = $fopen(fw_name, "rb");
      if (fd == 0) begin $display("cannot open %s", fw_name); $finish; end
      n = $fread(fw, fd);
      $fclose(fd);
    end
    for (int k = 0; k < 2; k++) begin
      for (int i = 0; i < 2048; i++) dp[k][i] = 8'h00;
      for (int i = 0; i < 64; i++) ee[k][i] = 16'hffff;
    end
    repeat (16) @(posedge clk);
    rst_n <= 1'b1;
    v60_wr('h01a, 8'h53); v60_wr('h01b, 8'h45); v60_wr('h01c, 8'h47); v60_wr('h01d, 8'h41);
    v60_wr('h021, 8'h00); v60_wr('h020, 8'h01);
    forever begin
      waited = 0;
      while (dp[0]['h020] !== 8'h00 && waited < 3000000) begin @(posedge clk); waited++; end
      repeat (200 + rnd(40000)) @(posedge clk);
      c = rnd(10);
      if (c == 0) begin
        for (int i = 0; i < 128; i++) v60_wr('h100 + i, 8'(rnd(256)));
        v60_wr('h020, 8'h02);
      end else if (c == 1) begin
        v60_wr('h021, 8'h00); v60_wr('h020, 8'h03);
      end else begin
        v60_wr('h00f, 8'h00); v60_wr('h020, 8'h01);
      end
      n_cmd++;
      if (rnd(3) == 0) begin
        in0 <= 8'(rnd(256)) | 8'h03; in1 <= 8'(rnd(256)); in2 <= 8'(rnd(256));
        adc0 <= 8'(rnd(256)); adc1 <= 8'(rnd(256)); adc2 <= 8'(rnd(256));
      end
    end
  end

  // ------------------------------------------------------------------ the comparison
  task automatic fail(input string what);
    $display("FAIL at clock %0d: %s", cyc, what);
    $display("  tv80s board: A %04x m1 %b mreq %b iorq %b rd %b wr %b | z_we %b z_addr %03x z_wdata %02x | fw_req %b fw_word %04x fw_we %b",
             a.A, a.m1_n, a.mreq_n, a.iorq_n, a.rd_n, a.wr_n, z_we[0], z_addr[0], z_wdata[0], fw_req[0], fw_word[0], fw_we[0]);
    $display("  z80u board : A %04x m1 %b mreq %b iorq %b rd %b wr %b | z_we %b z_addr %03x z_wdata %02x | fw_req %b fw_word %04x fw_we %b (late %b)",
             b.A, b.m1_n, b.mreq_n, b.iorq_n, b.rd_n, b.wr_n, z_we[1], z_addr[1], z_wdata[1], fw_req[1], fw_word[1], fw_we[1], b.u_z80.late);
    $display("  %0d opcode fetches before it", n_fetch);
    $finish;
  endtask
  logic m1_d = 1'b1;
  wire ctc_bus = io2 && a.io_in && a.A[7:2] == 6'b000100;
  logic ctc_bus_d = 1'b0;             // (dbg_rdat is the bus a clock later)
  always @(posedge clk) ctc_bus_d <= ctc_bus;
  always @(posedge clk) begin
    cyc <= cyc + 1;
    if (rst_n) begin
      m1_d <= a.m1_n;
      if (m1_d && !a.m1_n) n_fetch <= n_fetch + 1;
      if (z_we[0]) n_dpw <= n_dpw + 1;
      if (fw_we[0] && fw_ack[0]) n_eew <= n_eew + 1;
      if (!a.iorq_n && a.rd_n && a.wr_n && !m1_d) n_int <= n_int + 1;
      // (the z80u board's CTC has channel 1 only, 2026-12-03: a counter read of another channel would differ.
      // The board's program reads none - one would stop this test - but a CTC port's value also stands on the
      // data bus, unread, in the first clocks of the cycle after an IN when that cycle's address ends in 10-13;
      // dbg_di, and dbg_rdat a clock later, are not compared in those clocks.)
      if (io2 && !a.iorq_n && !a.rd_n && a.A[7:2] == 6'b000100) fail("the program reads a CTC counter");
      if (a.m1_n !== b.m1_n || a.mreq_n !== b.mreq_n || a.iorq_n !== b.iorq_n || a.rd_n !== b.rd_n ||
          a.wr_n !== b.wr_n || a.A !== b.A) fail("the Z80's pins");
      if (z_we[0] !== z_we[1] || z_addr[0] !== z_addr[1] || (z_we[0] && z_wdata[0] !== z_wdata[1]))
        fail("the dual-port RAM port");
      if (fw_req[0] !== fw_req[1] || fw_word[0] !== fw_word[1] || fw_we[0] !== fw_we[1] ||
          (fw_we[0] && fw_wdata[0] !== fw_wdata[1])) fail("the firmware/EEPROM port");
      if (dbg_ee[0] !== dbg_ee[1] || dbg_wrcnt[0] !== dbg_wrcnt[1] || dbg_wr_stb[0] !== dbg_wr_stb[1] ||
          (dbg_di[0] !== dbg_di[1] && !ctc_bus) || dbg_rd_end[0] !== dbg_rd_end[1] || dbg_ra[0] !== dbg_ra[1] ||
          (dbg_rdat[0] !== dbg_rdat[1] && !ctc_bus_d) || dbg_m1_n[0] !== dbg_m1_n[1] || dbg_a[0] !== dbg_a[1] ||
          dbg_last_wr[0] !== dbg_last_wr[1] || dbg_pf[0] !== dbg_pf[1] || dbg_pa[0] !== dbg_pa[1] ||
          dbg_seccnt[0] !== dbg_seccnt[1]) fail("a debug output");
      if (b.u_z80.late) fail("z80u: an enable came too early (late)");
      if (b.u_z80.rwhaz) fail("z80u: a register was read in the clock after its write");
      if (cyc >= stop_at) begin
        $display("PASS: %0d clocks, %0d opcode fetches, %0d dual-port RAM writes, %0d EEPROM words written, %0d commands given, %0d interrupts, boards equal on every clock",
                 cyc, n_fetch, n_dpw, n_eew, n_cmd, n_int);
        $display("      DPRAM 00-0f: %02x %02x %02x %02x %02x %02x %02x %02x %02x %02x %02x %02x %02x %02x %02x %02x  20/21: %02x %02x",
                 dp[0][0], dp[0][1], dp[0][2], dp[0][3], dp[0][4], dp[0][5], dp[0][6], dp[0][7], dp[0][8], dp[0][9],
                 dp[0][10], dp[0][11], dp[0][12], dp[0][13], dp[0][14], dp[0][15], dp[0]['h20], dp[0]['h21]);
        $finish;
      end
    end
  end
endmodule
