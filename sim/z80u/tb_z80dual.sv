// SPDX-License-Identifier: GPL-3.0-or-later
//
// z80u with two programs (DUAL = 1) against two tv80s that run one program each: what each program
// does must be the same - every write (memory and I/O: address and byte) in the same order, and the
// same number of them at the end. Not clock for clock: the two programs of the one z80u take turns.
//
// Each program has its own memory, IN bytes and interrupt vectors (functions of its own counts, as
// in tb_z80x2). An interrupt is requested when a program begins its N-th M1 cycle (N by its own
// count, so that the two machines request it at the same place of the program) and held until it is
// acknowledged.
//
//   +prog0=FILE +prog1=FILE   64 KB images; 0000-7FFF read-only, 8000-FFFF RAM
//   +clocks=N                 how long (default 12,000,000)
//   +irq=N                    mean M1 cycles between interrupt requests (0: none; default 300)
//   +seed=N
`timescale 1ns/1ps
module tb_z80dual;
  logic clk = 1'b0, reset_n = 1'b0;
  always #5 clk = ~clk;

  string  prog_name [2];
  longint cyc = 0, stop_at = 12000000;
  int     irq_mean = 300, seed = 1;
  logic [7:0] image [0:65535];

  logic [31:0] lfsr = 32'h1234567;
  function automatic int rnd(input int n);
    lfsr = {lfsr[30:0], lfsr[31] ^ lfsr[21] ^ lfsr[1] ^ lfsr[0]};
    lfsr = {lfsr[30:0], lfsr[31] ^ lfsr[21] ^ lfsr[1] ^ lfsr[0]};
    lfsr = {lfsr[30:0], lfsr[31] ^ lfsr[21] ^ lfsr[1] ^ lfsr[0]};
    return int'(lfsr[30:8] % n);
  endfunction
  function automatic logic [7:0] hash(input longint n, input logic [15:0] adr);
    longint h = (n * 64'd2654435761) ^ (longint'(adr) * 64'd40503);
    return h[23:16];
  endfunction

  // three enables: the references' (every fourth clock), and one for each context of the dual
  // machine (never closer than four clocks, with gaps and stalls)
  logic cen_r = 1'b0, cen_d [2] = '{1'b0, 1'b0};
  int   gr = 4, gd [2] = '{5, 7};
  always @(posedge clk) begin
    cen_r <= 1'b0; cen_d[0] <= 1'b0; cen_d[1] <= 1'b0;
    if (reset_n) begin
      gr <= gr - 1; if (gr <= 1) begin cen_r <= 1'b1; gr <= 4; end
      for (int k = 0; k < 2; k++) begin
        gd[k] <= gd[k] - 1;
        if (gd[k] <= 1) begin
          cen_d[k] <= 1'b1;
          gd[k] <= 4 + ((rnd(4) == 0) ? rnd(9) : 0) + ((rnd(500) == 0) ? rnd(200) : 0);
        end
      end
    end
  end

  // ------------------------------------------------------------------ the machines
  // 0, 1: the references of program 0 and 1; the dual machine's pins are split by its context
  logic        m1_n [2], mreq_n [2], iorq_n [2], rd_n [2], wr_n [2];
  logic [15:0] A [2];
  logic  [7:0] di [2], dout [2];
  logic        int_r [2] = '{1'b1, 1'b1};
  for (genvar k = 0; k < 2; k++) begin : refs
    tv80s cpu (
      .reset_n, .clk, .cen(cen_r), .wait_n(1'b1), .int_n(int_r[k]), .nmi_n(1'b1), .busrq_n(1'b1),
      .m1_n(m1_n[k]), .mreq_n(mreq_n[k]), .iorq_n(iorq_n[k]), .rd_n(rd_n[k]), .wr_n(wr_n[k]),
      .rfsh_n(), .halt_n(), .busak_n(), .A(A[k]), .di(di[k]), .dout(dout[k])
    );
  end
  logic        dm1_n, dmreq_n, diorq_n, drd_n, dwr_n, ctx, late;
  logic [15:0] dA;
  logic  [7:0] ddi [2], ddout;
  logic        int_d [2] = '{1'b1, 1'b1};
  z80u #(.DUAL(1'b1)) dual (
    .reset_n, .clk, .cen(cen_d[0]), .wait_n(1'b1), .int_n(int_d[0]), .nmi_n(1'b1), .busrq_n(1'b1),
    .m1_n(dm1_n), .mreq_n(dmreq_n), .iorq_n(diorq_n), .rd_n(drd_n), .wr_n(dwr_n),
    .rfsh_n(), .halt_n(), .busak_n(), .A(dA), .di(ddi[0]), .dout(ddout), .late,
    .dual_on(1'b1), .cen1(cen_d[1]), .int_n1(int_d[1]), .di1(ddi[1]), .ctx
  );

  // ------------------------------------------------------------------ a program's surroundings
  // side m: 0, 1 the references, 2, 3 the dual machine's contexts 0 and 1
  typedef struct packed { logic io; logic [15:0] a; logic [7:0] d; } wr_t;
  wr_t    q [2][$];                 // the references' writes, waited for by the dual machine
  longint nwr [4] = '{0, 0, 0, 0}, nm1 [4] = '{0, 0, 0, 0}, nack_all [4] = '{0, 0, 0, 0};
  int     bad = 0;
  longint next_irq [4];
  for (genvar m = 0; m < 4; m++) begin : side
    localparam int P = m % 2;       // the program
    wire        on    = (m < 2) ? 1'b1 : (ctx == P[0]);
    wire        s_m1  = (m < 2) ? m1_n[P]   : (!on || dm1_n);
    wire        s_mrq = (m < 2) ? mreq_n[P] : (!on || dmreq_n);
    wire        s_irq = (m < 2) ? iorq_n[P] : (!on || diorq_n);
    wire        s_rd  = (m < 2) ? rd_n[P]   : (!on || drd_n);
    wire        s_wr  = (m < 2) ? wr_n[P]   : (!on || dwr_n);
    wire [15:0] s_a   = (m < 2) ? A[P] : dA;
    wire [7:0]  s_do  = (m < 2) ? dout[P] : ddout;
    logic [7:0] mem [0:65535];
    wire mem_wr = !s_mrq && !s_wr;
    wire io_wr  = !s_irq && !s_wr;
    wire in_raw = !s_irq && !s_rd;
    wire inta_raw = !s_irq && s_rd && s_wr && !s_m1;
    logic        wr_d = 1'b0, in_d = 1'b0, inta_d = 1'b0, in_hold = 1'b0, inta_hold = 1'b0, m1_d = 1'b1;
    logic        wr_io = 1'b0;
    logic [15:0] aw_l;
    logic  [7:0] dw_l, in_q, vec_q;
    longint      nin = 0, nack = 0;
    wire [7:0] good = (inta_raw || inta_hold) ? vec_q : (in_raw || in_hold) ? in_q : mem[s_a];
    if (m < 2) begin : rd0 assign di[P] = good; end
    else       begin : rd1 assign ddi[P] = good; end
    always @(posedge clk) begin
      wr_d <= mem_wr || io_wr; in_d <= in_raw; inta_d <= inta_raw; m1_d <= s_m1;
      if (!s_mrq) begin in_hold <= 1'b0; inta_hold <= 1'b0; end
      else if (in_raw) in_hold <= 1'b1;
      else if (inta_raw) inta_hold <= 1'b1;
      if (reset_n && cyc > 60 && in_raw && !in_d) begin in_q <= hash(nin, s_a); nin <= nin + 1; if ($test$plusargs("inlog") && (m == 1 || m == 3)) $display("IN side %0d n%0d a %04x -> %02x (after write %0d)", m, nin, s_a, hash(nin, s_a), nwr[m]); end
      if (reset_n && cyc > 60 && inta_raw && !inta_d) begin
        // an acknowledge: RST 10h..38h (IM 0 runs it; IM 2 takes it as the vector's low byte)
        vec_q <= 8'hc7 | ((8'(1 + (nack % 7)) & 8'h7) << 3);
        nack <= nack + 1; nack_all[m] <= nack_all[m] + 1;
        if (m < 2) int_r[P] <= 1'b1; else int_d[P] <= 1'b1;
      end
      // an M1 cycle begins: the program's own count decides about an interrupt request
      if (reset_n && !s_m1 && m1_d && $test$plusargs("m1log") && (m == 1 || m == 3) && nwr[m] >= 20 && nwr[m] <= 25) $display("M1 side %0d w%0d %04x F %02x int %0d", m, nwr[m], s_a, (m == 1) ? refs[1].cpu.i_tv80_core.F : dual.F, (m == 1) ? !refs[1].cpu.i_tv80_core.IntCycle : !dual.intcyc);
      if (reset_n && !s_m1 && m1_d) begin
        nm1[m] <= nm1[m] + 1;
        if (irq_mean != 0 && nm1[m] == next_irq[m]) begin
          if (m < 2) int_r[P] <= 1'b0; else int_d[P] <= 1'b0;
          next_irq[m] <= next_irq[m] + irq_mean / 2 + longint'(hash(nm1[m], 16'h77)) * irq_mean / 128;
        end
      end
      if (mem_wr || io_wr) begin aw_l <= s_a; dw_l <= s_do; wr_io <= io_wr; end
      if (reset_n && cyc > 60 && !(mem_wr || io_wr) && wr_d) begin
        nwr[m] <= nwr[m] + 1;
        if ($test$plusargs("trace") && cyc < 3000) $display("  side %0d clock %0d: %s %04x <- %02x", m, cyc, wr_io ? "out" : "mem", aw_l, dw_l);
        if (!wr_io && aw_l[15]) mem[aw_l] <= dw_l;
        if (m < 2) q[P].push_back('{io: wr_io, a: aw_l, d: dw_l});
        else if (q[P].size() == 0) begin
          if (bad < 10) $display("program %0d: the dual machine's write %0d (%s %04x <- %02x) before the reference's",
                                 P, nwr[m], wr_io ? "out" : "mem", aw_l, dw_l);
          bad++;
        end else begin
          wr_t e;
          e = q[P].pop_front();
          if (e.io !== wr_io || e.a !== aw_l || e.d !== dw_l) begin
            if (bad < 10) $display("program %0d, write %0d at clock %0d: dual %s %04x <- %02x, reference %s %04x <- %02x",
                                   P, nwr[m], cyc, wr_io ? "out" : "mem", aw_l, dw_l, e.io ? "out" : "mem", e.a, e.d);
            bad++;
          end
        end
      end
    end
  end

  initial begin
    if (!$value$plusargs("prog0=%s", prog_name[0])) prog_name[0] = "build/sim/z80u/stress_1.bin";
    if (!$value$plusargs("prog1=%s", prog_name[1])) prog_name[1] = "build/sim/z80u/stress_2.bin";
    void'($value$plusargs("clocks=%d", stop_at));
    void'($value$plusargs("irq=%d", irq_mean));
    if ($value$plusargs("seed=%d", seed)) lfsr = 32'h1234567 ^ (seed * 32'h9e3779b1);
    for (int p = 0; p < 2; p++) begin
      int fd, n;
      fd = $fopen(prog_name[p], "rb");
      if (fd == 0) begin $display("cannot open %s", prog_name[p]); $finish; end
      n = $fread(image, fd);
      $fclose(fd);
      for (int i = 0; i < 65536; i++)
        if (p == 0) begin side[0].mem[i] = image[i]; side[2].mem[i] = image[i]; end
        else        begin side[1].mem[i] = image[i]; side[3].mem[i] = image[i]; end
    end
    for (int m = 0; m < 4; m++) next_irq[m] = 200 + 37 * (m % 2);
    repeat (48) @(posedge clk);
    reset_n <= 1'b1;
  end

  always @(posedge clk) begin
    cyc <= cyc + 1;
    if (bad >= 10) begin $display("FAIL"); $finish; end
    if (cyc == stop_at) begin
      for (int p = 0; p < 2; p++)
        $display("program %0d: dual %0d writes, %0d M1 cycles, %0d acknowledges; reference %0d writes, %0d acknowledges",
                 p, nwr[2 + p], nm1[2 + p], nack_all[2 + p], nwr[p], nack_all[p]);
      if (bad == 0 && nwr[2] > 1000 && nwr[3] > 1000) $display("PASS: both programs write what their references write (late %0d)", late);
      else $display("FAIL: %0d differences", bad);
      $finish;
    end
  end
endmodule
