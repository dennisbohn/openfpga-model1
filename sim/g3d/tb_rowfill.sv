// Testbench of g3d_rowfill (stage D): the span lists of sim/g3d/gen_g3d.py's memory image and
// row table are painted row by row while a display reads every dot of every row; each dot is
// compared with expect_dots.txt (tools/hw3d_model.py's resolve_row of the same lists).
//   +dir=<test directory>
//   +rowclk=N   the display starts a row every N clocks (default 3160, the Pocket's row), the
//               first one +head clocks after frame_go (default 4000); it reads dot x at
//               5*x + 8 clocks into the row, as the 2D layer does at its dot clock.
//               +rowclk=0: the display starts a row as soon as it is complete and reads a
//               dot a clock (D as fast as the memory lets it).
//   the memory (the row fill's two ports, 2026-12-05): a port's read of n words is taken when the port has
//   no job (+shared: when neither has one - both on PSRAM 1, as without p0_free), in +rdy percent of the
//   clocks; its words come +lat clocks later (+latr: plus 0..latr at random), one every +gap clocks (default
//   2, as the PSRAMs give 32-bit words). Word j of a read at block b is word j%8 of block b + 2*(j/8).
//   (+mode, +single, +line, +wr of tb_mem are taken but mean nothing here.)
// Reported: dots compared and differing, rows that were late, the least time between a row's
// completion and its start on the display, and D's working clocks (row table read to row
// complete, summed, and the largest for one row).
`timescale 1ns/1ps
module tb_rowfill;
  parameter int NBUF  = 8;                   // (the core's)
  parameter int LAYER = 0;
  localparam int W = 496, H = 384;

  logic clk = 1'b0, rst = 1'b1;
  always #5 clk = ~clk;

  logic [17:0] rowtab [0:1535];
  logic [10:0] rt_addr;
  logic [17:0] rt_data;
  always_ff @(posedge clk) rt_data <= rowtab[rt_addr];

  logic [1:0]       m_valid, m_ready, m_rvalid;
  logic [1:0][25:2] m_addr;
  logic [1:0][5:0]  m_len;
  logic [1:0][31:0] m_rdata;
  logic [31:0] mem [0:16777215];
  int lat = 9, latr = 0, gap = 2, rdy = 100;
  bit shared;
  longint n_line = 0;
  initial begin
    void'($value$plusargs("lat=%d", lat));
    void'($value$plusargs("latr=%d", latr));
    void'($value$plusargs("gap=%d", gap));
    void'($value$plusargs("rdy=%d", rdy));
    shared = $test$plusargs("shared");
    if (gap < 1) gap = 1;
  end
  logic [1:0]  j_busy = '0;
  logic [1:0][23:0] j_addr;
  int j_left [2], j_wait [2], j_word [2];
  logic rdy_rnd = 1'b1;
  always_ff @(posedge clk) rdy_rnd <= ($urandom_range(99) < rdy);
  always_comb
    for (int k = 0; k < 2; k++)
      m_ready[k] = !j_busy[k] && !(shared && j_busy[1 - k]) && rdy_rnd && !(shared && k == 0 && m_valid[1]);
  always_ff @(posedge clk) begin
    m_rvalid <= '0;
    for (int k = 0; k < 2; k++) begin
      if (m_valid[k] && m_ready[k]) begin
        j_busy[k] <= 1'b1;
        j_addr[k] <= m_addr[k][25:2];
        j_left[k] = m_len[k];
        j_word[k] = 0;
        j_wait[k] = lat + (latr > 0 ? $urandom_range(latr) : 0);
        n_line <= n_line + 1;
      end else if (j_busy[k]) begin
        if (j_wait[k] > 0) j_wait[k] = j_wait[k] - 1;
        else begin
          m_rvalid[k] <= 1'b1;
          m_rdata[k] <= mem[j_addr[k] + 24'(16 * (j_word[k] / 8) + j_word[k] % 8)];
          j_word[k] = j_word[k] + 1;
          j_left[k] = j_left[k] - 1;
          j_wait[k] = gap - 1;
          if (j_left[k] == 0) j_busy[k] <= 1'b0;
        end
      end
    end
  end

  logic        pic = 1'b0, frame_go = 1'b0, ln_go = 1'b0, late;
  logic [8:0]  ln_row = '0, rd_x = '0;
  logic [17:0] rd_q, want;
  g3d_rowfill #(.LAYER(LAYER), .NBUF(NBUF)) dut (.clk, .rst, .p0_free(!shared), .pic, .frame_go, .ln_go, .ln_row, .rd_x, .rd_q,
      .late, .cur_pic(), .filling(), .urgent(), .rt_addr, .rt_data, .m_valid, .m_ready, .m_p0(), .m_addr, .m_len, .m_rvalid, .m_rdata);

  logic [16:0] exp_dots [0:2*H*W-1];
  string  dir;
  int     fd, rowclk = 3160, head = 4000, bad = 0, n_late = 0, compared = 0;
  logic [31:0] v;
  longint now = 0, done_at [0:H-1], start_at [0:H-1], go_at [0:H-1];
  longint work = 0, work_max = 0, slack_min = 64'h7fffffffffffffff;
  int     slack_row = -1, work_row = -1;

  always_ff @(posedge clk) begin
    now <= now + 1;
    if (late) n_late <= n_late + 1;
    if (dut.st == 2'd1) start_at[dut.fr] <= now;
    if (dut.row_end) done_at[dut.fr] <= now;
    if (now > 64'd5000000) begin
      $display("D %s: FAIL stuck at row %0d (state %0d, queues %0d %0d, word %0d) - 0 dots compared, 1 differ; 0 clocks",
               dir, dut.fr, dut.st, dut.q_cnt[0], dut.q_cnt[1], dut.wi);
      $finish;
    end
  end

  task automatic show_row(input int r);
    @(negedge clk);
    ln_go = 1'b1;
    ln_row = 9'(r);
    go_at[r] = now;
    @(negedge clk);
    ln_go = 1'b0;
  endtask

  task automatic read_row(input int r, input int spacing);
    for (int x = 0; x < W; x++) begin
      rd_x = 9'(x);
      repeat (spacing) @(negedge clk);
      compared++;
      // LAYER 2: both layers, a dot of layer 1 over layer 0's, with bit 17 set
      want = (LAYER == 2) ? (exp_dots[(H + r) * W + x][16] ? {1'b1, exp_dots[(H + r) * W + x]}
                                                             : {1'b0, exp_dots[r * W + x]})
                          : {1'b0, exp_dots[(LAYER * H + r) * W + x]};
      if ({LAYER == 2 ? rd_q[17] : 1'b0, rd_q[16:0]} !== want) begin
        if (bad < 8) $display("  row %0d dot %0d: %05x, expected %05x", r, x, rd_q, want);
        bad++;
      end
    end
  endtask

  initial begin
    if (!$value$plusargs("dir=%s", dir)) dir = "build/sim/g3d/d";
    void'($value$plusargs("rowclk=%d", rowclk));
    void'($value$plusargs("head=%d", head));
    fd = $fopen({dir, "/cfg.txt"}, "r");
    void'($fscanf(fd, "%h", v));
    $fclose(fd);
    pic = v[0];
    $readmemh({dir, "/mem.hex"}, mem);
    $readmemh({dir, "/rowtab.hex"}, rowtab);
    $readmemh({dir, "/expect_dots.txt"}, exp_dots);
    repeat (4) @(negedge clk);
    rst = 1'b0;
    @(negedge clk);
    frame_go = 1'b1;
    @(negedge clk);
    frame_go = 1'b0;
    while (dut.go_pend || dut.fr != 0) @(negedge clk);
    if (rowclk == 0) begin
      for (int r = 0; r < H; r++) begin
        while (dut.fr <= 9'(r)) @(negedge clk);
        show_row(r);
        read_row(r, 1);
      end
    end else begin
      longint t0;
      t0 = now + longint'(head);
      for (int r = 0; r < H; r++) begin
        while (now < t0 + longint'(r) * rowclk) @(negedge clk);
        show_row(r);
        repeat (6) @(negedge clk);
        read_row(r, 5);
      end
    end
    for (int r = 0; r < H; r++) begin
      longint wk;
      wk = done_at[r] - start_at[r];
      work += wk;
      if (wk > work_max) begin
        work_max = wk;
        work_row = r;
      end
      if (go_at[r] - done_at[r] < slack_min) begin
        slack_min = go_at[r] - done_at[r];
        slack_row = r;
      end
    end
    $display("D %s: layer %0d, %0d buffers, row every %0d clocks, head start %0d: %0d dots compared, %0d differ, %0d rows late, least slack %0d clocks (row %0d); %0d clocks of work (largest row %0d: %0d) (memory: %0d line reads)",
             dir, LAYER, NBUF, rowclk, head, compared, bad, n_late, slack_min, slack_row, work, work_row, work_max, n_line);
    $finish;
  end
endmodule
