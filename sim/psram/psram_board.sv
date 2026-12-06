// SPDX-License-Identifier: GPL-3.0-or-later
//
// psram_board: one PSRAM chip (psram_model) on the board, as tb_psram.sv has it inline, for
// simulations with two chips: the controller's pins reach the chip T_OUT after the clk edge,
// the chip clock (a PLL copy of clk gated by a DDIO register) T_CK after it, the chip's output
// reaches the FPGA T_IN later and is sampled by a DDIO input register (dq_h at the rising,
// dq_l at the falling edge before it). T_CK can be changed while running (phase steps).
`timescale 1ns/1ps

module psram_board #(
    parameter int ID = 0
) (
    input  wire         clk,
    input  wire         ck_en,
    input  wire [21:16] a,
    input  wire  [15:0] dq_out,
    input  wire         dq_oe,
    input  wire         adv_n, cre, ce0_n, ce1_n, oe_n, we_n, ub_n, lb_n,
    output logic [15:0] dq_h = 16'd0,
    output logic [15:0] dq_l = 16'd0
);
    localparam real TCLK = 13.468;
    real T_OUT = 5.0, T_CK = 9.0, T_IN = 1.5;

    localparam int PW = 6 + 16 + 1 + 8;
    wire  [PW-1:0] pins = {a, dq_out, dq_oe, adv_n, cre, ce0_n, ce1_n, oe_n, we_n, ub_n, lb_n};
    logic [PW-1:0] pc = {6'd0, 16'd0, 1'b0, 8'b1_0_1_1_1_1_1_1};
    task automatic to_chip(input logic [PW-1:0] v);
        fork begin #(T_OUT); pc = v; end join_none
    endtask
    always @(pins) to_chip(pins);

    // the chip clock: each rising edge of clk makes one T_CK later (T_CK as it is then)
    logic clk_ps = 1'b0, clk_ps_d = 1'b0, ck_h = 1'b0;
    task automatic ck_edge(input real d);
        fork
            begin #(d); clk_ps = 1'b1; #(0.05); clk_ps_d = 1'b1; end
            begin #(d + TCLK / 2.0); clk_ps = 1'b0; #(0.05); clk_ps_d = 1'b0; end
        join_none
    endtask
    always @(posedge clk) ck_edge(T_CK);
    always @(posedge clk_ps) ck_h <= ck_en;
    wire chip_clk = clk_ps_d & ck_h;

    wire [15:0] m_dq;
    wire        m_en, m_ok;
    psram_model #(.ID(ID)) chip (
        .clk(chip_clk), .ce0_n(pc[5]), .ce1_n(pc[4]), .adv_n(pc[7]), .cre(pc[6]), .oe_n(pc[3]),
        .we_n(pc[2]), .ub_n(pc[1]), .lb_n(pc[0]), .a(pc[30:25]), .dq_i(pc[24:9]), .dq_i_en(pc[8]),
        .dq_o(m_dq), .dq_o_en(m_en), .dq_o_ok(m_ok));

    logic [17:0] fb = 18'd0;
    task automatic to_fpga(input logic [17:0] v);
        fork begin #(T_IN); fb = v; end join_none
    endtask
    always @(m_dq or m_en or m_ok) to_fpga({m_ok, m_en, m_dq});
    function automatic logic [15:0] sample();
        return (fb[17] && fb[16]) ? fb[15:0] : 16'($urandom);
    endfunction
    logic [15:0] dq_lat = 16'd0;
    always @(negedge clk) dq_lat <= sample();
    always @(posedge clk) begin dq_h <= sample(); dq_l <= dq_lat; end
endmodule
