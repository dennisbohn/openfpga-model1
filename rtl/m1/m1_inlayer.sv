// SPDX-License-Identifier: GPL-3.0-or-later
//
// m1_inlayer: the input helper between the Pocket's keys and the game's inputs. What it does is
// data: a table of 64 words in a file of its own next to the game's image (tools/inlayer.py makes
// it from games/<game>/input_layer.json; the Pocket's loader writes it here on its way to the memory).
// Nothing in here knows a game.
//
// The table (words):
//    0        the magic "IL01"; without it the helper is off (`active` low)
//    1-4      the watches: byte addresses [25:0] of the game's memory. The V60's writes to them
//             are seen at the system's memory port and kept here (a watch reads 0 after a reset)
//    5, 6     the base map: for the keys 0-7 and 8-15 (the bits of cont1_key) the game input each
//             presses, a nibble a key: 0-7 are IN0's bits, 8-15 IN1's
//    7        [15:0] the keys the base map holds
//    8-23     four modes of four words, the first whose condition holds is the current one:
//               c0  [31] used, [25:24] watch, [15:8] mask, [7:0] value: (watch & mask) == value
//               c1  [31] a second condition that must hold too, same fields
//               a0  [31] the wheel is the helper's: one of a list of positions, [30] a held key
//                   repeats, [23:16] the place it starts at when the mode begins, [15:8] the
//                   list's length, [7:0] its first byte in the positions
//               a1  [15:0] keys that the base map and the normal wheel do not get in this mode
//    24-31    eight entries:
//               [31] used, [30] kind, [29:27] the mode it belongs to (7: all, also none),
//               [26:23] key
//               kind 0: the key holds the game input [19:16]
//               kind 1: a press of the key pulses the game input that the watch [22:21] picks:
//                       nibble (watch & 3) of [15:0] (the camera button: the next camera's own)
//    48-63    the positions: wheel values, a byte each, the low byte of a word first
//
// The table is walked over and over (about 70 clocks a pass), so a key reaches the game without
// a frame's delay; `frame` only counts the pulses' and the repeats' time. In a mode with a
// wheel list left and right step through it; the place is set to the mode's start when the mode
// begins, and a key that was already down then does nothing until it has been released.
`default_nettype none

module m1_inlayer (
    input  wire         clk,
    input  wire         rst,            // the system's reset: the watches read 0 again
    input  wire         enable,         // a table has been loaded
    input  wire         nowheel,        // the core's setting "D-Pad helper: Off": no mode takes the wheel (the
                                        // keys stay as the rules have them)

    // the table, from the loader
    input  wire         cfg_we,
    input  wire [5:0]   cfg_addr,
    input  wire [31:0]  cfg_data,

    // a write of the system to its memory (taken in this clock)
    input  wire         wr,
    input  wire [25:2]  wr_addr,
    input  wire [31:0]  wr_data,
    input  wire [3:0]   wr_mask,

    input  wire         frame,          // a pulse a frame
    input  wire [15:0]  keys,           // cont1_key[15:0]

    output reg          active = 1'b0,  // the table is there and the helper is on
    output reg  [15:0]  g = 16'd0,      // the game's inputs, pressed: [7:0] IN0, [15:8] IN1
    output reg          wheel_take = 1'b0,
    output reg  [7:0]   wheel = 8'h80,
    output reg  [1:0]   pass_lr = 2'b11 // right, left may turn the normal wheel
);
    localparam [31:0] MAGIC = 32'h494C3031;
    localparam [4:0]  REP_FIRST = 5'd18, REP_NEXT = 5'd4;   // frames until a held key repeats
    localparam [3:0]  PULSE = 4'd10, PULSE_ON = 4'd6;       // a pulse: 4 frames down, 6 up

    reg  [31:0] cfg [0:63];
    reg  [5:0]  ra;
    reg  [31:0] q = 32'd0;
    always @(posedge clk) begin
        if (cfg_we) cfg[cfg_addr] <= cfg_data;
        q <= cfg[ra];
    end

    // ------------------------------------------------------------------ the watches
    reg  [25:0] wa [0:3];
    reg  [7:0]  sh [0:3];
    integer i;
    always @(posedge clk) begin
        for (i = 0; i < 4; i = i + 1)
            if (rst) sh[i] <= 8'd0;
            else if (wr && wr_addr == wa[i][25:2] && wr_mask[wa[i][1:0]]) sh[i] <= wr_data[8 * wa[i][1:0] +: 8];
    end

    // ------------------------------------------------------------------ the walk
    localparam [3:0] S_MAGIC = 4'd0, S_WATCH = 4'd1, S_C0 = 4'd2, S_C1 = 4'd3, S_A0 = 4'd4, S_A1 = 4'd5,
                     S_B0 = 4'd6, S_B1 = 4'd7, S_B2 = 4'd8, S_KEYS = 4'd9, S_ENT = 4'd10, S_STEP = 4'd11,
                     S_POS = 4'd12, S_END = 4'd13;
    reg  [3:0]  st = S_MAGIC;
    reg  [3:0]  n = 4'd0;               // watch, mode, key or entry in turn
    reg         ok = 1'b0;
    reg         t0 = 1'b0, found = 1'b0, mine = 1'b0;
    reg  [2:0]  sel = 3'd4, cur = 3'd4; // the mode (4: none)
    reg         l_take = 1'b0, l_rep = 1'b0, n_take = 1'b0, n_rep = 1'b0;
    reg  [7:0]  l_start = 8'd0, l_len = 8'd0, l_off = 8'd0, n_start = 8'd0, n_len = 8'd0, n_off = 8'd0;
    reg  [15:0] blk = 16'd0, n_blk = 16'd0, vm = 16'd0;
    reg  [15:0] gn = 16'd0, prev = 16'd0;
    reg  [7:0]  idx = 8'd0;
    reg  [1:0]  armed = 2'b00;          // right, left: released since the mode began
    reg  [4:0]  rep [0:1];
    reg  [3:0]  pulse_cnt = 4'd0, pulse_t = 4'd0;
    reg  [15:0] ks = 16'd0;             // the keys of this walk
    reg         ft = 1'b0;              // a frame has passed since the last walk
    initial begin rep[0] = 5'd0; rep[1] = 5'd0; for (i = 0; i < 4; i = i + 1) begin wa[i] = 26'd0; sh[i] = 8'd0; end end

    wire        term = (sh[q[25:24]] & q[15:8]) == q[7:0];
    wire [7:0]  pp = l_off + idx;       // the position's byte
    wire [1:0]  e_w = q[22:21];
    wire [1:0]  e_v = sh[e_w][1:0];
    // left is key 2, right key 3
    wire [1:0]  lr = ks[3:2];
    reg  [1:0]  stepn;                  // right, left step now

    always @(*) begin
        ra = 6'd0;
        case (st)
        S_MAGIC: ra = 6'd0;
        S_WATCH: ra = 6'd1 + {2'd0, n};
        S_C0:    ra = 6'd8 + {n[1:0], 2'd0};
        S_C1:    ra = 6'd9 + {n[1:0], 2'd0};
        S_A0:    ra = 6'd10 + {n[1:0], 2'd0};
        S_A1:    ra = 6'd11 + {n[1:0], 2'd0};
        // (the base map's two words are read again for every key instead of being kept in 64 registers:
        // the keys the map holds first, then the low word for the keys 0-7 and the high one for 8-15)
        S_B0:    ra = 6'd7;
        S_B1:    ra = 6'd5;
        S_B2:    ra = 6'd5;
        S_KEYS:  ra = n >= 4'd7 ? 6'd6 : 6'd5;
        S_ENT:   ra = 6'd24 + {3'd0, n[2:0]};
        S_POS:   ra = 6'd48 + pp[7:2];
        default: ra = 6'd0;
        endcase
        for (i = 0; i < 2; i = i + 1)
            stepn[i] = lr[i] && armed[i] && (!prev[2 + i] || (l_rep && rep[i] == REP_FIRST));
    end

    // A state's word arrives with the next state: the comments name the word that q holds.
    always @(posedge clk) begin
        case (st)
        S_MAGIC: begin st <= S_WATCH; n <= 4'd0; ks <= keys; end
        S_WATCH: begin                                   // q: the magic, then the watches 0-2
            if (n == 4'd0) ok <= q == MAGIC; else wa[n[1:0] - 2'd1] <= q[25:0];
            n <= n + 4'd1;
            if (n == 4'd4) begin st <= S_C0; n <= 4'd0; found <= 1'b0; sel <= 3'd4; end
        end
        S_C0: begin                                      // q: the mode before's a1 (n > 0)
            if (n != 4'd0 && mine) n_blk <= q[15:0];
            st <= S_C1;
        end
        S_C1: begin t0 <= q[31] && term; st <= S_A0; end // q: c0
        S_A0: begin                                      // q: c1
            mine <= !found && t0 && (!q[31] || term);
            if (!found && t0 && (!q[31] || term)) begin found <= 1'b1; sel <= {1'b0, n[1:0]}; end
            st <= S_A1;
        end
        S_A1: begin                                      // q: a0
            if (mine) begin n_take <= q[31]; n_rep <= q[30]; n_start <= q[23:16]; n_len <= q[15:8]; n_off <= q[7:0]; end
            n <= n + 4'd1;
            st <= n == 4'd3 ? S_B0 : S_C0;
        end
        S_B0: begin                                      // q: the last mode's a1
            if (mine) n_blk <= q[15:0];
            st <= S_B1;
        end
        S_B1: begin                                      // q: the keys the base map holds; the mode is known
            vm <= q[15:0];
            if (sel != cur) begin
                cur <= sel; idx <= found ? n_start : 8'd0; armed <= 2'b00; rep[0] <= 5'd0; rep[1] <= 5'd0;
            end
            l_take <= found && n_take && !nowheel; l_rep <= n_rep; l_start <= n_start; l_len <= n_len; l_off <= n_off;
            blk <= found ? n_blk : 16'd0;
            st <= S_B2;
        end
        S_B2: begin st <= S_KEYS; n <= 4'd0; gn <= 16'd0; end
        S_KEYS: begin                                    // q: the base map's word with key n's nibble
            if (ks[n] && vm[n] && !blk[n]) gn[q[4 * n[2:0] +: 4]] <= 1'b1;
            n <= n + 4'd1;
            if (n == 4'd15) begin st <= S_ENT; n <= 4'd0; end
        end
        S_ENT: begin                                     // q: the entry before (n > 0)
            if (n != 4'd0 && q[31] && (q[29:27] == cur || q[29:27] == 3'd7)) begin
                if (!q[30]) begin
                    if (ks[q[26:23]]) gn[q[19:16]] <= 1'b1;
                end else if (ks[q[26:23]] && !prev[q[26:23]] && pulse_cnt == 4'd0) begin
                    pulse_t <= q[4 * e_v +: 4]; pulse_cnt <= PULSE;
                end
            end
            n <= n + 4'd1;
            if (n == 4'd8) st <= S_STEP;
        end
        S_STEP: begin                                    // the wheel's place
            if (l_take) begin
                if (stepn[0] && !stepn[1] && idx != 8'd0) idx <= idx - 8'd1;
                if (stepn[1] && !stepn[0] && idx + 8'd1 < l_len) idx <= idx + 8'd1;
            end
            for (i = 0; i < 2; i = i + 1) begin
                if (!lr[i]) begin armed[i] <= 1'b1; rep[i] <= 5'd0; end
                else if (rep[i] == REP_FIRST) rep[i] <= REP_FIRST - REP_NEXT;
                else if (ft && armed[i]) rep[i] <= rep[i] + 5'd1;
            end
            if (ft && pulse_cnt != 4'd0) pulse_cnt <= pulse_cnt - 4'd1;
            ft <= 1'b0;
            st <= S_POS;
        end
        S_POS: st <= S_END;
        S_END: begin                                     // q: the position's word
            active <= ok && enable;
            g <= gn | ((pulse_cnt > PULSE_ON ? 16'd1 : 16'd0) << pulse_t);
            wheel_take <= ok && enable && l_take;
            wheel <= q[8 * pp[1:0] +: 8];
            pass_lr <= (ok && enable) ? ~blk[3:2] & {2{!l_take}} : 2'b11;
            prev <= ks;
            st <= S_MAGIC;
        end
        default: st <= S_MAGIC;
        endcase
        if (frame) ft <= 1'b1;          // (after the walk's own: a frame is not lost)
        if (rst) begin cur <= 3'd4; pulse_cnt <= 4'd0; end
    end
endmodule

`default_nettype wire
