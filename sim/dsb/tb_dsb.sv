// SPDX-License-Identifier: GPL-3.0-or-later
//
// The music board (rtl/dsb/m1_dsb.sv) with the Z80 it shares (rtl/z80u/z80u.sv, DUAL; the first program
// here is NOPs) and the game's memory image: the board's Z80 program runs, gets the bytes the sound
// board would send (+rx: "ms:hex,ms:hex,..."), and what it does is printed (port writes) and checked:
// the sample pairs the board plays must be those of build/sim/dsb/dsb_ref.txt (tools/mpeg_hw.py tbref2:
// the stream from the start address the Z80 set), in order, and its output the pair times volume / 128.
//
//   +img=FILE   the memory image (build/image/swa.img)     +ms=N   how long (default 400)
`timescale 1ns/1ps
module tb_dsb;
  logic clk = 1'b0, rst = 1'b1;
  always #5 clk = ~clk;
  localparam int CLK_MS = 74250;

  logic [7:0] img [0:46137343];
  string      img_name, rx_plan;
  int         ms_stop = 400;

  // the Z80, its first program all NOPs
  logic        cen = 1'b0, ctx, late;
  logic        m1_n, mreq_n, iorq_n, rd_n, wr_n;
  logic [15:0] a;
  logic [7:0]  dout, di1;
  logic        cen1, int_n1;
  int          cg = 0;
  always @(posedge clk) begin cen <= 1'b0; cg <= cg + 1; if (cg == 8) begin cg <= 0; cen <= !rst; end end
  z80u #(.DUAL(1'b1)) cpu (
    .reset_n(!rst), .clk, .cen, .wait_n(1'b1), .int_n(1'b1), .nmi_n(1'b1), .busrq_n(1'b1),
    .m1_n, .mreq_n, .iorq_n, .rd_n, .wr_n, .rfsh_n(), .halt_n(), .busak_n(), .A(a), .di(8'h00), .dout, .late,
    .dual_on(1'b1), .cen1, .int_n1, .di1, .ctx
  );

  logic        rx_stb = 1'b0;
  logic [7:0]  rx_data;
  logic        m_req, m_we, m_ack = 1'b0;
  logic [25:2] m_addr;
  logic [31:0] m_wdata, m_rdata;
  logic [3:0]  m_mask;
  logic signed [15:0] au_l, au_r;
  m1_dsb #(.TAB_FILE("rtl/dsb/mpeg_tab.mem")) dsb (
    .clk, .rst, .ctx, .a, .dout, .m1_n, .mreq_n, .iorq_n, .rd_n, .wr_n, .cen1, .int_n1, .di1,
    .rx_stb, .rx_data, .m_req, .m_we, .m_addr, .m_wdata, .m_mask, .m_ack, .m_rdata, .au_l, .au_r
  );

  // the memory: an answer some clocks after the request
  int mw = 0;
  always @(posedge clk) begin
    m_ack <= 1'b0;
    if (m_req && !m_ack) begin
      mw <= mw + 1;
      if (mw == 7) begin
        int ba;
        ba = int'({m_addr, 2'b00});
        mw <= 0;
        m_ack <= 1'b1;
        if (m_we) begin
          for (int i = 0; i < 4; i++) if (m_mask[i]) img[ba + i] <= m_wdata[8 * i +: 8];
        end else m_rdata <= {img[ba + 3], img[ba + 2], img[ba + 1], img[ba]};
      end
    end else mw <= 0;
  end

  // the bytes from the sound board
  int rx_ms [32], rx_val [32], rx_n = 0;
  longint cyc = 0;
  always @(posedge clk) begin
    cyc <= cyc + 1;
    rx_stb <= 1'b0;
    for (int i = 0; i < rx_n; i++)
      if (cyc == longint'(rx_ms[i]) * CLK_MS) begin rx_stb <= 1'b1; rx_data <= 8'(rx_val[i]); end
  end

  // what the board does
  int tr_n = 0;
  logic [6:0] vol_d = 7'h7F;
  logic m1_dd = 1'b1;
  int ref_fd, nref = 0, npop = 0, nzero = 0, bad = 0, badv = 0;
  logic [15:0] rl, rr;
  logic [15:0] e_l, e_r;
  logic        chk = 1'b0;
  int          amax = 0, omax = 0, nout = 0;
  int          hl [4] = '{0, 0, 0, 0}, hr [4] = '{0, 0, 0, 0};
  function automatic logic [15:0] expect_out(input int h [4], input int phase, input int vol);
    real w0, w1, w2, w3, y;
    longint m, v;
    // Catmull-Rom at 0, 2/3 and 1/3 between h[1] and h[2], in 1/1024 as the circuit rounds them
    case (phase)
      0:       begin w0 = 0;   w1 = 1024; w2 = 0;   w3 = 0;   end
      1:       begin w0 = -38; w1 = 341;  w2 = 797; w3 = -76; end
      default: begin w0 = -76; w1 = 797;  w2 = 341; w3 = -38; end
    endcase
    y = w0 * h[0] + w1 * h[1] + w2 * h[2] + w3 * h[3];
    m = longint'($floor((y + 512.0) / 1024.0));
    if (m > 32767) m = 32767;
    if (m < -32768) m = -32768;
    v = m * vol;
    expect_out = 16'(longint'($floor(real'(v) / 128.0)));
  endfunction
  always @(posedge clk) if (!rst) begin
    if ($test$plusargs("trace") && cyc < 4000 && (cyc % 20 == 0 || dsb.m_ack)) $display("c%0d ctx %0d a %04x m1 %0d mreq %0d rd %0d cen1 %0d miss %0d m_req %0d own %0d upc %0d", cyc, ctx, a, m1_n, mreq_n, rd_n, cen1, dsb.miss, m_req, dsb.own, cpu.upc);
    if (rx_stb) tr_n = 40;
    m1_dd <= m1_n;
    if ($test$plusargs("trace2") && tr_n > 0 && ctx && !m1_n && m1_dd) begin
      tr_n--;
      $display("  M1 %04x iff1 %0d im %0d int_n1 %0d halt %0d intcyc %0d rxrdy %0d", a, cpu.iff1, cpu.im, int_n1, cpu.halt, cpu.intcyc, dsb.rxrdy);
    end
    if (dsb.io_w && !$test$plusargs("vollog")) $display("%0d ms: port %02x <- %02x", cyc / CLK_MS, dsb.wa[7:0], dsb.wd);
    // +vollog: only the volume as it changes, with the time in microseconds (2026-12-02: the stutter in a fade)
    vol_d <= dsb.vol;
    if ($test$plusargs("vollog") && dsb.vol !== vol_d) $display("%0d us: volume %0d", cyc * 1000 / CLK_MS, dsb.vol);
    if (dsb.io_rd && dsb.a[7:0] == 8'hF0 && !dsb.f0_pend) $display("%0d ms: byte %02x read", cyc / CLK_MS, dsb.rxd);
    chk <= 1'b0;
    if (dsb.q_pop) begin
      npop++;
      if ($fscanf(ref_fd, "%h %h", rl, rr) == 2) begin
        nref++;
        if (rl !== dsb.q_l || rr !== dsb.q_r) begin
          if (bad < 8) $display("pair %0d: %04x %04x, the reference has %04x %04x", npop, dsb.q_l, dsb.q_r, rl, rr);
          bad++;
        end
      end
    end
    // the output: 48,000 values a second from the pairs played (after the channel choice), by a model of
    // its own: four pairs, the weights as fractions, the volume
    if (dsb.h_we) begin
      if (!dsb.h_wa[0]) begin for (int k = 0; k < 3; k++) hl[k] = hl[k + 1]; hl[3] = int'($signed(dsb.h_wd)); end
      else              begin for (int k = 0; k < 3; k++) hr[k] = hr[k + 1]; hr[3] = int'($signed(dsb.h_wd)); end
    end
    if (dsb.rs == 5'd0) begin            // a value begins: what it must become
      e_l <= expect_out(hl, int'(dsb.ph), int'(dsb.vol));
      e_r <= expect_out(hr, int'(dsb.ph), int'(dsb.vol));
    end
    if (dsb.o_new) begin
      nout++;
      if (e_l !== au_l || e_r !== au_r) begin
        if (badv < 6) $display("value %0d (phase %0d): %0d %0d, expected %0d %0d", nout, dsb.ph, $signed(au_l), $signed(au_r), $signed(e_l), $signed(e_r));
        badv++;
      end
      if (int'($signed(au_l)) > omax) omax = int'($signed(au_l));
      if (hl[1] > amax) amax = hl[1];
    end
    if (cyc == longint'(ms_stop) * CLK_MS) begin
      $display("%0d pairs played (%0d compared with the reference, %0d differ), %0d output values wrong, late %0d, state %0d, position %0h",
               npop, nref, bad, badv, late, dsb.mp_state, dsb.pos >> 3);
      $display("largest sample %0d, largest output %0d", amax, omax);
      $display("%0d output values", nout);
      if (npop > 2000 && nref == npop && bad == 0 && badv == 0 && omax > 1000 && nout > 3000) $display("PASS");
      else $display("FAIL");
      $finish;
    end
  end

  initial begin
    int fd, n, p;
    string tok;
    if (!$value$plusargs("img=%s", img_name)) img_name = "build/image/swa.img";
    void'($value$plusargs("ms=%d", ms_stop));
    if (!$value$plusargs("rx=%s", rx_plan)) rx_plan = "50:00,60:01";
    fd = $fopen(img_name, "rb");
    if (fd == 0) begin $display("cannot open %s", img_name); $finish; end
    n = $fread(img, fd);
    $fclose(fd);
    // "ms:hex,ms:hex"
    p = 0;
    while (p < rx_plan.len()) begin
      int q, ms, v;
      q = p;
      while (q < rx_plan.len() && rx_plan[q] != ",") q++;
      tok = rx_plan.substr(p, q - 1);
      if ($sscanf(tok, "%d:%h", ms, v) == 2) begin rx_ms[rx_n] = ms; rx_val[rx_n] = v; rx_n++; end
      p = q + 1;
    end
    ref_fd = $fopen("build/sim/dsb/dsb_ref.txt", "r");
    repeat (60) @(posedge clk);
    rst <= 1'b0;
  end
endmodule
