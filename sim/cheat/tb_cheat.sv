// SPDX-License-Identifier: GPL-3.0-or-later
//
// m1_cheat alone: a rules file (tools/cheats.py) is loaded as the Pocket loads it, the check boxes change at
// random between frames, the memory port answers with random waits; every write is printed with its frame
// ("W <frame> <address/4> <data> <mask>") and every frame's check boxes ("F <frame> <enable>"), for
// tools/cheats.py --check, which says what MAME would have written.
//   +rules=FILE  +frames=N  +seed=N
`timescale 1ns/1ps
module tb_cheat;
  logic clk = 1'b0;
  always #6.734 clk = ~clk;
  logic        rst = 1'b1, clear = 1'b0, cfg_we = 1'b0, tick = 1'b0, job_ready = 1'b0;
  logic [6:0]  cfg_addr;
  logic [31:0] cfg_data;
  logic [15:0] enable = 16'd0;
  logic        hold, job_valid;
  logic [21:0] job_addr;
  logic [31:0] job_wdata;
  logic [3:0]  job_mask;
  m1_cheat dut (.*);

  int frame = 0;
  always @(posedge clk) begin
    job_ready <= ($urandom % 3) == 0;
    if (job_valid && job_ready) $display("W %0d %06x %08x %x", frame, job_addr, job_wdata, job_mask);
  end
  // (a write outside a pass, or a pass that never ends, is an error)
  int held = 0;
  always @(posedge clk) begin
    if (job_valid && !hold) begin $display("ERROR: a write outside a pass"); $finish; end
    held <= hold ? held + 1 : 0;
    if (held > 20000) begin $display("ERROR: a pass does not end"); $finish; end
  end

  logic [7:0] file [0:511];
  initial begin
    string name;
    int fd, n, frames, seed;
    if (!$value$plusargs("rules=%s", name)) name = "build/image/wingwar_cheats.bin";
    if (!$value$plusargs("frames=%d", frames)) frames = 200;
    if (!$value$plusargs("seed=%d", seed)) seed = 1;
    void'($urandom(seed));
    for (int i = 0; i < 512; i++) file[i] = 8'd0;
    fd = $fopen(name, "rb");
    if (fd == 0) begin $display("cannot open %s", name); $finish; end
    n = $fread(file, fd);
    $fclose(fd);
    repeat (5) @(posedge clk);
    clear <= 1'b1; @(posedge clk); clear <= 1'b0;
    for (int w = 0; w < (n + 3) / 4; w++) begin
      cfg_we <= 1'b1; cfg_addr <= 7'(w);
      cfg_data <= {file[4 * w + 3], file[4 * w + 2], file[4 * w + 1], file[4 * w]};
      @(posedge clk);
    end
    cfg_we <= 1'b0;
    repeat (5) @(posedge clk);
    rst <= 1'b0;
    for (int f = 1; f <= frames; f++) begin
      // the check boxes change now and then (and sometimes while a pass still runs: it must use what it began with)
      if ($urandom % 4 == 0) enable <= 16'($urandom) & 16'h000F;
      repeat (3 + $urandom % 5) @(posedge clk);
      while (hold) @(posedge clk);
      frame = f;
      $display("F %0d %04x", f, enable);
      tick <= 1'b1; @(posedge clk); tick <= 1'b0;
      repeat (20 + $urandom % 30) @(posedge clk);
      if ($urandom % 5 == 0) enable <= 16'($urandom) & 16'h000F;      // during the pass
      repeat (600) @(posedge clk);
    end
    while (hold) @(posedge clk);
    $display("done");
    $finish;
  end
endmodule
