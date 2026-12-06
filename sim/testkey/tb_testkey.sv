// Testbench of rtl/m1/m1_testkey.sv (the test menu's keys). A frame is 8 clocks here, QUIET 16, ARM 64 and RUN 8
// frames as in the core.
//   1. both kinds of game (the racing games: layer 0; the others: layer 1), keys, coprocessor commands and resets
//      at random: the outputs against the rule written out here, every clock;
//   2. the cases by name, with the frame numbers MAME gave (2026-12-04): only the core menu's Test button opens
//      the menu; in the menu A and B count at once, and only there; Start in the menu changes nothing; a test page
//      that draws (Star Wars' C.R.T. TEST) keeps the keys; the screen being cleared (two commands in a frame: the
//      end of Star Wars' MEMORY TEST, 2,152 frames after the press) keeps them; EXIT ends them when the starting
//      game sets up the I/O board (Wing War 4 frames after the press, Star Wars 130, Virtua Fighter 304, the racing
//      games 309), and they stay the game's through its silent start; a game that draws again without starting
//      anew ends them after RUN frames with commands; a press the game does not follow runs out.
`timescale 1ns/1ps
module tb_testkey;
  localparam int HOLD = 40, QUIET = 16, ARM = 64, RUN = 8, FRAME = 8;
  logic clk = 1'b0;
  always #5 clk = !clk;
  logic rst = 1'b0, tick = 1'b0, busy = 1'b0, boot = 1'b0, layer = 1'b0;
  logic k_a = 1'b0, k_b = 1'b0, start = 1'b0, menu = 1'b0;
  wire  test_sw, inmenu, service;
  m1_testkey #(.QUIET(QUIET), .ARM(ARM), .RUN(RUN)) dut (.*);

  // a frame's tick every FRAME clocks
  int fc = 0;
  always @(negedge clk) begin fc = (fc + 1) % FRAME; tick = fc == 0; end

  // ---- the rule, a clock at a time
  int  r_q = 0, r_arm = 0, r_n = 0;
  bit  r_in = 1'b0, r_seen = 1'b0, r_again = 1'b0, r_used = 1'b0;
  wire r_key  = r_in && k_a;
  wire r_test = menu || (layer && r_key);
  wire r_svc  = r_in && layer && k_b;
  always @(posedge clk) begin
    if (busy) r_q <= 0; else if (tick && r_q != QUIET) r_q <= r_q + 1;
    if (tick) r_seen <= busy; else if (busy) r_seen <= 1'b1;
    if (rst) begin r_arm <= 0; r_in <= 1'b0; r_again <= 1'b0; r_n <= 0; r_used <= 1'b0; end
    else begin
      if (boot) r_arm <= 0; else if (menu || r_key) r_arm <= ARM; else if (tick && r_arm != 0) r_arm <= r_arm - 1;
      if (busy && r_q == QUIET && r_arm == 0) begin r_again <= 1'b1; r_n <= 0; end
      else if (r_q == QUIET) r_again <= 1'b0;
      else if (tick && r_again && r_seen && r_n != RUN) r_n <= r_n + 1;
      if (boot) r_in <= 1'b0;
      else if (r_again && r_n == RUN) r_in <= 1'b0;
      else if (start && r_q != QUIET && !r_used) r_in <= 1'b0;
      else if (r_arm != 0 && r_q == QUIET) r_in <= 1'b1;
      r_used <= r_in && (r_used || k_a || k_b);
    end
  end

  int bad = 0, n = 0;
  bit cmp = 1'b0;
  int presses = 0, moves = 0, menus = 0;    // (what the random keys reached)
  int outs_boot = 0, outs_run = 0;          // (the menu ended by a starting game, by a game that draws again)
  logic t_d = 1'b0, s_d = 1'b0, i_d = 1'b0;
  always @(posedge clk) begin
    #1;
    if (cmp) begin
      if (test_sw !== r_test || inmenu !== r_in || service !== r_svc) begin
        if (bad < 10) $display("clock %0d: test %0d in %0d service %0d, the rule %0d %0d %0d", n, test_sw, inmenu, service,
                               r_test, r_in, r_svc);
        bad++;
      end
      if (!layer && test_sw !== menu) begin
        if (bad < 10) $display("clock %0d: a racing game's test switch %0d, the Test button %0d", n, test_sw, menu);
        bad++;
      end
      if (!layer && service !== 1'b0) begin
        if (bad < 10) $display("clock %0d: SERVICE in a racing game", n);
        bad++;
      end
      if (test_sw && !t_d) presses++;
      if (service && !s_d) moves++;
      if (inmenu && !i_d) menus++;
      if (!inmenu && i_d && boot && !rst) outs_boot++;
      if (!inmenu && i_d && !boot && !rst && r_n == RUN) outs_run++;
      n++;
    end
    t_d <= test_sw; s_d <= service; i_d <= inmenu;
  end

  // keys at random; the game sends commands in stretches (it runs) and is silent in stretches (boot, test menu)
  task automatic noise(input int clocks);
    automatic int ta = 0, tx = 0, tm = 0, tb = 0, ts = 0, kind = 0;
    automatic bit running = 1'b1;
    for (int i = 0; i < clocks; i++) begin
      @(negedge clk); #1;
      if (ta == 0) begin k_a = $urandom_range(0, 2) == 0; ta = $urandom_range(1, 60); end else ta--;
      if (tx == 0) begin k_b = $urandom_range(0, 2) == 0; tx = $urandom_range(1, 60); end else tx--;
      if (ts == 0) begin start = $urandom_range(0, 9) == 0; ts = $urandom_range(1, 200); end else ts--;
      if (tm == 0) begin menu = $urandom_range(0, 30) == 0; tm = $urandom_range(1, HOLD); end else tm--;
      // the game sends commands in stretches: every frame, every other frame (30 pictures a second), or for a
      // frame or two alone (the screen is cleared); and is silent in stretches
      if (tb == 0) begin
        running = $urandom_range(0, 1) != 0; kind = $urandom_range(0, 3);
        tb = (running && kind == 3) ? $urandom_range(1, 2 * FRAME) : $urandom_range(1, 120 * FRAME);
      end else tb--;
      busy = running && $urandom_range(0, 3) == 0 && (kind != 1 || ((i / FRAME) & 1) == 0);
      boot = $urandom_range(0, 4000) == 0;
      rst = $urandom_range(0, 5000) == 0;
    end
    k_a = 1'b0; k_b = 1'b0; start = 1'b0; menu = 1'b0; busy = 1'b0; boot = 1'b0; rst = 1'b0;
  endtask
  task automatic frames(input int f);
    repeat (f * FRAME) @(negedge clk);
    #1;
  endtask
  // the game sends commands for f frames: one every other clock
  task automatic run(input int f);
    repeat (f * FRAME / 2) begin @(negedge clk); #1; busy = 1'b1; @(negedge clk); #1; busy = 1'b0; end
  endtask
  // to the beginning of a frame
  task automatic sync();
    do begin @(negedge clk); #1; end while (fc != 0);
  endtask
  // a game that draws 30 pictures a second: commands in every other frame (call sync first: a stretch of commands
  // that lies across the frames' boundary counts in both)
  task automatic run30(input int f);
    repeat (f / 2) begin run(1); frames(1); end
  endtask
  // the games' routine that clears the screen: two commands, then silence
  task automatic blip();
    repeat (2) begin @(negedge clk); #1; busy = 1'b1; @(negedge clk); #1; busy = 1'b0; end
  endtask
  // the starting game sets up the I/O board
  task automatic mark();
    @(negedge clk); #1; boot = 1'b1; @(negedge clk); #1; boot = 1'b0;
  endtask
  task automatic check(input string what, input logic is, input logic want);
    if (is !== want) begin $display("%s: %0d, expected %0d", what, is, want); bad++; end
  endtask
  task automatic reset();
    k_a = 1'b0; k_b = 1'b0; start = 1'b0; menu = 1'b0; busy = 1'b0; boot = 1'b0;
    rst = 1'b1; frames(1); rst = 1'b0; frames(1);
  endtask
  // a key for f frames
  task automatic tap_a(input int f); k_a = 1'b1; frames(f); k_a = 1'b0; endtask

  initial begin
    repeat (4) @(negedge clk);
    // 1. at random
    for (int kind = 0; kind < 2; kind++) begin
      layer = kind != 0;
      reset(); n = 0; presses = 0; moves = 0; menus = 0; outs_boot = 0; outs_run = 0; cmp = 1'b1;
      noise(900000);
      cmp = 1'b0;
      $display("%s: %0d clocks, %0d differ (the switch %0d times, in the menu %0d times, SERVICE %0d; out by a starting game %0d times, by pictures %0d)",
               kind == 0 ? "a racing game" : "another game", n, bad, presses, menus, moves,
               outs_boot, outs_run);
    end

    // 2. by name: a flight game
    layer = 1'b1; reset();
    run(40);
    k_a = 1'b1; k_b = 1'b1; run(20);            check("flight, the game runs: A", test_sw, 1'b0);
                                                check("flight, the game runs: X", service, 1'b0);
    k_a = 1'b0; k_b = 1'b0;
    menu = 1'b1; run(2); menu = 1'b0; run(2);   check("flight: the Test button, the game still runs", inmenu, 1'b0);
    k_a = 1'b1; run(2);                         check("flight: A before the game is silent", test_sw, 1'b0);
    k_a = 1'b0;
    frames(QUIET - 2);                          check("flight: silent, not yet long enough", inmenu, 1'b0);
    frames(4);                                  check("flight: in the menu", inmenu, 1'b1);
    k_a = 1'b1; #1;                             check("flight, menu: A is the test switch at once", test_sw, 1'b1);
    k_a = 1'b0; #1;                             check("flight, menu: A let go", test_sw, 1'b0);
    k_b = 1'b1; #1;                             check("flight, menu: X is SERVICE", service, 1'b1);
    k_b = 1'b0;
    start = 1'b1; frames(3); start = 1'b0;      check("flight, menu: Start changes nothing", inmenu, 1'b1);
    frames(4 * ARM);                            check("flight: the menu stays as long as the game is silent", inmenu, 1'b1);
    // a test page that draws with the coprocessor (Star Wars' C.R.T. TEST: commands from the 4th frame after the
    // press, as long as the page is shown)
    tap_a(6); frames(4); run(600);              check("flight: a test page that draws keeps the keys", inmenu, 1'b1);
    start = 1'b1; run(3); start = 1'b0;         check("flight: Start on a drawing page entered with A", inmenu, 1'b1);
    k_a = 1'b1; #1;                             check("flight, drawing page: A is the test switch", test_sw, 1'b1);
    run(6); k_a = 1'b0; run(300);               check("flight: its second page", inmenu, 1'b1);
    k_a = 1'b1; run(6); k_a = 1'b0; frames(40); check("flight: back in the menu's list", inmenu, 1'b1);
    k_b = 1'b1; #1;                             check("flight, back in the list: X", service, 1'b1);
    k_b = 1'b0;
    // Star Wars' MEMORY TEST: 2,152 frames after the press that opens it the screen is cleared (two commands in a
    // frame), then "PUSH TEST BUTTON TO EXIT" for as long as one likes
    tap_a(6); frames(2146); blip(); frames(2);  check("flight: the memory test clears the screen", inmenu, 1'b1);
    frames(300);                                check("flight: the memory test waits for the test button", inmenu, 1'b1);
    k_a = 1'b1; #1;                             check("flight, memory test done: A is the test switch", test_sw, 1'b1);
    frames(6); k_a = 1'b0; frames(100);
    blip(); frames(1); blip(); frames(40);      check("flight: cleared twice, long after a press", inmenu, 1'b1);
    k_b = 1'b1; #1;                             check("flight, after that: X", service, 1'b1);
    k_b = 1'b0;
    // EXIT in Star Wars: the press; 130 frames later the starting game sets up the I/O board; a frame later it
    // clears the screen; 815 silent frames; the screen again; 272 frames later its pictures, 30 a second
    tap_a(6); frames(124);                      check("flight: after EXIT, before the game starts", inmenu, 1'b1);
    mark();                                     check("flight: the game starts", inmenu, 1'b0);
    k_a = 1'b1; k_b = 1'b1; frames(2);          check("flight, starting: A", test_sw, 1'b0);
                                                check("flight, starting: X", service, 1'b0);
    k_a = 1'b0; k_b = 1'b0;
    blip(); frames(400);                        check("flight: the starting game's silence", inmenu, 1'b0);
    k_a = 1'b1; frames(3);                      check("flight, silent start: A is no test switch", test_sw, 1'b0);
    k_a = 1'b0; frames(412);
    blip(); frames(272);                        check("flight: before its first pictures", inmenu, 1'b0);
    run30(60);
    k_a = 1'b1; k_b = 1'b1; run(4);             check("flight, runs again: A", test_sw, 1'b0);
                                                check("flight, runs again: X", service, 1'b0);
    k_a = 1'b0; k_b = 1'b0;
    frames(4 * QUIET);                          check("flight: silent without a press (a screen without pictures)", inmenu, 1'b0);
    // a press the game does not follow
    run(4); menu = 1'b1; run(2); menu = 1'b0;
    run(ARM + 4);
    frames(4 * QUIET);                          check("flight: a press that ran out", inmenu, 1'b0);
    // the core menu's button while the game is silent (it starts): the menu's keys at once ...
    menu = 1'b1; frames(2); menu = 1'b0; frames(1);
                                                check("flight: Test button while silent", inmenu, 1'b1);
    // ... and if the game's pictures begin within the time after the press, the keys stay - until Start
    frames(20); run(200);                       check("flight: pictures soon after such a press", inmenu, 1'b1);
    start = 1'b1; run(2); start = 1'b0; run(2); check("flight: Start with the game running", inmenu, 1'b0);
    frames(2 * QUIET); menu = 1'b1; frames(2); menu = 1'b0; frames(1);
                                                check("flight: in the menu again", inmenu, 1'b1);
    rst = 1'b1; frames(1); rst = 1'b0; frames(1);
                                                check("flight: the system's reset", inmenu, 1'b0);
    // EXIT in Wing War: the game starts 4 frames after the press, A still held, and is silent for 230 more
    menu = 1'b1; frames(2); menu = 1'b0; frames(QUIET + 2);
                                                check("flight: in the menu once more", inmenu, 1'b1);
    k_a = 1'b1; frames(4); mark();              check("flight: the game starts under the pressed A", inmenu, 1'b0);
                                                check("flight: ... which is no test switch any more", test_sw, 1'b0);
    frames(8); k_a = 1'b0; frames(QUIET + 8);   check("flight: the EXIT press does not bring the menu back", inmenu, 1'b0);
    frames(200);                                check("flight: silent start", inmenu, 1'b0);
    k_a = 1'b1; k_b = 1'b1; #1;                 check("flight, silent start: A", test_sw, 1'b0);
                                                check("flight, silent start: X", service, 1'b0);
    k_a = 1'b0; k_b = 1'b0; run(30);            check("flight: its pictures", inmenu, 1'b0);
    // the board is set up 16 times while Wing War starts from power-on: nothing comes of it, and the Test button
    // works right after
    reset(); repeat (16) begin mark(); frames(8); end
                                                check("flight: power-on", inmenu, 1'b0);
    menu = 1'b1; frames(2); menu = 1'b0; frames(QUIET + 2);
                                                check("flight: Test button after the start", inmenu, 1'b1);
    // a game that leaves its menu without starting anew: its pictures end the menu after RUN frames with commands
    frames(2 * ARM); run(RUN - 2);              check("flight: pictures begin, not yet long enough", inmenu, 1'b1);
    k_a = 1'b1; #1;                             check("flight: A still the switch", test_sw, 1'b1);
    k_a = 1'b0; frames(QUIET + 4);              // (which the game follows: silent again)
                                                check("flight: in the menu still", inmenu, 1'b1);
    frames(2 * ARM); run(RUN + 2);              check("flight: the game draws again", inmenu, 1'b0);
    frames(2 * QUIET); menu = 1'b1; frames(2); menu = 1'b0; frames(QUIET + 2);
                                                check("flight: and the menu again", inmenu, 1'b1);
    frames(2 * ARM); sync(); run30(2 * RUN - 4);
                                                check("flight: 30 pictures a second, not yet long enough", inmenu, 1'b1);
    run30(8);                                   check("flight: 30 pictures a second, the game draws again", inmenu, 1'b0);

    // Virtua Fighter: EXIT, 304 frames later the starting game sets up the I/O board and clears the screen, 195
    // frames later its pictures
    layer = 1'b1; reset();
    run(40);
    menu = 1'b1; run(2); menu = 1'b0; frames(QUIET + 2);
                                                check("VF: in the menu", inmenu, 1'b1);
    k_b = 1'b1; #1;                             check("VF, menu: B is SERVICE", service, 1'b1);
    k_b = 1'b0;
    tap_a(6); frames(298);                      check("VF: after EXIT, before the game starts", inmenu, 1'b1);
    mark();                                     check("VF: the game starts", inmenu, 1'b0);
    blip(); frames(1); blip(); frames(100);
    k_a = 1'b1; k_b = 1'b1; frames(2);          check("VF, silent start: A", test_sw, 1'b0);
                                                check("VF, silent start: B", service, 1'b0);
    k_a = 1'b0; k_b = 1'b0; frames(93); run(20); check("VF: the game runs again", inmenu, 1'b0);

    // a racing game: the menu is seen as in the others (m1_pocket gives the view buttons B and A there), SERVICE
    // and the test switch are not pressed; A keeps the time after a press alive (a page that draws); EXIT, 309
    // frames later the mark
    layer = 1'b0; reset();
    run(40); k_a = 1'b1; k_b = 1'b1; run(4);    check("racing, the game runs", inmenu, 1'b0);
    k_a = 1'b0; k_b = 1'b0;
    menu = 1'b1; frames(2); menu = 1'b0; frames(QUIET + 2);
                                                check("racing: silent after a press", inmenu, 1'b1);
    k_a = 1'b1; k_b = 1'b1; #1;                 check("racing: A is not the switch", test_sw, 1'b0);
                                                check("racing: B is not SERVICE", service, 1'b0);
    k_a = 1'b0; k_b = 1'b0;
    frames(4 * ARM); tap_a(6); frames(4); run(300);
                                                check("racing: a page that draws after A", inmenu, 1'b1);
    frames(QUIET + 4); tap_a(6); frames(303);   check("racing: after EXIT, before the game starts", inmenu, 1'b1);
    mark();                                     check("racing: the game starts", inmenu, 1'b0);
    run(100);                                   check("racing: it runs", inmenu, 1'b0);

    if (bad == 0) $display("PASS"); else $display("FAIL: %0d", bad);
    $finish;
  end
endmodule
