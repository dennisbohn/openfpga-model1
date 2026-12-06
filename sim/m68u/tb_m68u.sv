// m68u against MAME, instruction by instruction, on the sound board's real program.
//
// The testbench is the sound board as the 68000 sees it: the program ROM and the RAM are here,
// every other access (UART, the two MultiPCM and their banks, the YM3438, anything unmapped)
// is answered with the value MAME's 68000 read at the same place of the program, and a write
// there must be the one MAME made (build/m68ref/dev.txt). The bus is the board's: DTACK the
// clock after AS and a data strobe, VPA with it in the interrupt acknowledge (autovector). The
// 68000's clock is the board's: enPhi1 and enPhi2 alternate every second clock.
//
// At every instruction the CPU dispatches, the testbench compares with MAME's trace
// (build/m68ref/ref.bin): the address, SR, the checksums of D0..D7 and A0..A7, the number of
// device accesses of the instruction before, and that instruction's length in 68000 clocks.
// The interrupts are raised where MAME took them. MAME's interrupt takes longer than the board's
// by its E-clock synchronisation of the autovector cycle (the board answers the acknowledge
// with DTACK as well): the comparison adds MAME's synchronisation, computed as MAME does.
//   +max=N      stop after N instructions
//   +trace=N    print every microword from instruction N on
//   +vpaonly=1  the acknowledge gets VPA without DTACK (E-clock synchronised, as in MAME)
`timescale 1ns/1ps
module tb_m68u;
  logic clk = 1'b0, rst = 1'b1;
  always #12.5 clk = ~clk;

  // the 68000's clock: as m2_sound_board's TICK_NUM 20, TICK_DEN 40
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

  logic        asn, ldsn, udsn, rwn, fc0, fc1, fc2, dtackn = 1'b1;
  logic [23:1] eab;
  logic [15:0] oedb, iedb;
  logic [2:0]  ipl_n = 3'b111;
  logic        trap, late;
  wire  [2:0]  fc = {fc2, fc1, fc0};
  wire         as = !asn, iack = as && fc == 3'b111;
  bit          vpaonly = 1'b0;

  m68u dut (
    .clk, .HALTn(1'b1), .extReset(rst), .pwrUp(rst), .enPhi1(en1), .enPhi2(en2),
    .eRWn(rwn), .ASn(asn), .LDSn(ldsn), .UDSn(udsn), .E(), .VMAn(),
    .FC0(fc0), .FC1(fc1), .FC2(fc2), .BGn(), .oRESETn(), .oHALTEDn(),
    .DTACKn(dtackn), .VPAn(!iack), .BERRn(1'b1), .BRn(1'b1), .BGACKn(1'b1),
    .IPL0n(ipl_n[0]), .IPL1n(ipl_n[1]), .IPL2n(ipl_n[2]),
    .iEdb(iedb), .oEdb(oedb), .eab(eab), .dbg_trap(trap), .dbg_late(late)
  );

  // ------------------------------------------------------------ memory and devices
  logic [7:0] rom [0:'hbffff];
  logic [7:0] ram [0:'hffff];
  wire  [23:0] a = {eab, 1'b0};
  wire  ds = !udsn || !ldsn;
  wire  sel_rom = a < 24'h40000 || (a >= 24'h80000 && a < 24'ha0000);
  wire  sel_ram = a[23:16] == 8'hf0;
  wire  [15:0] mask = {{8{!udsn}}, {8{!ldsn}}};
  int   fd_ref, fd_dev;
  bit   failed = 1'b0, finished = 1'b0;
  logic [15:0] dev_q = 16'h0000;

  longint bus_owner = 0;                // the instruction whose micro-instruction started the bus cycle
  longint dev_total = 0;
  int     dev_of [4] = '{0, 0, 0, 0};    // device accesses per instruction (by its number % 4)

  // the next access MAME made to a device: it must be this one
  task automatic device(input bit wr, input logic [23:0] adr, input logic [15:0] m, input logic [15:0] d);
    byte unsigned k;
    int ra, rd, rm, n;
    n = $fscanf(fd_dev, "%c %h %h %h\n", k, ra, rd, rm);
    if (n != 4) begin
      $display("FAIL the reference has no more device accesses (%s %06x)", wr ? "W" : "R", adr);
      failed = 1'b1;
      return;
    end
    if ((k == "W") != wr || ra[23:0] != adr || rm[15:0] != m || (wr && (rd[15:0] & m) != (d & m))) begin
      $display("FAIL device access: m68u %s %06x %04x mask %04x, MAME %c %06x %04x mask %04x",
               wr ? "W" : "R", adr, d, m, k, ra[23:0], rd[15:0], rm[15:0]);
      failed = 1'b1;
    end
    dev_q = rd[15:0];
    dev_of[bus_owner % 4]++;
    dev_total++;
  endtask

  // a bus cycle: its address and strobes are taken when the data strobes come
  logic ds_d = 1'b0, as_d = 1'b0;
  always @(posedge clk) begin
    ds_d <= ds && as;
    as_d <= as;
    // DTACK as the board gives it: the clock after AS and a strobe, until AS goes
    if (as && ds && !(iack && vpaonly)) dtackn <= 1'b0;
    else if (!as) dtackn <= 1'b1;
    if (as && ds && !ds_d) begin
      if (iack) begin
      end else if (sel_rom || sel_ram) begin
        if (!rwn && sel_ram) begin
          if (!udsn) ram[{a[15:1], 1'b0}] <= oedb[15:8];
          if (!ldsn) ram[{a[15:1], 1'b1}] <= oedb[7:0];
        end
      end else device(!rwn, a, mask, oedb);
    end
  end
  always_comb begin
    if (iack)         iedb = 16'hffff;
    else if (sel_rom) iedb = {rom[a[19:0]], rom[a[19:0] + 1]};   // (rom.bin holds the second ROM at 20000 and at 80000)
    else if (sel_ram) iedb = {ram[{a[15:1], 1'b0}], ram[{a[15:1], 1'b1}]};
    else              iedb = dev_q;
  end

  // ------------------------------------------------------------ the comparison
  logic [191:0] rec;                    // the next record of the reference
  bit     have = 1'b0;
  longint n = 0, max = 0, trace_from = -1, clocks = 0, cyc = 0, irqs = 0;
  // the instruction being executed (its first micro-instruction has begun) and the one
  // dispatched whose first micro-instruction has not begun yet
  logic [191:0] cur, pend;
  bit     cur_v = 1'b0, pend_v = 1'b0, irq_next = 1'b0;
  longint cur_n = 0, pend_n = 0, t_cur = 0, e_sync_sum = 0, len, want, t_ack;
  longint len_checked = 0, len_total = 0;

  task automatic read_rec;
    have = $fread(rec, fd_ref) == 24;
  endtask

  function automatic logic [31:0] sum(input int base);
    logic [63:0] s = 64'd0;
    for (int k = 0; k < 8; k++)
      s += 64'(dut.rfa[base + k]) * 64'(2 * k + 3);
    return s[31:0];
  endfunction

  // MAME's extra time for the autovector acknowledge (m68000.cpp: vpa_sync and vpa_after)
  function automatic longint mame_vpa(input longint t);
    longint m = t % 10;
    return ((m < 7) ? 10 - m : 20 - m) + 1;
  endfunction

  // a dispatch to the next instruction (or the interrupt): the state is compared in the clock
  // after it, when the dispatching word's own result (often FA) is in
  wire disp_now = dut.adv && dut.u_seq == 3'd4 && dut.u_key == 3'd0;
  logic disp = 1'b0, disp_irq = 1'b0;
  always @(posedge clk) begin
    disp <= disp_now && !rst;
    disp_irq <= dut.irq_now;
  end
  always @(posedge clk) if (!rst && !finished) begin
    clocks <= clocks + 1;
    if (en1) cyc = cyc + 1;
    if (trace_from >= 0 && n >= trace_from && dut.adv)
      $display("%8d %6d u%03x fa=%06x mar=%06x res=%08x a=%08x b=%08x ird=%04x irc=%04x dbin=%04x sr=%04x %s",
               n, cyc, dut.upc, dut.rfa[17][23:0], dut.mar, dut.res, dut.a_bus, dut.b_bus, dut.ird, dut.irc,
               dut.dbin, dut.sr, dut.u_sync ? "SYNC" : "");
    // the first micro-instruction of a dispatched instruction begins: the one before is complete
    if (pend_v && dut.en_t1) begin
      if (cur_v) begin
        len = cyc - t_cur;
        want = longint'(cur[159:144]);
        if (cur[191:184] != 0 && !vpaonly) begin
          // MAME's acknowledge waits for its E clock: it starts 10 clocks into the interrupt,
          // which begins when the instruction ends
          t_ack = longint'(cur[127:96]) + (len - 44) + 10;
          e_sync_sum += mame_vpa(t_ack);
          len += mame_vpa(t_ack);
        end
        len_checked++;
        len_total += want;
        if (len != want) begin
          $display("FAIL at %0d (%06x): the instruction took %0d clocks, in MAME %0d%s", cur_n, cur[87:64], len, want,
                   cur[191:184] != 0 ? " (with the interrupt after it)" : "");
          failed = 1'b1;
        end
        if (dev_of[cur_n % 4] != int'(cur[183:176])) begin
          $display("FAIL at %0d (%06x): %0d device accesses, in MAME %0d", cur_n, cur[87:64],
                   dev_of[cur_n % 4], cur[183:176]);
          failed = 1'b1;
        end
      end
      cur = pend; cur_v = 1'b1; cur_n = pend_n; t_cur = cyc; pend_v = 1'b0;
      dev_of[cur_n % 4] = 0;
    end
    if (dut.en_t1 && dut.u_start) bus_owner = cur_n;
    if (disp) begin
      if (disp_irq) begin
        // the interrupt instead of the next instruction
        if (!irq_next) begin
          $display("FAIL at %0d: m68u takes an interrupt, MAME does not", n);
          failed = 1'b1;
        end
        irq_next = 1'b0;
        irqs++;
      end else if (!have) begin
        $display("PASS %0d instructions and %0d interrupts as MAME, to the end of the reference", n, irqs);
        finished = 1'b1;
      end else begin
        if (irq_next) begin
          $display("FAIL at %0d: MAME takes an interrupt here, m68u goes on at %06x", n, dut.rfa[17][23:0] - 24'd4);
          failed = 1'b1;
        end
        if (dut.rfa[17][23:0] - 24'd4 != rec[87:64]) begin
          $display("FAIL at %0d: m68u is at %06x, MAME at %06x", n, dut.rfa[17][23:0] - 24'd4, rec[87:64]);
          failed = 1'b1;
        end else if (dut.sr != rec[175:160]) begin
          $display("FAIL at %0d (%06x): SR %04x, MAME's %04x", n, rec[87:64], dut.sr, rec[175:160]);
          failed = 1'b1;
        end else if (sum(0) != rec[63:32] || sum(8) != rec[31:0]) begin
          $display("FAIL at %0d (%06x): the registers differ (D %08x A %08x, MAME D %08x A %08x)",
                   n, rec[87:64], sum(0), sum(8), rec[63:32], rec[31:0]);
          for (int k = 0; k < 16; k++) $display("  %s%0d = %08x", k < 8 ? "D" : "A", k % 8, dut.rfa[k]);
          failed = 1'b1;
        end
        pend = rec; pend_v = 1'b1; pend_n = n;
        // an interrupt after this instruction: raise its level now; the instruction's first
        // micro-instruction that looks at interrupts comes late enough to see it
        if (rec[191:184] != 0) begin
          irq_next = 1'b1;
          ipl_n <= ~rec[138:136];
        end
        n = n + 1;
        read_rec();
        if (max != 0 && n >= max && !failed) begin
          $display("PASS %0d instructions and %0d interrupts as MAME", n, irqs);
          finished = 1'b1;
        end
      end
    end
    if (iack) ipl_n <= 3'b111;
    if (trap && !failed) begin
      $display("TRAP at %0d: m68u has no microprogram for %04x (at %06x)", cur_n, dut.ird, cur[87:64]);
      failed = 1'b1;
    end
    if (late && !failed) begin
      $display("FAIL at %0d: the microprogram was late for a micro-instruction (u%03x)", cur_n, dut.upc);
      failed = 1'b1;
    end
    if (failed) finished = 1'b1;
    if (finished) begin
      $display("%0d instruction lengths compared (%0d 68000 clocks of MAME's), %0d device accesses",
               len_checked, len_total, dev_total);
      $display("%0d clocks, %0d 68000 clocks, %0.2f clocks per 68000 clock; MAME's E-clock waits: %0d clocks",
               clocks, cyc, real'(clocks) / real'(cyc > 0 ? cyc : 1), e_sync_sum);
      $finish;
    end
  end

  string refdir;
  initial begin
    int fd;
    void'($value$plusargs("max=%d", max));
    void'($value$plusargs("trace=%d", trace_from));
    void'($value$plusargs("vpaonly=%d", vpaonly));
    $readmemh("rtl/m68u/m68u_um0.mem", dut.um0);
    $readmemh("rtl/m68u/m68u_um1.mem", dut.um1);
    $readmemh("rtl/m68u/m68u_um2.mem", dut.um2);
    $readmemh("rtl/m68u/m68u_um3.mem", dut.um3);
    $readmemh("rtl/m68u/m68u_sync.mem", dut.stab);
    $readmemh("rtl/m68u/m68u_dtab.mem", dut.dtab);
    for (int k = 0; k < 32; k++) begin dut.rfa[k] = 32'd0; dut.rfb[k] = 32'd0; end
    for (int k = 0; k < 'h10000; k++) ram[k] = 8'h00;
    if (!$value$plusargs("ref=%s", refdir)) refdir = "build/m68ref";     // +ref=build/m68ref_vf: another game
    fd = $fopen({refdir, "/rom.bin"}, "rb");
    void'($fread(rom, fd));
    $fclose(fd);
    fd_ref = $fopen({refdir, "/ref.bin"}, "rb");
    fd_dev = $fopen({refdir, "/dev.txt"}, "r");
    read_rec();
    repeat (8) @(posedge clk);
    rst = 1'b0;
  end
endmodule
