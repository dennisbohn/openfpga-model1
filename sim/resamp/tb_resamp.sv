// m1_resamp alone: sines on the chips' and the YM's lines at their rates, the output taken 48,000 times a
// second; each output value against the line between the two input values in real arithmetic, and the
// values written to build/sim/resamp/out.txt (tools: a spectrum).
`timescale 1ns/1ps
module tb_resamp;
  logic clk = 0, rst = 1;
  always #12.5 clk = ~clk;
  logic take = 0, pcm_stb = 0, ym_stb = 0;
  logic signed [16:0] pcm_l = 0, pcm_r = 0;
  logic signed [15:0] ym_l = 0, ym_r = 0, mus_l = 0, mus_r = 0;
  wire signed [15:0] out_l, out_r;
  m1_resamp dut (.*);
  real fp_hz = 100.0, fy_hz = 1000.0, ap = 17000.0, ay = 3000.0;
  int cp = 0, cy = 0, np = 0, ny = 0, acc = 0, n = 0, bad = 0, fd;
  real pprev = 0, pcur = 0, yprev = 0, ycur = 0, tpc = 0, tyc = 0, e;
  int pend = 0, mx = 0;
  initial begin
    void'($value$plusargs("fp=%f", fp_hz)); void'($value$plusargs("fy=%f", fy_hz));
    void'($value$plusargs("ap=%f", ap)); void'($value$plusargs("ay=%f", ay));
    fd = $fopen("build/sim/resamp/out.txt", "w");
    repeat (10) @(posedge clk); rst <= 0;
  end
  always @(posedge clk) if (!rst) begin
    pcm_stb <= 0; ym_stb <= 0; take <= 0;
    cp <= cp + 1; cy <= cy + 1; tpc = tpc + 1; tyc = tyc + 1;
    if (cp == 895) begin
      cp <= 0; np <= np + 1; pcm_stb <= 1;
      pcm_l <= 17'($rtoi(ap * $sin(6.283185307 * fp_hz * np / 44642.857)));
      pcm_r <= 17'($rtoi(ap * $sin(6.283185307 * fp_hz * np / 44642.857)));
    end
    if (cy == 719) begin
      cy <= 0; ny <= ny + 1; ym_stb <= 1;
      ym_l <= 16'($rtoi(ay * $sin(6.283185307 * fy_hz * ny / 55555.556)));
      ym_r <= 16'($rtoi(ay * $sin(6.283185307 * fy_hz * ny / 55555.556)));
    end
    // the model: the values the unit holds (taken when its strobes arrive and it is not computing)
    if (dut.pp || dut.pcm_stb) if (!dut.busy && !dut.take) begin pprev = pcur; pcur = $itor($signed(pcm_l)); tpc = 0; end
    if (dut.py || dut.ym_stb)  if (!dut.busy && !dut.take) begin yprev = ycur; ycur = $itor($signed(ym_l)); tyc = 0; end
    acc <= acc + 48000;
    if (acc + 48000 >= 40000000) begin
      acc <= acc + 48000 - 40000000; take <= 1;
    end
    if (take) begin e = 0.5 * (pprev + (pcur - pprev) * (tpc > 895 ? 895 : tpc) / 896.0 + yprev + (ycur - yprev) * (tyc > 719 ? 719 : tyc) / 720.0); pend <= 12; end
    if (pend > 0) pend <= pend - 1;
    if (pend == 1) begin
      n <= n + 1;
      $fwrite(fd, "%0d\n", out_l);
      if (out_l - $rtoi(e) > 3 || $rtoi(e) - out_l > 3 || out_l !== out_r) begin
        if (bad < 6) $display("value %0d: %0d, expected %0d", n, out_l, $rtoi(e));
        bad <= bad + 1;
      end
      if (out_l > mx) mx <= out_l;
      if (n == 30000) begin
        $display("%0d values, %0d more than 3 from the line, largest %0d", n, bad, mx);
        if (bad == 0 && mx > 8000) $display("PASS"); else $display("FAIL");
        $fclose(fd); $finish;
      end
    end
  end
endmodule
