// The input helper (rtl/m1/m1_inlayer.sv) with Virtua Racing's table (build/image/inlayer.mem):
// the game's memory writes and the keys as they come on the Pocket, the outputs against what
// MAME's measurements ask for.
`timescale 1ns/1ps
module tb_inlayer;
  logic clk = 0; always #5 clk = ~clk;
  logic rst = 0, enable = 1, nowheel = 0, cfg_we = 0, wr = 0, frame = 0;
  logic [5:0] cfg_addr; logic [31:0] cfg_data, wr_data; logic [25:2] wr_addr; logic [3:0] wr_mask;
  logic [15:0] keys = 0;
  wire active, wheel_take; wire [15:0] g; wire [7:0] wheel; wire [1:0] pass_lr;
  m1_inlayer dut (.*);

  // (2026-11-27: the rules have the Pocket's A and X swapped - "A" below is the key X, bit 6, and "X" the key A)
  localparam UP = 0, DOWN = 1, LEFT = 2, RIGHT = 3, A = 6, X = 4, L = 8, R = 9, SELECT = 14, START = 15;
  logic [31:0] tab [0:63];
  int fails = 0;

  task automatic frames(int n);
    repeat (n) begin repeat (400) @(posedge clk); frame <= 1; @(posedge clk); frame <= 0; end
    repeat (200) @(posedge clk);
  endtask
  task automatic poke(logic [25:0] a, logic [7:0] v);   // the game writes a byte
    @(posedge clk); wr <= 1; wr_addr <= a[25:2]; wr_data <= {4{v}}; wr_mask <= 4'b0001 << a[1:0];
    @(posedge clk); wr <= 0;
  endtask
  task automatic check(string what, logic ok);
    if (!ok) begin fails++; $display("FAIL %s [cnt %0d t %0d cur %0d sh3 %02x prev %04x] (active %b g %04x take %b wheel %0d pass %b)", what, dut.pulse_cnt, dut.pulse_t, dut.cur, dut.sh[3], dut.prev, active, g, wheel_take, wheel, pass_lr); end
    else $display("ok   %s  [cnt %0d t %0d cur %0d sh %02x %02x %02x %02x prev %04x]", what, dut.pulse_cnt, dut.pulse_t, dut.cur, dut.sh[0], dut.sh[1], dut.sh[2], dut.sh[3], dut.prev);
  endtask
  task automatic press(int k, int n = 3); keys[k] <= 1; frames(n); keys[k] <= 0; frames(2); endtask

  localparam STATE = 26'h501138, TEST = 26'h501058, CAMERA = 26'h501D02;
  int k, seen;
  initial begin
    $readmemh("build/image/inlayer.mem", tab);
    frames(2);
    check("no table: off", !active && pass_lr == 2'b11 && !wheel_take);
    for (int i = 0; i < 64; i++) begin @(posedge clk); cfg_we <= 1; cfg_addr <= i[5:0]; cfg_data <= tab[i]; end
    @(posedge clk); cfg_we <= 0;
    frames(2);
    check("table: on", active && g == 0 && !wheel_take && pass_lr == 2'b11);
    keys[START] <= 1; keys[L] <= 1; keys[A] <= 1; keys[UP] <= 1; frames(1);
    check("base map: start, shift down, A red, up yellow", g == (16'h1 << 4 | 16'h1 << 12 | 16'h1 << 5 | 16'h1 << 7));
    keys <= 0; frames(1);
    keys[X] <= 1; keys[DOWN] <= 1; frames(1);
    check("base map: X green, down blue", g == (16'h1 << 8 | 16'h1 << 6));
    keys <= 0; frames(1);

    // ---- a race: A changes the camera
    poke(STATE, 8'h14); poke(CAMERA, 8'h00); frames(1);
    check("race: wheel free", !wheel_take && pass_lr == 2'b11 && g == 0);
    keys[A] <= 1; frames(2);
    check("camera 0 -> VR3", g == 16'h1 << 7);
    frames(3); check("the pulse ends while A is held", g == 0);
    keys[A] <= 0; frames(8);
    poke(CAMERA, 8'h03); keys[A] <= 1; frames(2); check("camera 3 -> VR4", g == 16'h1 << 8); keys[A] <= 0; frames(10);
    poke(CAMERA, 8'h02); keys[A] <= 1; frames(2); check("camera 2 -> VR1", g == 16'h1 << 5); keys[A] <= 0; frames(10);
    poke(CAMERA, 8'h01); keys[A] <= 1; frames(2); check("camera 1 -> VR2", g == 16'h1 << 6); keys[A] <= 0; frames(10);

    // ---- a race: X, up and down do nothing (2026-11-27)
    poke(CAMERA, 8'h00);
    keys[X] <= 1; keys[UP] <= 1; keys[DOWN] <= 1; frames(2); check("race: X, up, down blocked", g == 0); keys <= 0; frames(2);
    // ---- "D-Pad helper: Off": the keys as before, but no mode takes the wheel
    nowheel <= 1; frames(2);
    keys[X] <= 1; frames(2); check("race, no wheel: X still blocked", g == 0); keys <= 0; frames(2);
    keys[A] <= 1; frames(2); check("race, no wheel: A still steps (camera 0 -> VR3)", g == 16'h1 << 7); keys <= 0; frames(10);
    poke(STATE, 8'h10); frames(3); check("select, no wheel: the wheel is free", active && !wheel_take && pass_lr == 2'b11);
    poke(STATE, 8'h14); nowheel <= 0; frames(3);

    // ---- the course select: three places, from the first, a key held before does nothing
    poke(STATE, 8'h03); frames(1);
    keys[RIGHT] <= 1; frames(2);
    poke(STATE, 8'h10); frames(3);
    check("select: starts at 128 with right held", wheel_take && wheel == 128 && pass_lr == 2'b00);
    frames(30); check("select: held from before, still 128", wheel == 128);
    keys[RIGHT] <= 0; frames(2);
    press(RIGHT); check("select: right -> 168", wheel == 168);
    keys[RIGHT] <= 1; frames(40); check("select: no repeat", wheel == 208); keys[RIGHT] <= 0; frames(2);
    press(RIGHT); check("select: stays at 208", wheel == 208);
    press(LEFT); check("select: left -> 168", wheel == 168);
    poke(STATE, 8'h12); frames(2); check("race again: wheel free", !wheel_take && pass_lr == 2'b11);
    poke(STATE, 8'h10); frames(2); check("select again: 128", wheel_take && wheel == 128);

    // ---- the name entry: 29 places from the 16th, a held key repeats
    poke(STATE, 8'h1C); frames(2); check("result: wheel free", !wheel_take);
    poke(STATE, 8'h1E); frames(2);
    check("name: starts at P (128)", wheel_take && wheel == 128);
    press(RIGHT); check("name: right -> Q (141)", wheel == 141);
    press(LEFT); press(LEFT); check("name: two left -> O (121)", wheel == 121);
    keys[LEFT] <= 1; frames(17); check("name: the press steps -> N (116), held 17 frames no more", wheel == 116);
    frames(2); check("name: held 19 frames -> M (112)", wheel == 112);
    frames(4); check("name: 4 more -> L (107)", wheel == 107);
    frames(120); check("name: stops at A (48)", wheel == 48);
    keys[LEFT] <= 0; frames(2);
    keys[RIGHT] <= 1; frames(200); keys[RIGHT] <= 0; frames(2); check("name: stops at END (206)", wheel == 206);
    poke(STATE, 8'h03); frames(2); check("after the name: off", !wheel_take && g == 0);

    // ---- the test menu: no mode of its own any more, the labelled keys of the base map
    poke(TEST, 8'h04); frames(2);
    check("test: no mode, wheel free", !wheel_take && pass_lr == 2'b11);
    keys[A] <= 1; frames(1); check("test: A -> red", g == 16'h1 << 5); keys <= 0; frames(1);
    keys[X] <= 1; frames(1); check("test: X -> green", g == 16'h1 << 8); keys <= 0; frames(1);

    // ---- a reset forgets the watches; the setting turns it off
    rst <= 1; frames(1); rst <= 0; frames(2); check("reset: no mode", active && !wheel_take && pass_lr == 2'b11);
    enable <= 0; frames(2); check("setting off", !active && pass_lr == 2'b11);
    if (fails == 0) $display("PASS"); else $display("FAILED: %0d", fails);
    $finish;
  end
endmodule
