// SPDX-License-Identifier: GPL-3.0-or-later
//
// psram_burst_core: psram_burst as a core uses it, with the capture setting and the write
// adjust fixed (cap 2 and 0, the values the analysis of the test build gives for its compiled
// phase), so that tools/measure.sh psram_burst measures the controller's size and speed alone.
`default_nettype none

module psram_burst_core (
    input  wire         clk,
    input  wire         rst,
    input  wire         park,
    output wire         init_done,
    output wire         parked,
    input  wire         req_valid,
    output wire         req_ready,
    input  wire         req_write,
    input  wire  [21:0] req_addr,
    input  wire  [6:0]  req_len,
    output wire         wd_take,
    input  wire  [31:0] wdata,
    output wire         rd_valid,
    output wire  [31:0] rd_data,
    output wire         ck_en,
    output wire [21:16] cram_a,
    output wire  [15:0] cram_dq_out,
    output wire         cram_dq_oe,
    input  wire  [15:0] cram_dq_h,
    input  wire  [15:0] cram_dq_l,
    output wire         cram_adv_n, cram_cre, cram_ce0_n, cram_ce1_n, cram_oe_n, cram_we_n, cram_ub_n, cram_lb_n
);
    psram_burst u (
        .clk(clk), .rst(rst), .park(park), .init_done(init_done), .parked(parked), .cap(3'd2), .wr_adj(2'd0),
        .req_valid(req_valid), .req_ready(req_ready), .req_write(req_write), .req_addr(req_addr), .req_len(req_len),
        .wd_take(wd_take), .wdata(wdata), .rd_valid(rd_valid), .rd_data(rd_data),
        .ck_en(ck_en), .cram_a(cram_a), .cram_dq_out(cram_dq_out), .cram_dq_oe(cram_dq_oe),
        .cram_dq_h(cram_dq_h), .cram_dq_l(cram_dq_l), .cram_adv_n(cram_adv_n), .cram_cre(cram_cre),
        .cram_ce0_n(cram_ce0_n), .cram_ce1_n(cram_ce1_n), .cram_oe_n(cram_oe_n), .cram_we_n(cram_we_n),
        .cram_ub_n(cram_ub_n), .cram_lb_n(cram_lb_n));
endmodule

`default_nettype wire
