// SPDX-License-Identifier: GPL-3.0-or-later
//
// m1_cheat: the core menu's CHEATS. A game's cheats are a MAME cheat file (games/<game>/cheats.xml), tried in MAME
// first; tools/cheats.py makes the part of it this circuit understands into a table of rules, which the Pocket
// loads with the game (<game>_cheats.bin, data slot 4, to 1140_7000). Nothing here knows a game.
//
// A rule is one masked write of a 32-bit word of the V60's memory (two words in the table):
//   word 0   [31:30] 1 "run": in every frame while its cheat is on
//                    2 "on":  once when its cheat is switched on
//                    3 "off": once when it is switched off (it undoes "on")
//            [29:26] the cheat (its bit of `enable`)      [25:22] the bytes written   [21:0] the address / 4
//   word 1   the bytes
// The table: "M1CH", the number of rules, the rules (at most 62).
//
// Once a frame (tick; the vertical blanking begins) the rules are gone through in the table's order, as MAME runs a
// cheat's actions between two frames. While that pass lasts (hold) the system gets no memory job, so that its
// writes stand together: a patch of several words is never seen half made by a read after the pass began.
// (A V60 instruction whose first word was fetched just before the pass and whose second comes after it could still
// see both versions, if the patch changes that very instruction - a matter of a microsecond at the moment a cheat
// is switched; MAME switches between two instructions.)
// Without a table, or with every cheat off and none to undo, there is no pass at all.
module m1_cheat (
    input  logic        clk,
    input  logic        rst,            // the system is in reset: no pass
    input  logic        clear,          // a game is being loaded: the table and what was switched on are forgotten

    // the table as the Pocket writes it (word n of the file; the bytes of a word in the file's order, lowest first)
    input  logic        cfg_we,
    input  logic [6:0]  cfg_addr,
    input  logic [31:0] cfg_data,

    input  logic [15:0] enable,         // the cheats that are on (the core menu's "Enable cheats": all or none)
    input  logic        tick,           // one clock a frame

    output logic        hold,           // a pass: the memory is this circuit's
    output logic        job_valid,      // a write; taken in the clock where job_ready is high too
    input  logic        job_ready,
    output logic [21:0] job_addr,       // the word's address / 4
    output logic [31:0] job_wdata,
    output logic [3:0]  job_mask
);
  localparam logic [31:0] MAGIC = 32'h4843_314D;        // "M1CH"

  logic [31:0] tab [0:127];
  logic [31:0] tq;
  logic [6:0]  ta;
  always_ff @(posedge clk) begin
    if (cfg_we) tab[cfg_addr] <= cfg_data;
    tq <= tab[ta];
  end

  logic        have;                    // the table is one
  logic [5:0]  count;
  logic [15:0] applied;                 // the cheats whose "on" rules have been done
  always_ff @(posedge clk) begin
    if (clear) begin have <= 1'b0; count <= 6'd0; end
    else if (cfg_we && cfg_addr == 7'd0) have <= cfg_data == MAGIC;
    else if (cfg_we && cfg_addr == 7'd1) count <= (cfg_data > 32'd62) ? 6'd62 : cfg_data[5:0];
  end

  typedef enum logic [1:0] { S_IDLE, S_A0, S_Q0, S_JOB } st_t;
  st_t         st;
  logic [5:0]  idx;
  logic [15:0] en;                      // `enable` as the pass began
  logic [31:0] w0;
  wire  [1:0]  kind = tq[31:30];
  wire         on   = en[tq[29:26]];
  wire         was  = applied[tq[29:26]];
  wire         act  = (kind == 2'd1 && on) || (kind == 2'd2 && on && !was) || (kind == 2'd3 && was && !on);

  assign hold      = st != S_IDLE;
  assign job_valid = st == S_JOB;
  assign job_addr  = w0[21:0];
  assign job_mask  = w0[25:22];
  assign job_wdata = tq;
  // the rule's word 0, and its word 1 from the clock that finds the rule is to be done until its write is taken
  assign ta        = ((st == S_Q0 && act) || st == S_JOB) ? {idx, 1'b1} + 7'd2 : {idx, 1'b0} + 7'd2;

  always_ff @(posedge clk) begin
    if (clear) begin st <= S_IDLE; applied <= 16'd0; end
    else if (rst) st <= S_IDLE;
    else case (st)
      S_IDLE: if (tick && have && count != 6'd0 && (enable | applied) != 16'd0) begin
                en <= enable; idx <= 6'd0; st <= S_A0;
              end
      S_A0:   st <= S_Q0;                               // the rule's word 0 is at tq in the next clock
      S_Q0:   begin
                w0 <= tq;
                if (act) st <= S_JOB;                   // (its word 1 is asked for in this clock: at tq in the next)
                else if (idx + 6'd1 == count) begin applied <= en; st <= S_IDLE; end
                else begin idx <= idx + 6'd1; st <= S_A0; end
              end
      S_JOB:  if (job_ready) begin
                if (idx + 6'd1 == count) begin applied <= en; st <= S_IDLE; end
                else begin idx <= idx + 6'd1; st <= S_A0; end
              end
      default: st <= S_IDLE;
    endcase
  end
endmodule
