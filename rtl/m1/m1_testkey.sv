// SPDX-License-Identifier: GPL-3.0-or-later
//
// m1_testkey: the cabinet's test switch and its SERVICE button on the pad (lines of m1_pocket until 2026-12-03).
//
// THE TEST SWITCH puts a game into its test menu at once, whatever it is doing - on a cabinet it sits behind the
// coin door. Here it is the core menu's "Test button" alone (menu). (Until 2026-12-04 also L and R held for half
// a second, L alone in Virtua Fighter. The user: one way in, the core menu, as other Pocket arcade cores have it.)
//
// IN THE TEST MENU the games want two buttons: one moves the cursor, one enters and changes. The user's rule,
// 2026-12-04: the same two keys in every game -
//   B is "next" and A is "enter",
// and the game's own buttons are silent meanwhile (m1_pocket, by inmenu). Silent, because the test menus take
// some of them too (MAME, build/research_vr wwb_*, tb_*): Wing War's View 1 enters and its View 2 selects,
// Virtua Fighter's Up / Down move the cursor and its button 1 and Start enter. With X as "View" AND as SERVICE
// (the build of 2026-12-04, e13n) a press of X in Wing War's menu moved the cursor and, every fourth time, entered.
//   layer (Virtua Fighter, Star Wars Arcade, Wing War): B is SERVICE, A the test switch.
//   The racing games work their menu with two view buttons: m1_pocket gives them B and A there.
//
// START (2026-12-05): the game's own keys reach it in the menu now, Start too (the racing games' music test).
// Start still ends the menu's keys while the game draws - the case of the Test button pressed while a game was
// starting and did not follow - but only if A and B were not used since the keys began (used): a test page
// that draws (Star Wars' C.R.T. TEST, entered with A) keeps them.
//
// "IN ITS TEST MENU" is not a guess from the keys. A game that draws pictures sends the coprocessor commands all
// the time; in its test menu none (MAME, 2026-12-04: Virtua Fighter, Star Wars Arcade, Wing War, Virtua Racing -
// every page of the three games' menus, not one FIFO write; but Star Wars' C.R.T. TEST, which draws its colour bars
// with the coprocessor, from the fourth frame after the press that opens it). So:
//   INTO the menu: after a press of the test switch the game has ARM frames to be silent - QUIET frames without a
//   command. A press the game does not follow (it draws on) runs out: nothing is kept.
//   OUT of it:
//   1. THE GAME STARTS (boot): leaving its test menu by EXIT, every game here starts anew, and the first thing a
//      starting game does is set up the I/O board - it writes four bytes of the board's shared memory (1A-1D,
//      C00034-C0003A) that nothing else ever writes (MAME, build/research_vr/reg_pages.py: every page of the three
//      games' test menus to the end of the memory tests, a changed setting saved, the running games - not once;
//      after the EXIT press Wing War writes them 4 frames later, Star Wars 130, Virtua Fighter 304). The keys are
//      the game's again from that write on, and the press that chose EXIT counts no longer.
//   2. THE GAME DRAWS AGAIN: commands in RUN frames without a silence between them, begun after a silence and
//      more than ARM frames after the last press of the switch (for a game that should leave its menu without
//      starting anew). Commands that begin within ARM frames of a press are a test page that draws: they change
//      nothing, however long they go on.
//   (Until this was built the FIRST command after a silence ended the menu. But the games' routine that clears
//   the screen sends the coprocessor two commands - in one frame, then silence again - and Star Wars' MEMORY TEST
//   calls it when it is done, 36 seconds after the press: A was no test switch any more at "PUSH TEST BUTTON TO
//   EXIT". Found in MAME before it was met on the Pocket, 2026-12-04.)
//   (A press of the core menu's Test button while a game starts, less than ARM frames before its first picture,
//   would leave the keys in the menu with the game running. Start, with commands going, ends that.)
module m1_testkey #(
    parameter int QUIET = 16,                // frames without a command: the game draws no pictures
    parameter int ARM   = 64,                // frames after a press of the switch (< 128)
    parameter int RUN   = 8                  // frames with commands: the game draws again (< 16)
) (
    input  logic clk,
    input  logic rst,          // the system's reset
    input  logic tick,         // once a frame
    input  logic busy,         // the game sends the coprocessor a command (m1_sys tgp_cmd)
    input  logic boot,         // the game sets up the I/O board: it starts (m1_sys io_init)
    input  logic layer,        // the game's test menu wants SERVICE and the test switch
    input  logic k_a,
    input  logic k_b,
    input  logic start,        // a Start key (either player's)
    input  logic menu,         // the core menu's "Test button" holds the switch
    output logic test_sw,
    output logic inmenu = 1'b0,
    output logic service
);
  logic [4:0]  q = 5'd0;                     // frames since the last command
  wire         quiet = q == 5'(QUIET);
  logic [6:0]  arm = 7'd0;                   // frames left of the time after a press of the switch
  logic        seen = 1'b0;                  // a command in this frame
  logic        again = 1'b0;                 // commands began after a silence, long after the last press
  logic [3:0]  n = 4'd0;                     // frames with a command since then (stops at RUN)
  logic        used = 1'b0;                  // A or B pressed since the menu's keys began
  wire         key = inmenu && k_a;          // "enter" (a racing game's view button counts as the press too)

  assign test_sw = menu || (layer && key);
  assign service = inmenu && layer && k_b;

  always_ff @(posedge clk) begin
    if (busy) q <= 5'd0;
    else if (tick && !quiet) q <= q + 5'd1;
    if (tick) seen <= busy;
    else if (busy) seen <= 1'b1;
    if (rst) begin arm <= 7'd0; inmenu <= 1'b0; again <= 1'b0; n <= 4'd0; used <= 1'b0; end
    else begin
      if (boot) arm <= 7'd0;                                     // (the press that chose EXIT is over)
      else if (menu || key) arm <= 7'(ARM);
      else if (tick && arm != 7'd0) arm <= arm - 7'd1;
      if (busy && quiet && arm == 7'd0) begin again <= 1'b1; n <= 4'd0; end    // commands begin, long after the last press
      else if (quiet) again <= 1'b0;                             // silent again: the screen was cleared, no more
      else if (tick && again && seen && n != 4'(RUN)) n <= n + 4'd1;
      if (boot) inmenu <= 1'b0;                                  // the game starts
      else if (again && n == 4'(RUN)) inmenu <= 1'b0;            // the game draws again
      else if (start && !quiet && !used) inmenu <= 1'b0;        // (the Test button while the game started)
      else if (arm != 7'd0 && quiet) inmenu <= 1'b1;
      used <= inmenu && (used || k_a || k_b);
    end
  end
endmodule
