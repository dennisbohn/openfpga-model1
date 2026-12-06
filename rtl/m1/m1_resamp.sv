// SPDX-License-Identifier: GPL-3.0-or-later
//
// m1_resamp: the sound board's sources brought to the output's rate with the values between computed,
// and the mix (2026-11-24).
//
// The sample chips give a value every 896 clocks of the board's 40 MHz (44,643 a second), the YM3438 every
// 720 (55,556 a second); the Pocket takes 48,000 a second. Taken as they stood, every tone f came with a
// second one beside it (3.36 kHz + f for the chips): under a loud deep sound that was heard as a faint
// whistle. Here each source keeps its last two values and the clocks since the newer one came; when the
// output asks (`take`), the value on the line between the two at that moment is computed - the output is
// one input value behind. The mix: half the board's sum and the music, clamped. (Half: measured 2026-11-24
// on Star Wars Arcade's intro, the board's full sum was twice MAME's level - 8,587 against 4,224 RMS - and
// hit the clamp on the loud passages, while the music was at MAME's level.) The music at twice its level
// (2026-11-26): MAME gives it on channels of its own (the cabinet's own amplifier and speakers); in one
// stereo pair at MAME's level it went under - the user's recordings: title music peak -9.5 dB, RMS -30 dB
// against the effects' -10 dB.
// The twice was set by ear while m1_dsb played every piece at 58 of 127 (MAME's reading of the board's port
// E8, no volume at all). Since 2026-12-02 a piece has the volume the board's program gives it - 29 or 31 of
// 127 for the music of the stages, 47 for the title, 75 and 91 for three pieces recorded low - so the stages'
// music is 6 dB under what it was. The user on the device, 2026-12-03: the level is right as it is; twice
// stays. (Four times would put the stages' music back, 29 x 4 = 58 x 2, with 25 values of the ROM's 7 million
// beyond full scale: tried in the test bench only, not built.)
// One multiplier, nine steps a pair.
`default_nettype none

module m1_resamp #(
    parameter int T_PCM = 896,          // clocks between two values of the sample chips
    parameter int T_YM  = 720           // ... of the YM3438
) (
    input  wire                clk,
    input  wire                rst,
    input  wire                take,    // the output wants a pair (a pulse); out_l, out_r follow within 12 clocks
    input  wire                pcm_stb, // pcm_l, pcm_r are new (a pulse)
    input  wire signed [16:0]  pcm_l,   // both chips' sum
    input  wire signed [16:0]  pcm_r,
    input  wire                ym_stb,
    input  wire signed [15:0]  ym_l,
    input  wire signed [15:0]  ym_r,
    input  wire signed [15:0]  mus_l,   // the music board (already at the output's rate)
    input  wire signed [15:0]  mus_r,
    output reg  signed [15:0]  out_l = 16'sd0,
    output reg  signed [15:0]  out_r = 16'sd0
);
    localparam [15:0] K_PCM = 16'((1 << 24) / T_PCM);     // t * K >> 8: the part of the way, 16 bits
    localparam [15:0] K_YM  = 16'((1 << 24) / T_YM);

    // the last two values of the four lines (0 chips left, 1 chips right, 2 YM left, 3 YM right)
    reg  signed [16:0] prev [0:3], cur [0:3];
    reg  [9:0]  tp = 10'd0, ty = 10'd0;     // clocks since the newer value
    reg         pp = 1'b0, py = 1'b0;       // a new value waits (the computation is under way)
    reg  [3:0]  st = 4'd15;
    wire        busy = st != 4'd15;
    integer i;
    initial for (i = 0; i < 4; i = i + 1) begin prev[i] = 17'sd0; cur[i] = 17'sd0; end

    reg  signed [17:0] ma, mb;
    reg  signed [35:0] mp;
    reg  [15:0] fp, fy;                     // the part of the way, in 1/65536
    reg  signed [18:0] al, ar;
    wire signed [17:0] ip = 18'(mp >>> 16); // a difference times its part
    function automatic signed [17:0] diff(input [1:0] n);
        diff = 18'(cur[n]) - 18'(prev[n]);
    endfunction
    function automatic signed [15:0] sat(input signed [18:0] x);
        sat = x > 19'sd32767 ? 16'sd32767 : x < -19'sd32768 ? -16'sd32768 : x[15:0];
    endfunction

    // The multiplier's inputs are set in one step, its product is there two steps later:
    //   take  t of the chips, 1/T          0  t of the YM, 1/T
    //   1     the chips' part              2  the YM's part; line 0's difference and its part
    //   3     line 1's                     4  line 2's; left  = line 0 + music
    //   5     line 3's; right = line 1 + music
    //   6     left += line 2               7  right += line 3
    //   8     the pair: half the board's sum and the music, clamped
    always @(posedge clk) begin
        mp <= ma * mb;
        if (tp != 10'(T_PCM - 1)) tp <= tp + 10'd1;
        if (ty != 10'(T_YM - 1))  ty <= ty + 10'd1;
        if (pcm_stb) pp <= 1'b1;
        if (ym_stb)  py <= 1'b1;
        if (!busy && !take) begin
            if (pp || pcm_stb) begin
                prev[0] <= cur[0]; prev[1] <= cur[1]; cur[0] <= pcm_l; cur[1] <= pcm_r; tp <= 10'd0; pp <= 1'b0;
            end
            if (py || ym_stb) begin
                prev[2] <= cur[2]; prev[3] <= cur[3]; cur[2] <= 17'(ym_l); cur[3] <= 17'(ym_r); ty <= 10'd0; py <= 1'b0;
            end
        end
        if (take && !busy) begin
            st <= 4'd0;
            ma <= {8'd0, tp}; mb <= {2'b00, K_PCM};
        end else if (busy) begin
            st <= st + 4'd1;
            case (st)
                4'd0: begin ma <= {8'd0, ty}; mb <= {2'b00, K_YM}; end
                4'd1: fp <= mp[23:8];
                4'd2: begin fy <= mp[23:8]; ma <= diff(2'd0); mb <= {2'b00, fp}; end
                4'd3: begin ma <= diff(2'd1); mb <= {2'b00, fp}; end
                4'd4: begin ma <= diff(2'd2); mb <= {2'b00, fy}; al <= 19'(prev[0]) + 19'(ip); end
                4'd5: begin ma <= diff(2'd3); mb <= {2'b00, fy}; ar <= 19'(prev[1]) + 19'(ip); end
                4'd6: al <= al + 19'(prev[2]) + 19'(ip);
                4'd7: ar <= ar + 19'(prev[3]) + 19'(ip);
                4'd8: begin out_l <= sat((al >>> 1) + (19'(mus_l) <<< 1)); out_r <= sat((ar >>> 1) + (19'(mus_r) <<< 1)); st <= 4'd15; end
                default: st <= 4'd15;
            endcase
        end
        if (rst) begin st <= 4'd15; pp <= 1'b0; py <= 1'b0; out_l <= 16'sd0; out_r <= 16'sd0; end
    end

endmodule

`default_nettype wire
