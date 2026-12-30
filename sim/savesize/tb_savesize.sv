// SPDX-License-Identifier: GPL-3.0-or-later
//
// The Pocket's side of the data slot table, against core_bridge_cmd and m1_savesize: the order of the bridge accesses
// is the one in the Pocket's own debug log of 2026-12-30 (Virtua Racing without save files): loading with the sizes
// entered several times, 008F, 0090, 0011, the game, 0010, then each nonvolatile slot's size read and, when it is not
// 0, 0080 and the readback. +off: without m1_savesize's writes (the released core): the saves must be skipped then.
`timescale 1ns/1ps
module mf_datatable (                           // the Quartus RAM: both outputs registered, new data on the own port
    input  wire [7:0] address_a, address_b, input wire clock_a, clock_b, input wire [31:0] data_a, data_b,
    input  wire wren_a, wren_b, output reg [31:0] q_a, q_b);
  reg [31:0] m [0:255];
  reg [31:0] ra, rb;
  int        clash = 0;
  initial for (int i = 0; i < 256; i++) m[i] = 32'hDEAD0000 + i;
  always @(posedge clock_a) begin
    if (wren_a) m[address_a] <= data_a;
    ra <= wren_a ? data_a : m[address_a]; q_a <= ra;
    if ((wren_a || wren_b) && address_a == address_b && wren_a) clash <= clash + 1;
  end
  always @(posedge clock_b) begin
    if (wren_b) m[address_b] <= data_b;
    rb <= wren_b ? data_b : m[address_b]; q_b <= rb;
  end
endmodule

module tb_savesize;
  reg clk = 0; always #6.734 clk = ~clk;
  bit off;
  reg         wr = 0, rd = 0;
  reg  [31:0] addr = 0, wdata = 0;
  wire [31:0] rdata;
  wire        reset_n, dt_we;
  wire [9:0]  dt_addr;
  wire [31:0] dt_data;
  int         errors = 0, saved = 0;

  m1_savesize dut (.clk(clk), .reset_n(reset_n), .dt_addr(dt_addr), .dt_we(dt_we), .dt_data(dt_data));
  core_bridge_cmd icb (.clk(clk), .reset_n(reset_n), .bridge_endian_little(1'b0), .bridge_addr(addr), .bridge_rd(rd),
      .bridge_rd_data(rdata), .bridge_wr(wr), .bridge_wr_data(wdata),
      .status_boot_done(1'b1), .status_setup_done(1'b1), .status_running(reset_n),
      .dataslot_requestread_ack(1'b1), .dataslot_requestread_ok(1'b1),
      .dataslot_requestwrite_ack(1'b1), .dataslot_requestwrite_ok(1'b1),
      .target_dataslot_read(1'b0), .target_dataslot_write(1'b0), .target_dataslot_getfile(1'b0),
      .target_dataslot_openfile(1'b0),
      .datatable_addr(dt_addr), .datatable_wren(dt_we && !off), .datatable_data(dt_data));

  // one word over the bridge (at most one per 88 clocks; the read data are taken some clocks after the strobe)
  task automatic put(input [31:0] a, input [31:0] d);
    @(posedge clk); addr <= a; repeat (4) @(posedge clk); wdata <= d; wr <= 1; @(posedge clk); wr <= 0; repeat (83) @(posedge clk);
  endtask
  task automatic get(input [31:0] a, output [31:0] d);
    @(posedge clk); addr <= a; repeat (4) @(posedge clk); rd <= 1; @(posedge clk); rd <= 0; repeat (83) @(posedge clk); d = rdata;
  endtask
  task automatic cmd(input [15:0] c, input [31:0] p0 = 0, input [31:0] p1 = 0);
    logic [31:0] s;
    put(32'hF8000020, p0); put(32'hF8000024, p1); put(32'hF8000000, {16'h434D, c});
    do get(32'hF8000000, s); while (s[31:16] != 16'h4F4B);
  endtask
  task automatic check(input string what, input [31:0] got, input [31:0] want);
    if (got !== want) begin errors++; $display("  DIFFERENT %s: %0d, expected %0d", what, got, want); end
  endtask

  localparam [31:0] T = 32'hF8002000;
  int size [0:7];
  task automatic enter(input int i); put(T + 8*i, i); put(T + 8*i + 4, size[i]); endtask
  // a game loads: the saves' sizes as on the card (0: no file), entered again after each other slot as in the log
  task automatic load(input int eep, input int sav, input int image);
    size = '{0, eep, sav, 256, 0, 3459, 32, image};
    enter(1); enter(2);
    foreach (size[i]) if (i == 3 || i >= 5) begin
      cmd(16'h0082, i, size[i]); enter(i); enter(1); enter(2); enter(4);
    end
    cmd(16'h008F);
  endtask
  task automatic run; cmd(16'h0090); cmd(16'h00B2); cmd(16'h0011); repeat (2000) @(posedge clk); cmd(16'h00B0, 1); endtask
  // Quit (or another game chosen): what the Pocket would write
  task automatic quit(input string what, input int eep, input int sav);
    logic [31:0] id, s;
    cmd(16'h0010);
    saved = 0;
    for (int i = 1; i <= 7; i++) begin
      get(T + 8*i, id); get(T + 8*i + 4, s);
      check($sformatf("%s, ID of slot %0d", what, i), id, i);
      check($sformatf("%s, size of slot %0d", what, i), s, i == 1 ? eep : i == 2 ? sav : size[i]);
      if (i <= 2 && s != 0) begin cmd(16'h0080, i); saved++; end
    end
    $display("%s: %0d save files written", what, saved);
  endtask

  initial begin
    int e, s;
    off = $test$plusargs("off");
    e = off ? 0 : 128; s = off ? 0 : 65536;
    repeat (20) @(posedge clk);
    cmd(16'h0000);
    load(0, 0, 46137344);     run; quit("no save files on the card", e, s);
    load(128, 65536, 46137344); run; quit("another game, with its saves", 128, 65536);
    load(0, 0, 46137344);     run; quit("a third game, no save files", e, s);
    load(128, 0, 46137344);   run; quit("only the settings are there", 128, s);
    load(0, 0, 46137344);          quit("left while it loads", 0, 0);
    load(0, 0, 46137344);     run; quit("and started again", e, s);
    check("writes at the address the Pocket has on the bridge", icb.idt.clash, 0);
    if (errors == 0) $display("PASS"); else $display("FAIL (%0d)", errors);
    $finish;
  end
  initial begin #50ms; $display("FAIL: timeout"); $finish; end
endmodule
