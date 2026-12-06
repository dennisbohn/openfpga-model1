// SPDX-License-Identifier: GPL-3.0-or-later
//
// The block RAM of the main board: two ports that both read and write, one clock. Written
// in the form Quartus 18.1 turns into one M10K memory in true dual-port mode (a port that
// writes sees its new data; with another form it builds two memories for two readers, or
// registers). One byte lane per instance: Quartus builds a RAM with byte enables out of
// registers. A port that only reads ties its write enable to 0.
module m1_ram #(
    parameter int AW = 11,
    parameter int DW = 8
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
  logic [DW-1:0] m [0:(1<<AW)-1];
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
