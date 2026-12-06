// m1_resamp's mix alone: constant values on all lines; the output must be half the board's sum plus twice
// the music, clamped.
`timescale 1ns/1ps
module tb_resamp_mix;
  logic clk = 0, rst = 1;
  always #12.5 clk = ~clk;
  logic take = 0, pcm_stb = 0, ym_stb = 0;
  logic signed [16:0] pcm_l = 0, pcm_r = 0;
  logic signed [15:0] ym_l = 0, ym_r = 0, mus_l = 0, mus_r = 0;
  wire signed [15:0] out_l, out_r;
  m1_resamp dut (.*);
  int bad = 0;
  task automatic one(input int pl, input int pr, input int yl, input int yr, input int ml, input int mr);
    int el, er;
    pcm_l = 17'(pl); pcm_r = 17'(pr); ym_l = 16'(yl); ym_r = 16'(yr); mus_l = 16'(ml); mus_r = 16'(mr);
    repeat (3) begin
      @(posedge clk); pcm_stb <= 1; ym_stb <= 1; @(posedge clk); pcm_stb <= 0; ym_stb <= 0;
      repeat (900) @(posedge clk);
    end
    @(posedge clk); take <= 1; @(posedge clk); take <= 0;
    repeat (20) @(posedge clk);
    el = ((pl + yl) >>> 1) + 2 * ml; er = ((pr + yr) >>> 1) + 2 * mr;
    if (el > 32767) el = 32767; if (el < -32768) el = -32768;
    if (er > 32767) er = 32767; if (er < -32768) er = -32768;
    $display("%0d %0d, expected %0d %0d", out_l, out_r, el, er);
    if (int'(out_l) != el || int'(out_r) != er) bad++;
  endtask
  initial begin
    repeat (10) @(posedge clk); rst <= 0;
    one(0, 0, 0, 0, 5000, -7000);
    one(8000, -8000, 2000, 1000, 5000, -7000);
    one(0, 0, 0, 0, 20000, -20000);
    one(-60000, 60000, -30000, 30000, 3000, -3000);
    one(1001, -1001, 0, 0, -1, 1);
    one(0, 0, 0, 0, 16383, -16384);                // just inside the clamp
    one(0, 0, 0, 0, 16384, -16385);                // just beyond
    one(65535, -65536, 32767, -32768, 32767, -32768);   // everything at its end: the sum must not wrap
    one(-65536, 65535, -32768, 32767, 32767, -32768);
    if (bad == 0) $display("PASS"); else $display("FAIL");
    $finish;
  end
endmodule
