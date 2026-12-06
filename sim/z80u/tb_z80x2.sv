// SPDX-License-Identifier: GPL-3.0-or-later
//
// tv80s and z80u side by side on one program (tools/z80u_stress.py, or any binary), compared on
// every clock: m1_n, mreq_n, iorq_n, rd_n, wr_n, halt_n and A always; dout from the enable that
// ends a write cycle's T1 for two T-states; and the address and byte of every write as m1_ioz80
// would take them (latched while the strobe is low, used when it ends).
//
// Each CPU has its own copy of the memory; the bytes an IN reads and the vector of an interrupt
// acknowledge are functions of the CPU's own count of such cycles, the interrupt line is a
// function of the clock. So two CPUs that behave alike are served alike, and a difference in a
// register shows up at the pins sooner or later (the stress programs store all registers often).
//
//   +prog=FILE    64 KB image; 0000-7FFF is read-only, 8000-FFFF is RAM
//   +clocks=N     how long (default 4,000,000)
//   +cen=M        0: an enable every 4th clock (the fastest z80u allows), 1: 16/297 as the I/O
//                 board, 2: every 4 + random(0..12) clocks with a long stall now and then
//   +irq=N        mean clocks between interrupt requests (0: none; default 30000)
//   +glitch=1     the data bus is valid only on the clock tv80 takes it on (the enable ending T2)
//   +seed=N       for the enables and the interrupts
//   +regs=1       compare the registers as well, at every opcode fetch (reads both CPUs' insides)
//   +cover=FILE   write the list of opcodes that ran (hex {DD/FD, set, opcode})
//   +rst=N        reset both again at clock N (the registers keep their contents)
//   +trace=1      print tv80's opcode fetches
`timescale 1ns/1ps
module tb_z80x2;
  logic clk = 1'b0, reset_n = 1'b0;
  always #5 clk = ~clk;

  string  prog_name, cover_name;
  longint cyc = 0, stop_at = 4000000;
  int     cen_mode = 2, irq_mean = 30000, seed = 1;
  bit     glitch = 1'b0, trace = 1'b0;

  logic [7:0] image [0:65535];

  // ------------------------------------------------------------------ enable, interrupt
  logic        cen = 1'b0, int_n = 1'b1;
  int          gap = 8, acc = 0, irq_in = 5000, irq_len = 0;
  logic [31:0] lfsr = 32'h1234567;
  function automatic int rnd(input int n);
    lfsr = {lfsr[30:0], lfsr[31] ^ lfsr[21] ^ lfsr[1] ^ lfsr[0]};
    lfsr = {lfsr[30:0], lfsr[31] ^ lfsr[21] ^ lfsr[1] ^ lfsr[0]};
    lfsr = {lfsr[30:0], lfsr[31] ^ lfsr[21] ^ lfsr[1] ^ lfsr[0]};
    return int'(lfsr[30:8] % n);
  endfunction
  always @(posedge clk) begin
    cen <= 1'b0;
    if (reset_n) begin
      case (cen_mode)
        0: begin gap <= gap - 1; if (gap <= 1) begin cen <= 1'b1; gap <= 4; end end
        1: begin
          if (acc + 16 >= 297) begin cen <= 1'b1; acc <= acc + 16 - 297; end
          else acc <= acc + 16;
        end
        default: begin
          gap <= gap - 1;
          if (gap <= 1) begin
            cen <= 1'b1;
            gap <= 4 + ((rnd(4) == 0) ? rnd(13) : 0) + ((rnd(400) == 0) ? rnd(300) : 0);
          end
        end
      endcase
      if (irq_mean != 0) begin
        if (irq_len != 0) begin
          irq_len <= irq_len - 1;
          if (irq_len == 1) int_n <= 1'b1;
        end else begin
          irq_in <= irq_in - 1;
          if (irq_in <= 0) begin
            int_n   <= 1'b0;
            irq_len <= 20 + rnd(4000);
            irq_in  <= irq_mean / 4 + rnd(irq_mean * 3 / 2);
          end
        end
      end
    end
  end

  // ------------------------------------------------------------------ the two CPUs
  logic        m1_n [2], mreq_n [2], iorq_n [2], rd_n [2], wr_n [2], halt_n [2];
  logic [15:0] A [2];
  logic  [7:0] di [2], dout [2];
  logic        late;

  tv80s a (
    .reset_n, .clk, .cen, .wait_n(1'b1), .int_n, .nmi_n(1'b1), .busrq_n(1'b1),
    .m1_n(m1_n[0]), .mreq_n(mreq_n[0]), .iorq_n(iorq_n[0]), .rd_n(rd_n[0]), .wr_n(wr_n[0]),
    .rfsh_n(), .halt_n(halt_n[0]), .busak_n(), .A(A[0]), .di(di[0]), .dout(dout[0])
  );
  z80u b (
    .reset_n, .clk, .cen, .wait_n(1'b1), .int_n, .nmi_n(1'b1), .busrq_n(1'b1),
    .m1_n(m1_n[1]), .mreq_n(mreq_n[1]), .iorq_n(iorq_n[1]), .rd_n(rd_n[1]), .wr_n(wr_n[1]),
    .rfsh_n(), .halt_n(halt_n[1]), .busak_n(), .A(A[1]), .di(di[1]), .dout(dout[1]), .late
  );

  // tv80's own state, to know what an acknowledge must be given and when it takes data
  wire [1:0] ref_im = a.i_tv80_core.IStatus;
  wire       ref_t2 = a.i_tv80_core.tstate[2];
  logic [7:0] junk = 8'h5a;
  always @(posedge clk) junk <= {junk[6:0], junk[7] ^ junk[5] ^ junk[4] ^ junk[3]} ^ cyc[7:0];

  longint nwr = 0, nfetch = 0, ninta = 0, nio = 0;

  for (genvar k = 0; k < 2; k++) begin : side
    logic [7:0] mem [0:65535];
    wire mem_wr = !mreq_n[k] && !wr_n[k];
    wire io_wr  = !iorq_n[k] && !wr_n[k];
    wire in_raw = !iorq_n[k] && !rd_n[k];
    wire inta_raw = !iorq_n[k] && rd_n[k] && wr_n[k];
    logic        wr_d = 1'b0, in_d = 1'b0, inta_d = 1'b0, in_hold = 1'b0, inta_hold = 1'b0;
    logic        wr_io = 1'b0;
    logic [15:0] aw_l;
    logic  [7:0] dw_l, in_q, vec_q;
    longint      nin = 0, nack = 0;
    // the committed writes, for the comparison
    logic [15:0] last_a;
    logic  [7:0] last_d;
    logic        last_io;
    longint      wcount = 0;
    function automatic logic [7:0] hash(input longint n, input logic [15:0] adr);
      longint h = (n * 64'd2654435761) ^ (longint'(adr) * 64'd40503);
      return h[23:16];
    endfunction
    wire [7:0] good = (inta_raw || inta_hold) ? vec_q : (in_raw || in_hold) ? in_q : mem[A[k]];
    assign di[k] = (glitch && !(cen && ref_t2)) ? (good ^ junk) : good;
    always @(posedge clk) begin
      wr_d <= mem_wr || io_wr; in_d <= in_raw; inta_d <= inta_raw;
      if (!mreq_n[k]) begin in_hold <= 1'b0; inta_hold <= 1'b0; end
      else if (in_raw) in_hold <= 1'b1;
      else if (inta_raw) inta_hold <= 1'b1;
      if (in_raw && !in_d) begin in_q <= hash(nin, A[k]); nin <= nin + 1; end
      if (inta_raw && !inta_d) begin
        // IM 0 runs the byte as an opcode: an RST (not RST 0), now and then INC B or NOP-like
        // one-byte instructions
        if (ref_im == 2'd0) begin
          case (nack % 5)
            0: vec_q <= 8'h04;
            1: vec_q <= 8'hd7;
            default: vec_q <= 8'hc7 | (((hash(nack, 16'h1) & 8'h7) == 0 ? 8'h1 : (hash(nack, 16'h1) & 8'h7)) << 3);
          endcase
        end else vec_q <= hash(nack, 16'h2);
        nack <= nack + 1;
      end
      if (mem_wr || io_wr) begin aw_l <= A[k]; dw_l <= dout[k]; wr_io <= io_wr; end
      if (!(mem_wr || io_wr) && wr_d) begin
        last_a <= aw_l; last_d <= dw_l; last_io <= wr_io; wcount <= wcount + 1;
        if (!wr_io && aw_l[15]) mem[aw_l] <= dw_l;
      end
    end
  end

  // ------------------------------------------------------------------ the comparison
  int   dv = 0;
  logic m1_d = 1'b1;
  initial begin
    if (!$value$plusargs("prog=%s", prog_name)) prog_name = "build/sim/z80u/stress.bin";
    void'($value$plusargs("clocks=%d", stop_at));
    void'($value$plusargs("cen=%d", cen_mode));
    void'($value$plusargs("irq=%d", irq_mean));
    void'($value$plusargs("glitch=%d", glitch));
    void'($value$plusargs("trace=%d", trace));
    void'($value$plusargs("rst=%d", rst_at));
    if (!$value$plusargs("cover=%s", cover_name)) cover_name = "";
    void'($value$plusargs("regs=%d", regs));
    if ($value$plusargs("seed=%d", seed)) lfsr = 32'h1234567 ^ (seed * 32'h9e3779b1);
    begin
      int fd, n;
      fd = $fopen(prog_name, "rb");
      if (fd == 0) begin $display("cannot open %s", prog_name); $finish; end
      n = $fread(image, fd);
      $fclose(fd);
    end
    for (int i = 0; i < 65536; i++) begin side[0].mem[i] = image[i]; side[1].mem[i] = image[i]; end
    repeat (24) @(posedge clk);
    reset_n <= 1'b1;
  end

  // +regs=1: the registers, too, at every opcode fetch (the enable that ends T2 of M1, when
  // both have finished the instruction before and neither has begun the new one). z80u keeps
  // PC incremented already.
  bit regs = 1'b0;
  wire [7:0] tvh [8] = a.i_tv80_core.i_reg.RegsH;
  wire [7:0] tvl [8] = a.i_tv80_core.i_reg.RegsL;
  function automatic logic [15:0] tvr(input int i);
    return {tvh[i], tvl[i]};
  endfunction
  function automatic logic [15:0] ur(input int s, input int p);   // set s, pair p of z80u
    case (p)
      0: return b.rf[{1'b0, s[0], 2'd0}];
      1: return b.rf[{1'b0, s[0], b.exdh[s], !b.exdh[s]}];
      default: return b.rf[{1'b0, s[0], !b.exdh[s], b.exdh[s]}];
    endcase
  endfunction
  longint nregs = 0;
  always @(posedge clk) if (reset_n && regs && cen && a.i_tv80_core.mcycle[0] && a.i_tv80_core.tstate[2]) begin
    string w;
    w = "";
    for (int s = 0; s < 2; s++) for (int p = 0; p < 3; p++)
      if (tvr(s * 4 + p) !== ur(s, p)) w = $sformatf("%s set %0d pair %0d: %04x / %04x;", w, s, p, tvr(s * 4 + p), ur(s, p));
    if (tvr(3) !== b.rf[3]) w = {w, " IX;"};
    if (tvr(7) !== b.rf[7]) w = {w, " IY;"};
    if (a.i_tv80_core.ACC !== b.rf[{3'b100, b.af_alt}][7:0]) w = $sformatf("%s A %02x / %02x;", w, a.i_tv80_core.ACC, b.rf[{3'b100, b.af_alt}][7:0]);
    if (a.i_tv80_core.F !== b.F) w = $sformatf("%s F %02x / %02x;", w, a.i_tv80_core.F, b.F);
    if (a.i_tv80_core.Ap !== b.rf[{3'b100, !b.af_alt}][7:0]) w = {w, " A';"};
    if (a.i_tv80_core.Fp !== b.Fp) w = {w, " F';"};
    if (a.i_tv80_core.SP !== b.rf[11]) w = $sformatf("%s SP %04x / %04x;", w, a.i_tv80_core.SP, b.rf[11]);
    if (a.i_tv80_core.I !== b.rf[13][7:0]) w = {w, " I;"};
    if (a.i_tv80_core.IntE_FF1 !== b.iff1 || a.i_tv80_core.IntE_FF2 !== b.iff2) w = {w, " IFF;"};
    if (a.i_tv80_core.IStatus !== b.im) w = {w, " IM;"};
    nregs <= nregs + 1;
    if (w != "") begin
      $display("registers differ before the fetch at %04x (tv80s / z80u):%s", A[0], w);
      fail("registers");
    end
  end

  // which opcodes ran: {DD/FD in force, prefix set, opcode}, taken in T3 of tv80's M1 (and of
  // the fetch without M1 after DD CB d)
  bit seen [0:2047];
  int nseen = 0;
  always @(posedge clk) if (reset_n && cen && a.i_tv80_core.tstate[3] &&
                            (a.i_tv80_core.mcycle[0] || a.i_tv80_core.mcycle[6])) begin
    automatic int key = {a.i_tv80_core.XY_State != 2'd0, a.i_tv80_core.ISet, a.i_tv80_core.IR};
    if (!seen[key]) begin seen[key] = 1'b1; nseen <= nseen + 1; end
  end

  task automatic fail(input string what);
    $display("FAIL at clock %0d: %s", cyc, what);
    $display("  tv80s: m1 %b mreq %b iorq %b rd %b wr %b halt %b A %04x dout %02x  (mcycle %07b tstate %07b IR %02x ISet %0d PC %04x)",
             m1_n[0], mreq_n[0], iorq_n[0], rd_n[0], wr_n[0], halt_n[0], A[0], dout[0],
             a.i_tv80_core.mcycle, a.i_tv80_core.tstate, a.i_tv80_core.IR, a.i_tv80_core.ISet, a.i_tv80_core.PC);
    $display("  z80u : m1 %b mreq %b iorq %b rd %b wr %b halt %b A %04x dout %02x  (upc %0d IR %02x iset %0d late %b)",
             m1_n[1], mreq_n[1], iorq_n[1], rd_n[1], wr_n[1], halt_n[1], A[1], dout[1], b.upc, b.IR, b.iset, late);
    $display("  %0d opcode fetches, %0d acknowledges, %0d writes before it", nfetch, ninta, nwr);
    $finish;
  endtask

  longint rst_at = -1;
  always @(posedge clk) begin
    cyc <= cyc + 1;
    if (cyc == rst_at) reset_n <= 1'b0;          // a second reset, in the middle of the program
    if (cyc == rst_at + 24) reset_n <= 1'b1;
    if (reset_n) begin
      m1_d <= m1_n[0];
      if (m1_d && !m1_n[0]) begin
        nfetch <= nfetch + 1;
        if (trace) $display("%0d: fetch %04x  %02x %02x %02x %02x", cyc, A[0], side[0].mem[A[0]],
                            side[0].mem[A[0] + 16'd1], side[0].mem[A[0] + 16'd2], side[0].mem[A[0] + 16'd3]);
      end
      if (side[0].inta_raw && !side[0].inta_d) ninta <= ninta + 1;
      if (side[0].in_raw && !side[0].in_d) nio <= nio + 1;
      if (m1_n[0] !== m1_n[1] || mreq_n[0] !== mreq_n[1] || iorq_n[0] !== iorq_n[1] ||
          rd_n[0] !== rd_n[1] || wr_n[0] !== wr_n[1] || halt_n[0] !== halt_n[1]) fail("control pins");
      if (A[0] !== A[1]) fail("address");
      // dout: from the enable that ends T1 of a write cycle, for two T-states
      if (!wr_n[0] && cen && dv == 0) dv <= 3;
      else if (cen && dv != 0) dv <= dv - 1;
      if (dv != 0 && dv != 3 && dout[0] !== dout[1]) fail("dout in a write cycle");
      if (dv == 3 && !cen && dout[0] !== dout[1]) fail("dout in a write cycle");
      if (side[0].wcount != side[1].wcount) fail("number of writes");
      if (side[0].wcount != 0 && (side[0].last_a !== side[1].last_a || side[0].last_d !== side[1].last_d ||
                                  side[0].last_io !== side[1].last_io)) begin
        $display("  write: tv80s %04x <- %02x, z80u %04x <- %02x", side[0].last_a, side[0].last_d,
                 side[1].last_a, side[1].last_d);
        fail("a write");
      end
      nwr <= side[0].wcount;
      if (late) fail("z80u: an enable came before the microprogram was ready (late)");
      if (b.rwhaz) fail("z80u: a register was read in the clock after its write");
      if (cyc >= stop_at) begin
        $display("PASS: %0d clocks, %0d opcode fetches, %0d interrupt acknowledges, %0d writes, %0d I/O reads, pins equal on every clock%s",
                 cyc, nfetch, ninta, nwr, nio, regs ? ", registers equal at every fetch" : "");
        $display("      %0d different opcodes (prefix state and opcode), last fetch near %04x", nseen, A[0]);
        if (cover_name != "") begin
          int fd;
          fd = $fopen(cover_name, "w");
          for (int i = 0; i < 2048; i++) if (seen[i]) $fdisplay(fd, "%03x", i);
          $fclose(fd);
        end
        $finish;
      end
    end
  end
endmodule
