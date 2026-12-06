// SPDX-License-Identifier: GPL-3.0-or-later
//
// m1_lever: the thrust lever of a game with flight controls (Star Wars Arcade, Wing War), moved by two
// keys and by a controller's analog triggers. The position is the board's value: 200 closed .. 28 fully
// open (MAME's range of Star Wars Arcade).
//
// THE KEYS. Once a frame the lever moves `step` counts towards where the keys want it: `open` to 28,
// `shut` to 200; with neither (or both) it stays where it is - or, with `spring`, goes back to `rest`.
//
// Why the step matters (MAME, 2026-12-02, build/swa_thr_test.lua): Star Wars Arcade does not only read
// where the lever is, it reads how fast it is pushed. A lever thrown forward (16 counts a frame, MAME's
// rate for a key, or at once) starts the boost - speed 300 and more, then 250; one moved 4 or 8 counts a
// frame never does, the speed only creeps to 250. And where the lever rests is the speed the ship cruises
// at: 200 (MAME's rest for a key) is the slowest, 96; 114, the middle, gives 168 - and the middle is where
// the cabinet's lever rests (its instruction card: arrows both ways, push away SLOW, pull FAST).
//
// THE TRIGGERS (`analog`: the controller has them; 0 = not touched .. 255).
//   with `spring` (the user, 2026-12-02: one to one, values in between only from analog controls): the
//     right trigger takes the lever from its rest to fully open over its whole travel, the left one from
//     its rest to closed. A key held goes first; both triggers at once are none.
//   without: as it was - the right trigger opens the lever from closed as far as it is pulled, where that
//     is further than the keys have put it.
// `out` is what the board gets (two clocks behind the triggers: values of a hand).
module m1_lever (
    input  logic       clk,
    input  logic       tick,        // once a frame
    input  logic       open,        // the key that opens the lever
    input  logic       shut,        // the key that closes it
    input  logic [7:0] step,        // counts a frame (172 and more: at once)
    input  logic       spring,      // without a key the lever goes to `rest`
    input  logic [7:0] rest,
    input  logic       analog,
    input  logic [7:0] t_open,      // the right trigger
    input  logic [7:0] t_shut,      // the left trigger
    output logic [7:0] pos = 8'd200,   // the keys' lever
    output logic [7:0] out = 8'd200
);
  // (a step towards the target, and the target itself where the step would pass it)
  wire [7:0] target = (open && !shut) ? 8'd28 : (shut && !open) ? 8'd200 : spring ? rest : pos;
  wire       up     = pos < target;
  wire signed [9:0] nxt = up ? $signed({2'b00, pos}) + $signed({2'b00, step}) : $signed({2'b00, pos}) - $signed({2'b00, step});
  wire       past   = up ? nxt >= $signed({2'b00, target}) : nxt <= $signed({2'b00, target});
  always_ff @(posedge clk) if (tick) pos <= past ? target : nxt[7:0];

  // a trigger's way: its value times the lever's way on that side, / 256 (with a spring times that way + 1,
  // so that a trigger pulled home, 255, gives the whole way)
  localparam logic [7:0] T_MIN = 8'h10;              // (a trigger at rest need not read 0)
  wire        r_on = analog && t_open > T_MIN;
  wire        l_on = analog && t_shut > T_MIN;
  wire [7:0]  tv   = (!spring || r_on) ? t_open : t_shut;
  wire [7:0]  span = !spring ? 8'd172 : r_on ? rest - 8'd27 : 8'd201 - rest;
  logic [15:0] prod;
  logic        r_q, one_q;
  wire  [7:0]  way = prod[15:8];
  always_ff @(posedge clk) begin
    prod  <= tv * span;
    r_q   <= r_on;
    one_q <= r_on != l_on;
    if (!spring)                        out <= (r_q && 8'd200 - way < pos) ? 8'd200 - way : pos;
    else if (open || shut || !one_q)    out <= pos;
    else                                out <= r_q ? rest - way : rest + way;      // (one adder: the way's sign)
  end
endmodule
