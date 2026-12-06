// Testbench of rtl/dsb/mpeg_l2.sv: the music ROM (build/dsb/mpeg.bin) as memory, frame after
// frame from the stream's start, every sample pair against tools/mpeg_hw.py's (build/dsb/tb_ref.txt:
// "start limit frames" and then one pair a line). Written by tools/mpeg_hw.py tbref N.
//   +lat=N   clocks a memory read takes (default 12)   +pop=N   a pair taken every N clocks (default 1)
// With +pop at the real rate (2320 clocks: 32 kHz at 74.25 MHz) the bench counts the times no pair was there when
// one was due (after the first; 'underruns'): the queue holds 2**QW pairs (256: 8 ms).
//   +stall=N +stallevery=M   the memory answers nothing for N clocks every M clocks (another user has it: the
//                            decoder's reads are the last but one in the SDRAM's order)
`timescale 1ns/1ps
module tb_mpeg #(parameter int QW = 8);      // (-GQW=5: the queue of 32 pairs of before 2026-12-02)
  logic clk = 1'b0, rst = 1'b1;
  always #5 clk = !clk;

  logic        go = 1'b0, mute = 1'b0, q_pop = 1'b0, q_flush = 1'b0;
  logic [25:0] go_pos, go_limit;
  logic        busy, done, ok, odd_kind;
  logic [25:0] end_pos;
  logic [QW:0] q_count;
  logic [15:0] q_l, q_r;
  logic        rd_req, rd_ack = 1'b0;
  logic [20:0] rd_addr;
  logic [31:0] rd_data = '0;

  mpeg_l2 #(.TAB_FILE("rtl/dsb/mpeg_tab.mem"), .QW(QW)) dut (.*);

  logic [7:0] rom [0:8388607];
  int lat = 12, popn = 1, stall = 0, stallevery = 0;
  longint mclk = 0;
  wire blocked = stallevery != 0 && (mclk % stallevery) < stall;

  // memory: one read at a time, lat clocks
  int wait_n = -1;
  always @(posedge clk) begin
    rd_ack <= 1'b0;
    mclk <= mclk + 1;
    if (blocked) ;
    else if (rd_req && !rd_ack && wait_n < 0) wait_n <= lat;
    else if (wait_n > 0) wait_n <= wait_n - 1;
    else if (wait_n == 0) begin
      rd_ack <= 1'b1;
      rd_data <= {rom[{rd_addr, 2'd3}], rom[{rd_addr, 2'd2}], rom[{rd_addr, 2'd1}], rom[{rd_addr, 2'd0}]};
      wait_n <= -1;
    end
  end

  int fd, n, frames, got = 0, bad = 0, nframes = 0;
  longint clocks = 0, busy_clocks = 0;
  logic [15:0] el [0:400000];
  logic [15:0] er [0:400000];
  int npairs = 0;
  int pc = 0, under = 0, qmin = 99;

  always @(posedge clk) begin
    clocks++;
    if (busy) busy_clocks++;
    q_pop <= 1'b0;
    pc <= pc + 1;
    if (pc % popn == 0 && got > 0 && got < npairs) begin
      if (q_count == 0) under++;
      if (int'(q_count) < qmin) qmin = int'(q_count);
      if (int'(q_count) < 12 && $test$plusargs("low")) $display("pair %0d (frame %0d + %0d): %0d pairs waiting, decoder state %0d", got, got / 1152, got % 1152, q_count, dut.st);
    end
    if (q_count != 0 && !q_pop && pc % popn == 0) begin
      q_pop <= 1'b1;
      if (got < npairs && (q_l !== el[got] || q_r !== er[got])) begin
        if (bad < 10) $display("pair %0d: %04x %04x, expected %04x %04x", got, q_l, q_r, el[got], er[got]);
        bad++;
      end
      got++;
    end
  end

  // +trace: the first subband samples and history values written
  int nsm = 0, nvr = 0;
  always @(posedge clk) if ($test$plusargs("trace")) begin
    if (dut.sm_we && nsm < 60) begin $display("S %0d %0d", dut.band, $signed(dut.sm_wd)); nsm++; end
    if (dut.st == 6'd23 && nsm < 60) $display("M band %0d ch %0d sp %0d scf %0d n %0d gi %0d l %0d", dut.band, dut.ch, dut.sp, dut.scf, $signed(dut.ma), dut.gi, dut.l);
    if (dut.side_we && nsm == 0) $display("W %0d %0d %07x", dut.ch, dut.band, dut.side_wd);
    if (dut.vr_we && nvr < 70) begin $display("V %0d %0d", dut.vr_wa, $signed(dut.vr_wd)); nvr++; end
  end
  initial begin
    int start, limit, rc;
    logic [15:0] a, b;
    void'($value$plusargs("lat=%d", lat));
    void'($value$plusargs("pop=%d", popn));
    void'($value$plusargs("stall=%d", stall));
    void'($value$plusargs("stallevery=%d", stallevery));
    for (int k = 0; k < 8388608; k++) rom[k] = 8'h00;
    fd = $fopen("build/dsb/mpeg.bin", "rb");
    n = $fread(rom, fd);
    $fclose(fd);
    fd = $fopen("build/dsb/tb_ref.txt", "r");
    rc = $fscanf(fd, "%h %h %d\n", start, limit, frames);
    while ($fscanf(fd, "%h %h\n", a, b) == 2) begin el[npairs] = a; er[npairs] = b; npairs++; end
    $fclose(fd);
    $display("%0d bytes of stream, start bit %0x, %0d frames, %0d pairs expected", n, start, frames, npairs);
    repeat (4) @(posedge clk);
    rst <= 1'b0;
    go_pos = 26'(start);
    go_limit = 26'(limit);
    while (nframes < frames) begin
      @(posedge clk); go <= 1'b1; go_pos <= go_pos; go_limit <= go_limit;
      @(posedge clk); go <= 1'b0;
      while (!done) @(posedge clk);
      if (!ok) begin $display("frame %0d: the decode failed at bit %0x", nframes, end_pos); break; end
      go_pos = end_pos;
      nframes++;
    end
    while (q_count != 0) @(posedge clk);
    repeat (4) @(posedge clk);
    if (popn > 1) $display("queue of %0d pairs, a pair every %0d clocks, a read %0d clocks, memory away %0d of every %0d clocks: %0d underruns", 1 << QW, popn, lat, stall, stallevery, under);
    $display("%s: %0d frames, %0d pairs compared, %0d differ; %0d clocks busy (%0d a frame), odd kind %0d",
             (bad == 0 && got == npairs) ? "PASS" : "FAIL", nframes, got, bad, busy_clocks,
             nframes ? busy_clocks / nframes : 0, odd_kind);
    $finish;
  end
endmodule
