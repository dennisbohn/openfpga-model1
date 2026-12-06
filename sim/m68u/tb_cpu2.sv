// fx68k and m68u side by side on a random program (tools/m68u_stress.py), compared on every
// clock: AS, UDS, LDS, R/W, and while AS is low the address, the function code and the data of a
// write. Each CPU has its own copy of the program and the RAM; the wait states (0 to 7) and the
// interrupts (level 2, autovector) come as functions of each CPU's own bus cycles and of the
// clock, so two CPUs that behave alike are served alike. At the end the data and address
// registers are compared as well.
//   +prog=FILE     the program (default build/m68u/stress.bin)
//   +clocks=N      how long (default 20,000,000: half a second of the 68000)
//   +nowait=1      no wait states
`timescale 1ns/1ps
module tb_cpu2;
  logic clk = 1'b0, rst = 1'b1;
  always #12.5 clk = ~clk;
  logic en1 = 1'b0, en2 = 1'b0, phase = 1'b0, tick = 1'b0;
  always @(posedge clk) begin
    en1 <= 1'b0; en2 <= 1'b0;
    if (rst) begin tick <= 1'b0; phase <= 1'b0; end
    else begin
      tick <= ~tick;
      if (tick) begin
        phase <= ~phase;
        if (phase) en2 <= 1'b1; else en1 <= 1'b1;
      end
    end
  end

  logic        asn [2], udsn [2], ldsn [2], rwn [2], dtackn [2], vpan [2];
  logic [2:0]  fc [2], ipl_n [2];
  logic [23:1] eab [2];
  logic [15:0] oedb [2], iedb [2];
  logic        trap, late;

  fx68k A (
    .clk, .HALTn(1'b1), .extReset(rst), .pwrUp(rst), .enPhi1(en1), .enPhi2(en2),
    .eRWn(rwn[0]), .ASn(asn[0]), .LDSn(ldsn[0]), .UDSn(udsn[0]), .E(), .VMAn(),
    .FC0(fc[0][0]), .FC1(fc[0][1]), .FC2(fc[0][2]), .BGn(), .oRESETn(), .oHALTEDn(),
    .DTACKn(dtackn[0]), .VPAn(vpan[0]), .BERRn(1'b1), .BRn(1'b1), .BGACKn(1'b1),
    .IPL0n(ipl_n[0][0]), .IPL1n(ipl_n[0][1]), .IPL2n(ipl_n[0][2]),
    .iEdb(iedb[0]), .oEdb(oedb[0]), .eab(eab[0])
  );
  m68u B (
    .clk, .HALTn(1'b1), .extReset(rst), .pwrUp(rst), .enPhi1(en1), .enPhi2(en2),
    .eRWn(rwn[1]), .ASn(asn[1]), .LDSn(ldsn[1]), .UDSn(udsn[1]), .E(), .VMAn(),
    .FC0(fc[1][0]), .FC1(fc[1][1]), .FC2(fc[1][2]), .BGn(), .oRESETn(), .oHALTEDn(),
    .DTACKn(dtackn[1]), .VPAn(vpan[1]), .BERRn(1'b1), .BRn(1'b1), .BGACKn(1'b1),
    .IPL0n(ipl_n[1][0]), .IPL1n(ipl_n[1][1]), .IPL2n(ipl_n[1][2]),
    .iEdb(iedb[1]), .oEdb(oedb[1]), .eab(eab[1]), .dbg_trap(trap), .dbg_late(late)
  );

  logic [7:0] prog [0:'hffff];
  longint cyc = 0, stop_at = 20000000, next_irq = 3000;
  bit     nowait = 1'b0, wlog = 1'b0, trace = 1'b0;
  bit     irq_pend [2] = '{0, 0};

  for (genvar k = 0; k < 2; k++) begin : side
    logic [7:0] ram [0:'hffff];
    wire  [23:0] a = {eab[k], 1'b0};
    wire  as = !asn[k], ds = !udsn[k] || !ldsn[k];
    wire  iack = as && fc[k] == 3'b111;
    wire  sel_ram = a[23:16] == 8'hf0;
    longint nbus = 0;
    int     wait_n = 0;
    bit     in_cycle = 1'b0;
    assign vpan[k] = !iack;
    assign ipl_n[k] = irq_pend[k] ? 3'b101 : 3'b111;
    always_comb begin
      if (iack)         iedb[k] = 16'hffff;
      else if (sel_ram) iedb[k] = {ram[{a[15:1], 1'b0}], ram[{a[15:1], 1'b1}]};
      else              iedb[k] = {prog[{a[15:1], 1'b0}], prog[{a[15:1], 1'b1}]};
    end
    always @(posedge clk) begin
      if (rst) begin dtackn[k] <= 1'b1; in_cycle <= 1'b0; end
      else begin
        if (as && ds && !in_cycle) begin
          in_cycle <= 1'b1;
          // a pseudo-random number of clocks before DTACK, by the bus cycle's number
          wait_n <= nowait ? 0 : int'(((nbus * 64'd2654435761) >> 13) % 32);
          nbus <= nbus + 1;
          if (wlog && k == 0 && !rwn[k] && a[15:5] == 11'h7f0)
            $display("  %0d: fx68k writes %04x at %06x", cyc, oedb[k], a);
          if (!rwn[k] && sel_ram) begin
            if (!udsn[k]) ram[{a[15:1], 1'b0}] <= oedb[k][15:8];
            if (!ldsn[k]) ram[{a[15:1], 1'b1}] <= oedb[k][7:0];
          end
        end else if (in_cycle && as) begin
          if (wait_n > 0) wait_n <= wait_n - 1;
          else dtackn[k] <= 1'b0;
        end
        if (!as) begin in_cycle <= 1'b0; dtackn[k] <= 1'b1; end
        if (iack) irq_pend[k] <= 1'b0;
      end
    end
    initial for (int i = 0; i < 'h10000; i++) ram[i] = 8'h00;
  end

  longint diffs = 0, bus = 0, irqs = 0, ins = 0;
  logic [23:0] hist_pc [16];
  logic [15:0] hist_op [16];
  logic as_d = 1'b1, first_t1 = 1'b0;
  task automatic finish;
    $display("%0d clocks: %0d bus cycles, %0d interrupts, %0d instructions of m68u", cyc, bus, irqs, ins);
    if (diffs != 0)
      for (longint i = (ins > 12 ? ins - 12 : 0); i < ins; i++)
        $display("  m68u instruction %0d: %04x at about %06x", i, hist_op[i % 16], hist_pc[i % 16]);
    for (int k = 0; k < 15; k++) begin
      logic [31:0] fx;
      fx = {A.excUnit.regs68H[k], A.excUnit.regs68L[k]};
      if (fx !== B.rfa[k]) begin
        $display("register %s%0d: fx68k %08x, m68u %08x", k < 8 ? "D" : "A", k % 8, fx, B.rfa[k]);
        diffs++;
      end
    end
    if (diffs == 0) $display("PASS fx68k and m68u are equal on every clock and in D0-D7, A0-A6");
    else $display("FAIL %0d differences", diffs);
    $finish;
  endtask

  always @(posedge clk) if (!rst) begin
    bit bad;
    cyc <= cyc + 1;
    if (trace && B.adv)
      $display("%6d u%03x sh=%08x cnt=%0d x=%b res=%08x a=%08x b=%08x ird=%04x smd=%0d sync=%b", cyc, B.upc,
               B.sh, B.cnt, B.f_x, B.res, B.a_bus, B.b_bus, B.ird, B.u_smd, B.u_sync);
    if (B.adv && B.e_disp) begin
      hist_pc[ins % 16] <= B.rfa[17][23:0] - 24'd2;    // FA has not taken this word's fetch yet
      hist_op[ins % 16] <= B.ir;
      ins++;
    end
    // an interrupt now and then, for both
    if (cyc == next_irq) begin
      irq_pend[0] <= 1'b1; irq_pend[1] <= 1'b1;
      irqs++;
      next_irq <= cyc + 2000 + ((cyc * 64'd2654435761) >> 7) % 12000;
    end
    bad = asn[0] !== asn[1] || udsn[0] !== udsn[1] || ldsn[0] !== ldsn[1] || rwn[0] !== rwn[1] ||
          (!asn[0] && (eab[0] !== eab[1] || fc[0] !== fc[1])) ||
          (!asn[0] && !rwn[0] && (!udsn[0] || !ldsn[0]) && oedb[0] !== oedb[1]);
    if (bad) begin
      diffs++;
      $display("clock %0d: fx68k AS %b UDS %b LDS %b RW %b FC %0d A %06x D %04x / m68u AS %b UDS %b LDS %b RW %b FC %0d A %06x D %04x (m68u: instruction %04x, next at %06x)",
               cyc, asn[0], udsn[0], ldsn[0], rwn[0], fc[0], {eab[0], 1'b0}, oedb[0],
               asn[1], udsn[1], ldsn[1], rwn[1], fc[1], {eab[1], 1'b0}, oedb[1], B.ird, B.rfa[17][23:0] - 24'd4);
      finish();
    end
    if (trap) begin
      $display("TRAP m68u has no microprogram for %04x (next at %06x)", B.ird, B.rfa[17][23:0] - 24'd4);
      diffs++;
      finish();
    end
    if (late) begin
      $display("FAIL m68u's microprogram was late");
      diffs++;
      finish();
    end
    as_d <= asn[0];
    if (!asn[0] && as_d) bus++;
    // stop at the first T1 of an instruction: both CPUs have finished the one before it, and
    // m68u has not begun the next (its registers are compared before this clock's edge)
    if (B.adv && B.e_disp) first_t1 <= 1'b1;
    else if (B.en_t1) begin
      first_t1 <= 1'b0;
      if (first_t1 && cyc >= stop_at) finish();
    end
  end

  initial begin
    int fd;
    string name;
    void'($value$plusargs("clocks=%d", stop_at));
    void'($value$plusargs("nowait=%d", nowait));
    void'($value$plusargs("wlog=%d", wlog));
    void'($value$plusargs("trace=%d", trace));
    name = "build/m68u/stress.bin";
    void'($value$plusargs("prog=%s", name));
    fd = $fopen(name, "rb");
    if (fd == 0) begin $display("FAIL no program %s", name); $finish; end
    void'($fread(prog, fd));
    $fclose(fd);
    $readmemh("rtl/m68u/m68u_um0.mem", B.um0);
    $readmemh("rtl/m68u/m68u_um1.mem", B.um1);
    $readmemh("rtl/m68u/m68u_um2.mem", B.um2);
    $readmemh("rtl/m68u/m68u_um3.mem", B.um3);
    $readmemh("rtl/m68u/m68u_sync.mem", B.stab);
    $readmemh("rtl/m68u/m68u_dtab.mem", B.dtab);
    for (int k = 0; k < 32; k++) begin B.rfa[k] = 32'd0; B.rfb[k] = 32'd0; end
    repeat (8) @(posedge clk);
    rst = 1'b0;
  end
endmodule
