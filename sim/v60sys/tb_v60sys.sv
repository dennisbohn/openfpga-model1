// v60u against MAME, instruction by instruction, on the real program.
//
// The testbench is the Model 1's memory map as far as the V60 sees it: the ROMs and the RAMs
// are here, every other read (I/O board, TGP, interrupt controller, the I/O space) is answered
// with the value MAME's V60 got at the same place of the program (build/v60ref/reads.txt).
// Before each instruction the registers' checksum, the flags and the address are compared
// with MAME's trace (build/v60ref/ref.txt), and interrupts are raised where MAME took them.
// The files come from tools/mame/v60_ref.lua and tools/v60_ref_prep.py; tools/sim_v60sys.sh
// runs all of it and shows the instructions around the place where the two part.
//   +max=N    stop after N instructions (default: all of the reference)
//   +trace=N  print every microword from instruction N on
//   +lat=N    the memory answers N clocks after the request (default 1)
`timescale 1ns/1ps
module tb_v60sys;
  logic clk = 1'b0, rst = 1'b1;
  always #5 clk = ~clk;

  logic        bus_req, bus_we, bus_io, bus_code, bus_ack = 1'b0;
  logic [29:0] bus_addr;
  logic [3:0]  bus_be;
  logic [31:0] bus_wdata, bus_rdata = 32'd0;
  logic        irq = 1'b0, irq_ack, dbg_trap;
  logic [7:0]  irq_vec = 8'd0;
  logic [31:0] dbg_pc;

  v60u dut (
    .clk, .rst, .bus_req, .bus_we, .bus_addr, .bus_be, .bus_io, .bus_code, .bus_wdata,
    .bus_ack, .bus_rdata, .irq, .irq_vec, .irq_ack,
    .dbg_pc, .dbg_trap
  );

  logic [7:0] region [0:33554431];      // the "maincpu" ROM region as MAME loads it
  logic [7:0] ram [0:16777215];
  logic [2:0] bank = 3'd0;              // which megabyte of data ROM is at 100000
  int         fd_ref, fd_rd;
  longint     n = 0, max = 0, trace_from = -1, clocks = 0;
  int         dev_cnt = 0, lat = 1, waited = 0;
  bit         failed = 1'b0, finished = 1'b0;

  function automatic bit is_ram(input logic [23:0] a);
    return (a >= 24'h400000 && a < 24'h410000) || (a >= 24'h500000 && a < 24'h540000) ||
           (a >= 24'h600000 && a < 24'h620000) || (a >= 24'h700000 && a < 24'h710000) ||
           (a >= 24'h780000 && a < 24'h800000) || (a >= 24'h900000 && a < 24'h904000) ||
           (a >= 24'h910000 && a < 24'h91c000);
  endfunction

  // the next byte MAME's V60 read from a device; it must be the byte asked for
  function automatic logic [7:0] dev_byte(input bit sp, input logic [23:0] a);
    int rsp, ra, rv;
    if ($fscanf(fd_rd, "%h %h %h", rsp, ra, rv) != 3) begin
      $display("FAIL the reference has no more device reads (asked: %s %06x)", sp ? "I/O" : "memory", a);
      failed = 1'b1;
      return 8'h00;
    end
    if (rsp != int'(sp) || ra[23:0] != a) begin
      $display("FAIL device read: v60u reads %s %06x, MAME read %s %06x there",
               sp ? "I/O" : "memory", a, rsp != 0 ? "I/O" : "memory", ra[23:0]);
      failed = 1'b1;
    end
    dev_cnt++;
    return rv[7:0];
  endfunction

  function automatic logic [7:0] rd_byte(input bit io, input logic [23:0] a, input bit en);
    if (io) return en ? dev_byte(1'b1, a) : 8'h00;
    if (a < 24'h100000) return region[a];
    if (a < 24'h200000) return region[25'h1000000 + {2'b00, bank, a[19:0]}];
    if (a < 24'h300000 || a >= 24'hf80000) return region[a];
    if (is_ram(a)) return ram[a];
    return en ? dev_byte(1'b0, a) : 8'h00;
  endfunction

  always @(posedge clk) begin
    logic [23:0] a;
    logic [31:0] d;
    bus_ack <= 1'b0;
    if (bus_req && !bus_ack) waited <= waited + 1;
    else                     waited <= 0;
    if (bus_req && !bus_ack && waited + 1 >= lat) begin
      bus_ack <= 1'b1;
      a = {bus_addr[21:0], 2'b00};
      if (bus_we) begin
        for (int i = 0; i < 4; i++) if (bus_be[i]) begin
          if (!bus_io && is_ram(a + 24'(i))) ram[a + 24'(i)] <= bus_wdata[8*i +: 8];
          if (!bus_io && a + 24'(i) == 24'he00004 && bus_wdata[8*i +: 4] == 4'h1)
            bank <= bus_wdata[8*i + 4 +: 3];
        end
      end else begin
        for (int i = 0; i < 4; i++) d[8*i +: 8] = rd_byte(bus_io, a + 24'(i), bus_be[i] && !bus_code);
        bus_rdata <= d;
      end
    end
  end

  // ------------------------------------------------------------ the comparison
  int     k_next;                       // the record after the one compared last
  longint a_next, b_next, c_next;
  bit     have_next = 1'b0;

  task automatic read_next;
    have_next = $fscanf(fd_ref, "%h %h %h %h", k_next, a_next, b_next, c_next) == 4;
  endtask

  function automatic logic [31:0] checksum;
    logic [63:0] s = 64'd0;
    // a result may still be on its way into the register file's RAM
    for (int k = 0; k < 32; k++)
      s += 64'((dut.wq_we && dut.wq_a == 8'(k)) ? dut.wq_d : dut.rfa[k]) * 64'(2 * k + 3);
    return s[31:0];
  endfunction

  wire z_now = dut.z_pend ? dut.u_z : dut.f_z;
  wire [3:0] flags = {dut.f_cy, dut.f_ov, dut.f_s, z_now};
  logic [10:0] ir_addr = '0;

  always @(posedge clk) if (!rst && !finished) begin
    clocks <= clocks + 1;
    if (dut.adv) ir_addr <= dut.upc;
    if (trace_from >= 0 && n >= trace_from && dut.adv)
      $display("%8d u%03x pc=%06x ip=%06x mar=%08x mdr=%08x res=%08x a=%08x b=%08x opc=%02x flg=%02x mod=%02x cvsz=%b",
               n, ir_addr, dut.pc[23:0], dut.ip[23:0], dut.mar, dut.mdr, dut.res, dut.a_bus, dut.b_bus,
               dut.opc, dut.flgb, dut.modb, flags);
    if (irq_ack) irq <= 1'b0;
    if (dut.adv && dut.x_ild == 2'd1) begin
      // an opcode is fetched: the instruction before it is complete
      if (irq && dut.f_ie) begin
        // ... but this opcode is not executed, the interrupt comes first
      end else if (!have_next) begin
        $display("PASS %0d instructions, as MAME to the end of the reference", n);
        finished = 1'b1;
      end else if (k_next == 1) begin
        $display("FAIL at %0d: MAME takes interrupt %0d here, v60u fetches the instruction at %06x",
                 n, a_next, dut.ip[23:0]);
        failed = 1'b1;
      end else begin
        if (dut.ip[23:0] != a_next[23:0]) begin
          $display("FAIL at %0d: v60u is at %06x, MAME at %06x", n, dut.ip[23:0], a_next[23:0]);
          failed = 1'b1;
        end else if (checksum() != b_next[31:0]) begin
          $display("FAIL at %0d (%06x): the registers differ (checksum %08x, MAME %08x)",
                   n, dut.ip[23:0], checksum(), b_next[31:0]);
          $display("  R0 %08x R1 %08x R2 %08x AP %08x FP %08x SP %08x  ISP %08x L0SP %08x L1SP %08x  PSW %08x",
                   dut.rfa[0], dut.rfa[1], dut.rfa[2], dut.rfa[29], dut.rfa[30], dut.rfa[31],
                   dut.rfa['h40], dut.rfa['h41], dut.rfa['h42], dut.rfa['h20]);
          failed = 1'b1;
        end else if (flags != c_next[3:0]) begin
          $display("FAIL at %0d (%06x): the flags CY OV S Z are %b, MAME's %b", n, dut.ip[23:0], flags, c_next[3:0]);
          failed = 1'b1;
        end else if (dev_cnt != int'(c_next[63:32])) begin
          $display("FAIL at %0d (%06x): the instruction before read %0d device bytes, in MAME %0d",
                   n, dut.ip[23:0], dev_cnt, c_next[63:32]);
          failed = 1'b1;
        end
        dev_cnt = 0;
        n = n + 1;
        read_next();
        if (have_next && k_next == 1) begin         // MAME takes an interrupt after this one
          irq <= 1'b1;
          irq_vec <= a_next[7:0];
          n = n + 1;
          read_next();
        end
        if (max != 0 && n >= max && !failed) begin
          $display("PASS %0d instructions, as MAME", n);
          finished = 1'b1;
        end
      end
    end
    if (dbg_trap && !failed) begin
      $display("TRAP at %0d: v60u has no microprogram for opcode %02x (at %06x)", n - 1, dut.opc, dut.pc[23:0]);
      failed = 1'b1;
    end
    if (failed) finished = 1'b1;
    if (finished) begin
      $display("%0d clocks, %0.1f per instruction", clocks, real'(clocks) / real'(n > 0 ? n : 1));
      $finish;
    end
  end

  string refdir;
  initial begin
    int fd, sp;
    void'($value$plusargs("max=%d", max));
    void'($value$plusargs("trace=%d", trace_from));
    void'($value$plusargs("lat=%d", lat));
    $readmemh("rtl/v60u/um0.mem", dut.um0);
    $readmemh("rtl/v60u/um1.mem", dut.um1);
    $readmemh("rtl/v60u/um2.mem", dut.um2);
    $readmemh("rtl/v60u/um3.mem", dut.um3);
    $readmemh("rtl/v60u/optab.mem", dut.optab);
    if (!$value$plusargs("ref=%s", refdir)) refdir = "build/v60ref";      // +ref=build/v60ref_vf: another game
    fd = $fopen({refdir, "/region.bin"}, "rb");
    void'($fread(region, fd));
    $fclose(fd);
    for (int i = 0; i < 16777216; i++) ram[i] = (i >= 'h400000 && i < 'h410000) ? 8'hff : 8'h00;
    $readmemh("rtl/v60u/rf.mem", dut.rfa);
    $readmemh("rtl/v60u/rf.mem", dut.rfb);
    fd = $fopen({refdir, "/init.txt"}, "r");
    void'($fscanf(fd, "%h", sp));
    $fclose(fd);
    dut.rfa[31] = sp;                   // MAME starts with whatever its stack pointer held
    dut.rfb[31] = sp;
    fd_ref = $fopen({refdir, "/ref.txt"}, "r");
    fd_rd = $fopen({refdir, "/reads.txt"}, "r");
    read_next();
    repeat (4) @(posedge clk);
    rst = 1'b0;
  end
endmodule
