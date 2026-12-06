// SPDX-License-Identifier: GPL-3.0-or-later
//
// m1_stats: three counters over the picture's top left corner in a test build (rtl/m1/m1_pocket.sv,
// VERILOG_MACRO M1_STATS=1, the core menu's "Overlay (Test)"):
//
//     000 30 002
//
// left    3D pictures that were not finished at their vd (dropped frames) since the core started, up to 999
// middle  new 3D pictures the display took in the last second (58 frames): the game's own rate
// right   blanking interrupts held back for string instructions since the core started (m1_sys vb_hold),
//         up to 999
//
// Made small (2026-12-01: the line of text with the 3D layer's frame times in percent that stood here did not
// fit beside the rest any more): the counters count in decimal digits, the digits are 3 x 5 dots shown twice
// as large in cells of 8 dots, at lines TOP..TOP+9, white on black.
`default_nettype none

module m1_stats #(
    parameter [9:0] TOP = 10'd16
) (
    input  wire         clk,
    input  wire         vb,                    // a pulse once a frame
    input  wire         missed,
    input  wire         taken,
    input  wire         hold,                  // a blanking interrupt is held back (a pulse)
    input  wire [9:0]   dx,                    // the dot on show
    input  wire [9:0]   dy,
    output wire         txt_on,                // inside the box
    output wire [23:0]  txt_rgb
);
    // a number of three decimal digits plus one, staying at 999
    function automatic [11:0] inc3(input [11:0] v);
        begin
            if (v == 12'h999)            inc3 = v;
            else if (v[7:0] == 8'h99)    inc3 = {v[11:8] + 4'd1, 8'h00};
            else if (v[3:0] == 4'h9)     inc3 = {v[11:8], v[7:4] + 4'd1, 4'h0};
            else                         inc3 = {v[11:4], v[3:0] + 4'd1};
        end
    endfunction
    reg [11:0] l_cnt = 12'd0, h_cnt = 12'd0;
    reg [7:0]  f_cur = 8'd0, f_last = 8'd0;
    reg [5:0]  fw = 6'd0;
    wire [11:0] f_inc = inc3({4'd0, f_cur});
    always @(posedge clk) begin
        if (missed) l_cnt <= inc3(l_cnt);
        if (hold)   h_cnt <= inc3(h_cnt);
        if (vb && fw == 6'd57) begin fw <= 6'd0; f_last <= taken ? f_inc[7:0] : f_cur; f_cur <= 8'd0; end
        else begin
            if (vb) fw <= fw + 6'd1;
            if (taken && f_cur != 8'h99) f_cur <= f_inc[7:0];
        end
    end

    function automatic [14:0] glyph(input [3:0] d);
        case (d)
        4'd0:    glyph = 15'b111_101_101_101_111;
        4'd1:    glyph = 15'b010_110_010_010_111;
        4'd2:    glyph = 15'b111_001_111_100_111;
        4'd3:    glyph = 15'b111_001_111_001_111;
        4'd4:    glyph = 15'b101_101_111_001_001;
        4'd5:    glyph = 15'b111_100_111_001_111;
        4'd6:    glyph = 15'b111_100_111_101_111;
        4'd7:    glyph = 15'b111_001_001_001_001;
        4'd8:    glyph = 15'b111_101_111_101_111;
        default: glyph = 15'b111_101_111_001_111;
        endcase
    endfunction
    // two register stages: a dot comes every fifth clock and dx, dy hold that long
    wire [9:0] ry = dy - TOP;
    reg  [3:0] dig = 4'd0;
    reg        none = 1'b1, in_box = 1'b0;
    reg  [3:0] bit_i = 4'd0;
    always @(posedge clk) begin
        in_box <= dy >= TOP && dy < TOP + 10'd10 && dx < 10'd80;
        none   <= dx[2:1] == 2'd3;
        bit_i  <= 4'd14 - ({1'b0, ry[3:1]} + {ry[3:1], 1'b0} + {2'd0, dx[2:1]});     // 14 - (3 * row + column)
        case (dx[6:3])
        4'd0:    dig <= l_cnt[11:8];
        4'd1:    dig <= l_cnt[7:4];
        4'd2:    dig <= l_cnt[3:0];
        4'd4:    dig <= f_last[7:4];
        4'd5:    dig <= f_last[3:0];
        4'd7:    dig <= h_cnt[11:8];
        4'd8:    dig <= h_cnt[7:4];
        4'd9:    dig <= h_cnt[3:0];
        default: begin dig <= 4'd0; none <= 1'b1; end
        endcase
    end
    wire [14:0] g = glyph(dig);
    reg         on_q = 1'b0, pix_q = 1'b0;
    always @(posedge clk) begin
        on_q  <= in_box;
        pix_q <= !none && g[bit_i];
    end
    assign txt_on  = on_q;
    assign txt_rgb = {24{pix_q}};
endmodule

`default_nettype wire
