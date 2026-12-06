// tb_stats: rtl/m1/m1_stats.sv with known frame times; prints the digits and the text line
`timescale 1ns/1ps
module tb_stats;
  logic clk = 1'b0;
  always #1 clk = ~clk;
  logic vb = 1'b0, wv = 1'b0, missed = 1'b0, taken = 1'b0, hold = 1'b0;
  logic [23:0] wc = '0, bc = '0;
  logic [9:0] dx = '0, dy = '0;
  logic txt_on;
  logic [23:0] txt_rgb;
  m1_stats dut (.clk, .vb, .missed, .taken, .hold, .dx, .dy, .txt_on, .txt_rgb);
  string line;
  initial begin
    // 200 frames: every second one a picture (29 a second of 58 frames), 71 % of the budget, one of 123 %,
    // three missed, seven interrupts held back
    for (int f = 0; f < 200; f++) begin
      @(posedge clk) vb <= 1'b1; @(posedge clk) vb <= 1'b0;
      repeat (300) @(posedge clk);
      if (f % 2 == 0) begin @(posedge clk) taken <= 1'b1; @(posedge clk) taken <= 1'b0; end
      wc <= (f == 150) ? 24'd1230000 : 24'd710000; bc <= 24'd1000000;
      @(posedge clk) wv <= 1'b1; @(posedge clk) wv <= 1'b0;
      if (f >= 150 && f < 153) begin @(posedge clk) missed <= 1'b1; @(posedge clk) missed <= 1'b0; end
      if (f < 109) begin @(posedge clk) hold <= 1'b1; @(posedge clk) hold <= 1'b0; end
      repeat (1500) @(posedge clk);
    end
    $display("late %h fps %h hld %h", dut.l_cnt, dut.f_last, dut.h_cnt);
    for (int y = 16; y < 27; y++) begin
      line = "";
      for (int x = 0; x < 84; x++) begin
        dx <= 10'(x); dy <= 10'(y);
        repeat (5) @(posedge clk);
        line = {line, txt_on && txt_rgb != 24'd0 ? (txt_rgb == 24'hFFFFFF ? "#" : "r") : " "};
      end
      $display("%s", line);
    end
    $finish;
  end
endmodule
