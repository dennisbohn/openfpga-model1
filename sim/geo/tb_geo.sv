// Testbench of the geometry microprogram (tools/geo_ucode.py) on fpe: one engine works through
// the jobs of sim/geo/gen_geo.py (one frame of MAME) until it halts. Its memory is one flat
// array of the bus's 16 M words, loaded from build/sim/geo/mem.hex; every word it writes goes
// to build/sim/geo/writes.txt for gen_geo.py --check.
//   +lat=N     the memory answers N clocks after the request (default 6, the SDRAM's row hit)
`timescale 1ns/1ps
module tb_geo;
  logic clk = 1'b0, rst = 1'b1;
  always #5 clk = ~clk;

  logic        bus_req, bus_we, bus_ack = 1'b0, halted;
  logic [23:0] bus_addr;
  logic [31:0] bus_wdata, bus_rdata = 32'd0;

  fpe dut (
    .clk, .rst, .bus_req, .bus_we, .bus_addr, .bus_wdata, .bus_ack, .bus_rdata,
    .ld_we(1'b0), .ld_sel(1'b0), .ld_addr('0), .ld_lane(2'd0), .ld_data(20'd0), .halted
  );

  logic [31:0] mem [0:16777215];
  int          lat = 6, waited = 0, fd;
  always_ff @(posedge clk) begin
    bus_ack <= 1'b0;
    if (bus_req && !bus_ack) waited <= waited + 1;
    else                     waited <= 0;
    if (bus_req && !bus_ack && waited + 1 >= lat) begin
      bus_ack   <= 1'b1;
      bus_rdata <= mem[bus_addr];
      if (bus_we) begin
        mem[bus_addr] <= bus_wdata;
        $fwrite(fd, "%06x %08x\n", bus_addr, bus_wdata);
      end
    end
  end

  // +prof: clocks at each microword -> build/sim/geo/prof.txt
  int prof [0:2047];
  int prof_fd;
  initial for (int i = 0; i < 2048; i++) prof[i] = 0;
  always @(posedge clk) if (!rst && !halted) prof[dut.upc] = prof[dut.upc] + 1;
  final if ($test$plusargs("prof")) begin
    prof_fd = $fopen("build/sim/geo/prof.txt", "w");
    for (int i = 0; i < 2048; i++) $fwrite(prof_fd, "%0d\n", prof[i]);
    $fclose(prof_fd);
  end
  longint clocks = 0, reads = 0, writes = 0, waits = 0, dwait = 0, dgate = 0, mwait = 0;
  always_ff @(posedge clk) if (!rst && !halted) begin
    clocks <= clocks + 1;
    if (bus_ack && !bus_we) reads <= reads + 1;
    if (bus_ack && bus_we) writes <= writes + 1;
    if (!dut.adv) waits <= waits + 1;
    if (!dut.adv && dut.is_div && dut.dv_run) dwait <= dwait + 1;           // a divide waits
    if (dut.adv && dut.ir[13:11] == 3'd5 && dut.ir[17:14] == 4'd6 && dut.dv_run) dgate <= dgate + 1;
    if (!dut.adv && dut.x_mem != 2'd0) mwait <= mwait + 1;
  end

  initial begin
    void'($value$plusargs("lat=%d", lat));
    for (int i = 0; i < 16777216; i++) mem[i] = 32'd0;
    $readmemh("build/geo_test/um0.mem", dut.um0);
    $readmemh("build/geo_test/um1.mem", dut.um1);
    $readmemh("build/geo_test/um2.mem", dut.um2);
    $readmemh("build/geo_test/um3.mem", dut.um3);
    $readmemh("build/geo_test/rf.mem", dut.rfa);
    $readmemh("build/geo_test/rf.mem", dut.rfb);
    $readmemh("build/sim/geo/mem.hex", mem);
    fd = $fopen("build/sim/geo/writes.txt", "w");
    repeat (4) @(posedge clk);
    rst = 1'b0;
    for (longint i = 0; i < 40000000 && !halted; i++) @(posedge clk);
    if (!halted) $display("FAIL no halt after 40 million clocks, microprogram at %03x", dut.upc);
    $fclose(fd);
    $display("of them: %0d a divide waiting for the divider, %0d a wait word for a quotient, %0d memory", dwait, dgate, mwait);
    $display("%0d clocks, %0d words read, %0d written, %0d clocks waited for memory, divider or a register file write",
             clocks, reads, writes, waits);
    $finish;
  end
endmodule
