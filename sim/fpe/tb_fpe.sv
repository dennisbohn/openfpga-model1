// Testbench of fpe: the microprogram of tools/fpe_ucode.py works through the jobs of
// sim/fpe/gen_test.py (a real display list) on the real polygon ROM, until it halts. The
// RAM is then written to build/sim/fpe/out.mem for gen_test.py --check, and the clocks are
// reported. +lat=N: the memory answers N clocks after the request (default 1).
`timescale 1ns/1ps
module tb_fpe;
  logic clk = 1'b0, rst = 1'b1;
  always #5 clk = ~clk;

  logic        bus_req, bus_we, bus_ack = 1'b0, halted;
  logic [23:0] bus_addr;
  logic [31:0] bus_wdata, bus_rdata = 32'd0;

  fpe dut (
    .clk, .rst, .bus_req, .bus_we, .bus_addr, .bus_wdata, .bus_ack, .bus_rdata,
    .ld_we(1'b0), .ld_sel(1'b0), .ld_addr('0), .ld_lane(2'd0), .ld_data(20'd0), .halted
  );

  logic [31:0] rom [0:4194303];     // the polygon ROM
  logic [31:0] ram [0:65535];       // 800000: jobs, light modes, quads
  int          lat = 1, waited = 0;
  always_ff @(posedge clk) begin
    bus_ack <= 1'b0;
    if (bus_req && !bus_ack) waited <= waited + 1;
    else                     waited <= 0;
    if (bus_req && !bus_ack && waited + 1 >= lat) begin
      bus_ack   <= 1'b1;
      bus_rdata <= bus_addr[23] ? ram[bus_addr[15:0]] : rom[bus_addr[21:0]];
      if (bus_we && bus_addr[23]) ram[bus_addr[15:0]] <= bus_wdata;
    end
  end

  longint clocks = 0, reads = 0, writes = 0, waits = 0;
  always_ff @(posedge clk) if (!rst && !halted) begin
    clocks <= clocks + 1;
    if (bus_ack && !bus_we) reads <= reads + 1;
    if (bus_ack && bus_we) writes <= writes + 1;
    if (!dut.adv) waits <= waits + 1;
  end

  initial begin
    void'($value$plusargs("lat=%d", lat));
    $readmemh("build/fpe/um0.mem", dut.um0);
    $readmemh("build/fpe/um1.mem", dut.um1);
    $readmemh("build/fpe/um2.mem", dut.um2);
    $readmemh("build/fpe/um3.mem", dut.um3);
    $readmemh("build/fpe/rf.mem", dut.rfa);
    $readmemh("build/fpe/rf.mem", dut.rfb);
    $readmemh("build/sim/fpe/rom.mem", rom);
    $readmemh("build/sim/fpe/ram.mem", ram);
    repeat (4) @(posedge clk);
    rst = 1'b0;
    for (longint i = 0; i < 40000000 && !halted; i++) @(posedge clk);
    if (!halted) $display("FAIL no halt after 40 million clocks");
    $writememh("build/sim/fpe/out.mem", ram);
    $display("%0d clocks, %0d words read, %0d written, %0d clocks waited for memory, divider or a register file write",
             clocks, reads, writes, waits);
    $finish;
  end
endmodule
