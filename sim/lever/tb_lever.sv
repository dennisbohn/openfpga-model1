// Testbench of rtl/m1/m1_lever.sv.
//   1. the lever as before the rules (4 a frame, stays where it is put; the right trigger opens it as far as it is
//      pulled) against the lines m1_pocket had for it until 2026-12-02, keys and triggers at random, clock by clock;
//   2. a lever with a spring and one that jumps (the keys);
//   3. with a spring the triggers one to one: against the rule written out here, at random, and the ends.
`timescale 1ns/1ps
module tb_lever;
  logic clk = 1'b0;
  always #5 clk = !clk;
  logic tick = 1'b0, open = 1'b0, shut = 1'b0, spring = 1'b0, analog = 1'b0;
  logic [7:0] step = 8'd4, rest = 8'd0, t_open = 8'd0, t_shut = 8'd0, pos, out;
  m1_lever dut (.*);

  // ---- the old lines (m1_pocket until 2026-12-02)
  logic [7:0]  thr = 8'd200, trig_o = 8'd200, fly_t = 8'd200;
  logic        trig_on = 1'b0;
  wire  [13:0] trig43 = {6'd0, t_open} * 14'd43;
  always @(posedge clk) begin
    if (tick) begin
      if (open && !shut) thr <= (thr > 8'd32) ? thr - 8'd4 : 8'd28;
      if (shut && !open) thr <= (thr < 8'd196) ? thr + 8'd4 : 8'd200;
    end
    trig_o  <= 8'd200 - trig43[13:6];
    trig_on <= analog && t_open > 8'h10;
    fly_t   <= (trig_on && trig_o < thr) ? trig_o : thr;
  end

  // ---- the rule with a spring, two clocks behind the triggers as the module is
  logic [7:0] w1 = 8'd0;
  logic       r1 = 1'b0, one1 = 1'b0;
  logic [7:0] want = 8'd200;
  function automatic logic [7:0] way_of(input logic [7:0] t, input logic [7:0] sp);
    return 8'((int'(t) * (int'(sp) + 1)) >> 8);       // (times the way + 1: 255 is the whole way)
  endfunction
  wire r_on = analog && t_open > 8'h10, l_on = analog && t_shut > 8'h10;
  always @(posedge clk) begin
    w1   <= r_on ? way_of(t_open, rest - 8'd28) : way_of(t_shut, 8'd200 - rest);
    r1   <= r_on;
    one1 <= r_on != l_on;
    want <= (open || shut || !one1) ? pos : r1 ? rest - w1 : rest + w1;
  end

  int bad = 0, n = 0, mode = 0;
  always @(negedge clk) begin
    n++;
    if (mode == 1 && (pos !== thr || out !== fly_t)) begin
      if (bad < 5) $display("clock %0d: lever %0d out %0d, the old lines give %0d and %0d", n, pos, out, thr, fly_t);
      bad++;
    end
    if (mode == 3 && out !== want) begin
      if (bad < 5) $display("clock %0d: out %0d, the rule gives %0d (triggers %0d %0d, keys %0d %0d)", n, out, want, t_open, t_shut, open, shut);
      bad++;
    end
    if (mode == 3 && (out < 8'd28 || out > 8'd200)) begin
      if (bad < 5) $display("clock %0d: out %0d is beyond the lever's way", n, out);
      bad++;
    end
  end

  task automatic frame(input logic o, input logic s);
    open = o; shut = s;
    @(negedge clk); tick = 1'b1;
    @(negedge clk); tick = 1'b0;
    repeat ($urandom_range(0, 3)) @(negedge clk);
  endtask
  task automatic check(input string what, input logic [7:0] v, input logic [7:0] is);
    if (v !== is) begin $display("%s: %0d, expected %0d", what, is, v); bad++; end
  endtask

  initial begin
    // 1. as before: 4 a frame, no spring, the right trigger
    repeat (4) @(negedge clk);
    mode = 1;
    for (int k = 0; k < 4000; k++) begin
      automatic int r = $urandom_range(0, 99);
      automatic int len = $urandom_range(1, 70);
      analog = $urandom_range(0, 3) != 0;
      if ($urandom_range(0, 2) == 0) t_open = 8'($urandom); else if ($urandom_range(0, 3) == 0) t_open = 8'd0;
      t_shut = 8'($urandom);                      // (the left trigger does nothing here)
      for (int j = 0; j < len; j++) begin
        if ($urandom_range(0, 5) == 0) t_open = 8'($urandom);
        frame(r < 40, r >= 40 && r < 75 || r >= 95);
      end
    end
    mode = 0;
    $display("as before: %0d clocks, %0d differ", n, bad);

    // 2. a spring to 114, at once (the keys)
    analog = 1'b0; t_open = 8'd0; t_shut = 8'd0;
    step = 8'd255; spring = 1'b1; rest = 8'd114;
    frame(0, 0); check("rest", 8'd114, pos);
    frame(1, 0); check("open", 8'd28, pos);
    frame(1, 0); check("open held", 8'd28, pos);
    frame(0, 0); check("let go", 8'd114, pos);
    frame(0, 1); check("shut", 8'd200, pos);
    frame(1, 1); check("both keys", 8'd114, pos);
    step = 8'd16;                                 // 16 a frame: 114 -> 28 in 6 frames, never beyond
    for (int j = 0; j < 5; j++) frame(1, 0);
    check("five frames of 16", 8'd34, pos);
    frame(1, 0); check("sixth", 8'd28, pos);
    for (int j = 0; j < 6; j++) frame(0, 0);
    check("back", 8'd114, pos);

    // 3. the triggers with a spring: the ends, then at random against the rule
    step = 8'd255; analog = 1'b1;
    t_open = 8'd255; t_shut = 8'd0; repeat (4) @(negedge clk); check("right trigger home", 8'd28, out);
    t_open = 8'd0; t_shut = 8'd255; repeat (4) @(negedge clk); check("left trigger home", 8'd200, out);
    t_open = 8'd0; t_shut = 8'd0;   repeat (4) @(negedge clk); check("no trigger", 8'd114, out);
    t_open = 8'd128; repeat (4) @(negedge clk); check("right trigger half way", 8'd114 - 8'd43, out);
    t_open = 8'd200; t_shut = 8'd200; repeat (4) @(negedge clk); check("both triggers", 8'd114, out);
    t_open = 8'd255; t_shut = 8'd0; frame(0, 1); repeat (3) @(negedge clk); check("a key before a trigger", 8'd200, out);
    frame(0, 0);
    repeat (4) @(negedge clk);
    mode = 3;
    for (int k = 0; k < 60000; k++) begin
      if ($urandom_range(0, 3) == 0) t_open = ($urandom_range(0, 2) == 0) ? 8'd0 : 8'($urandom);
      if ($urandom_range(0, 3) == 0) t_shut = ($urandom_range(0, 2) == 0) ? 8'd0 : 8'($urandom);
      if ($urandom_range(0, 200) == 0) begin       // (another rest: not checked while the old one is still on its way)
        mode = 0; rest = 8'($urandom_range(28, 200)); frame(0, 0); repeat (3) @(negedge clk); mode = 3;
      end
      if ($urandom_range(0, 40) == 0) analog = $urandom_range(0, 5) != 0;
      if ($urandom_range(0, 30) == 0) frame($urandom_range(0, 3) == 0, $urandom_range(0, 3) == 0);
      else @(negedge clk);
    end
    mode = 0;
    $display("triggers with a spring: %0d clocks in all, %0d differ", n, bad);
    if (bad == 0) $display("PASS"); else $display("FAIL");
    $finish;
  end
endmodule
