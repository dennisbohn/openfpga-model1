// SPDX-License-Identifier: GPL-3.0-or-later
//
// A block RAM with two ports that both read and write, one clock: the form Quartus 18.1 turns
// into one M10K memory in true dual-port mode (each port sees the data it writes). The 3D
// blocks use it where two parties share a table (the sort's histograms: two digits a RAM;
// the span lists' row table: the edge walker on one port, the row fill on the other).
module g3d_tdpram #(
    parameter int AW = 9,
    parameter int DW = 16,
    parameter int DEPTH = 1 << AW
) (
    input  logic          clk,
    input  logic          a_we,
    input  logic [AW-1:0] a_addr,
    input  logic [DW-1:0] a_wdata,
    output logic [DW-1:0] a_rdata,
    input  logic          b_we,
    input  logic [AW-1:0] b_addr,
    input  logic [DW-1:0] b_wdata,
    output logic [DW-1:0] b_rdata
);
  logic [DW-1:0] m [0:DEPTH-1];
  always @(posedge clk) begin
    if (a_we) begin
      m[a_addr] <= a_wdata;
      a_rdata   <= a_wdata;
    end else a_rdata <= m[a_addr];
  end
  always @(posedge clk) begin
    if (b_we) begin
      m[b_addr] <= b_wdata;
      b_rdata   <= b_wdata;
    end else b_rdata <= m[b_addr];
  end
endmodule
