// The coprocessor of rtl/m1/m1_sys.sv (MiSTer's m1_tgp with its interface) against MAME: the
// V60's accesses to it, as MAME made them while a game was played (tools/mame/copro_log.lua,
// copro.txt), are replayed in the same order through the system's bus (the V60 itself is left
// out: `define M1_EXT_BUS), and every word that comes back is compared with MAME's.
//   +log=FILE   copro.txt          +img=FILE   the memory image (program, tables)
//   +max=N      stop after N accesses           +stop=N   after N differences (default 12)
// The result does not depend on timing as long as the game does not write the coprocessor's RAM
// while a command that uses it is still under way: before an access that is not the FIFO's the
// replay waits until the input FIFO is empty and 4,000 clocks have passed.
`timescale 1ns/1ps
module tb_tgp_replay;
  localparam int SIZE = 'h2C00000;
  logic clk = 1'b0, clk_40 = 1'b0, rst = 1'b1;
  always #6.734 clk = ~clk;
  always #12.5 clk_40 = ~clk_40;
  // +tgpns=<half period in ns>: the coprocessor's clock (default 12.5: 40 MHz, as on the Pocket)
  logic clk_tgp = 1'b0;
  real  tgp_half = 12.5;
  initial void'($value$plusargs("tgpns=%f", tgp_half));
  always #(tgp_half) clk_tgp = ~clk_tgp;

  logic        mem_valid, mem_write, mem_rvalid = 1'b0;
  logic [25:2] mem_addr;
  logic [31:0] mem_wdata, mem_rdata = 32'd0;
  logic [3:0]  mem_mask;
  logic [2:0]  mem_tag, mem_rtag = 3'd0;
  logic        ext_req = 1'b0, ext_we = 1'b0, ext_io = 1'b0, ext_ack, ext_ready;
  logic [29:0] ext_addr = '0;
  logic [3:0]  ext_be = '0;
  logic [31:0] ext_wdata = '0, ext_rdata;
  bit          busy = 1'b0;

  m1_sys #(.SOUND(1'b0), .G3D(1'b0)) dut ( .io2(1'b0), .g3d_p0free(1'b0),
    .clk, .rst, .rst_vt(rst), .clk_40, .clk_tgp, .vb_hold_off(1'b0), .dbg_vbhold(), .vclr(1'b0), .snd_big(1'b0),
    .mem_valid, .mem_ready(!busy), .mem_write, .mem_addr, .mem_wdata, .mem_mask, .mem_tag,
    .mem_rvalid, .mem_rdata, .mem_rtag,
    .fast60(1'b0), .in0(8'hff), .in1(8'hff), .in2(8'hff), .adc3(8'h00), .adc4(8'hff), .adc5(8'hff), .adc_wheel(8'h80), .adc_accel(8'h00), .adc_brake(8'h00),
    .p_ready(2'b00), .p_take(2'b00), .p_rvalid(2'b00), .p_rdata('0), .sram_dq_in(16'd0),
    .ext_req, .ext_we, .ext_io, .ext_addr, .ext_be, .ext_wdata, .ext_ack, .ext_ready, .ext_rdata
  );

  logic [7:0] mem [0:SIZE-1];
  int         cnt = 0;
  logic [25:0] ja;
  logic [2:0]  jt;
  always @(posedge clk) begin
    mem_rvalid <= 1'b0;
    if (mem_valid && !busy) begin
      ja = {mem_addr, 2'b00};
      if (mem_write) begin
        if (ja < SIZE) for (int i = 0; i < 4; i++) if (mem_mask[i]) mem[ja + i] <= mem_wdata[8*i +: 8];
        busy <= 1'b1; cnt <= 2; jt <= 3'd7;
      end else begin
        busy <= 1'b1; cnt <= 4; jt <= mem_tag;
      end
    end
    if (busy) begin
      cnt <= cnt - 1;
      if (cnt <= 1) begin
        busy <= 1'b0;
        if (jt != 3'd7) begin
          mem_rvalid <= 1'b1; mem_rtag <= jt;
          mem_rdata  <= ja < SIZE ? {mem[ja + 3], mem[ja + 2], mem[ja + 1], mem[ja]} : 32'd0;
        end
      end
    end
  end

  string  logname, imgname, rw, sp;
  int     fd, n, r, bad = 0, stop = 12, idle;
  longint k = 0, max = 0, reads = 0, cmp = 0, t = 0;
  logic [31:0] addr, data, mask, got;
  logic        was_fifo = 1'b0, is_fifo;
  // a word's low half waits for its high half: the word is compared as a whole
  logic        lo_pend = 1'b0;
  logic [31:0] lo_addr, g32, e32;
  logic [15:0] lo_got, lo_exp;
  longint      lo_k = 0, tiny = 0;
  always @(posedge clk) t <= t + 1;
  initial begin
    if (!$value$plusargs("log=%s", logname)) logname = "build/mamerun_vf/copro.txt";
    if (!$value$plusargs("img=%s", imgname)) imgname = "build/image/vf.img";
    void'($value$plusargs("max=%d", max));
    void'($value$plusargs("stop=%d", stop));
    fd = $fopen(imgname, "rb");
    n = $fread(mem, fd);
    $fclose(fd);
    $display("%s: %0d bytes", imgname, n);
    fd = $fopen(logname, "r");
    if (fd == 0) begin $display("cannot open %s", logname); $finish; end
    repeat (40) @(posedge clk);
    rst <= 1'b0;
    @(posedge clk);
    while (!ext_ready) @(posedge clk);
    repeat (2000) @(posedge clk);
    while (!$feof(fd)) begin
      r = $fscanf(fd, "%s %s %h %h %h\n", rw, sp, addr, data, mask);
      if (r != 5) break;
      k++;
      if (max != 0 && k > max) break;
      is_fifo = addr[19:17] == 3'b100;
      if (!is_fifo && was_fifo) begin
        idle = 0;
        while (idle < 4000) begin @(posedge clk); idle = dut.fin_valid ? 0 : idle + 1; end
      end
      was_fifo = is_fifo;
      ext_addr  <= addr[31:2];
      ext_io    <= sp == "i";
      ext_we    <= rw == "W";
      ext_be    <= {mask[15:8] != 0, mask[7:0] != 0} << (addr[1] ? 2 : 0);
      ext_wdata <= addr[1] ? {data[15:0], 16'd0} : {16'd0, data[15:0]};
      ext_req   <= 1'b1;
      @(posedge clk);
      while (!ext_ack) @(posedge clk);
      ext_req <= 1'b0;
      if (rw == "R") begin
        reads++;
        got = addr[1] ? {16'd0, ext_rdata[31:16]} : {16'd0, ext_rdata[15:0]};
        if (addr[19:17] != 3'b110) begin              // (not the status port)
          cmp++;
          if (lo_pend && addr != lo_addr + 2) begin     // (a low half that stayed alone)
            lo_pend = 1'b0;
            if (lo_got != lo_exp) begin
              bad++;
              $display("DIFFERENT at access %0d: read %06x gives %04x, MAME %04x", lo_k, lo_addr[23:0], lo_got, lo_exp);
            end
          end
          if (!addr[1] && mask[15:0] == 16'hffff) begin
            lo_pend = 1'b1; lo_addr = addr; lo_k = k;
            lo_got = got[15:0]; lo_exp = data[15:0];
          end else if (lo_pend) begin
            lo_pend = 1'b0;
            g32 = {got[15:0] & mask[15:0], lo_got};
            e32 = {data[15:0] & mask[15:0], lo_exp};
            if (g32 != e32) begin
              if (g32[30:23] == 8'd0 && e32[30:23] == 8'd0) begin
                tiny++;
                if (tiny <= 4) $display("(zero/denormal at access %0d: %08x, MAME %08x)", lo_k, g32, e32);
              end else begin
                bad++;
                $display("DIFFERENT at access %0d (clock %0d): read %s %06x gives %08x, MAME %08x",
                         lo_k, t, sp, lo_addr[23:0], g32, e32);
              end
            end
          end else if ((got & mask) != (data & mask)) begin
            bad++;
            $display("DIFFERENT at access %0d (clock %0d): read %s %06x gives %04x, MAME %04x (mask %04x)",
                     k, t, sp, addr[23:0], got[15:0] & mask[15:0], data[15:0] & mask[15:0], mask[15:0]);
          end
          if (bad >= stop) break;
        end
      end
      @(posedge clk);
    end
    $display("%0d accesses replayed, %0d reads compared, %0d different, %0d clocks", k, cmp, bad, t);
    if (tiny != 0) $display("%0d words differ only as zero / denormal (both exponents 0)", tiny);
    if (bad == 0) $display("PASS: the coprocessor answers as MAME's"); else $display("FAIL");
    $finish;
  end
  // a read that never returns: the coprocessor did not produce what MAME's did
  longint last_k = -1, stuck = 0;
  always @(posedge clk) begin
    if (k == last_k && ext_req) stuck <= stuck + 1; else stuck <= 0;
    last_k <= k;
    if (stuck == 40_000_000) begin
      $display("FAIL: access %0d (%s %s %06x) is not answered", k, rw, sp, addr[23:0]);
      $finish;
    end
  end
  // +tgpspeed: the coprocessor's instructions per clock of clk_40, and how many of its clocks it spends at
  // its idle loop (the program's FIFO poll at 0x4C..0x53 - see m1_tgp.sv) - its working speed
  longint t_ret = 0, t_clk = 0, t_idle = 0, t_xw = 0, t_rw = 0, t_pop = 0;
  always @(posedge clk_tgp) if (!rst && $test$plusargs("tgpspeed")) begin
    t_clk <= t_clk + 1;
    if (dut.tgp.retire) t_ret <= t_ret + 1;
    if (dut.tbl_req || dut.dat_req) t_xw <= t_xw + 1;
    if (dut.tg_req) t_rw <= t_rw + 1;
    if (dut.fin_pop) t_pop <= t_pop + 1;
    if (dut.tgp.retire_pc >= 16'h004C && dut.tgp.retire_pc <= 16'h0053) t_idle <= t_idle + 1;
  end
  // +tgpspeed: where the clocks go - clocks in each state of mb86233_core, and the instructions by kind
  longint st_n [16];
  longint k_n [8];
  longint k_c [8];        // clocks of the instructions of each kind (from one retire to the next)
  longint k_t = 0;
  int     k_last = 0;
  initial begin for (int i = 0; i < 16; i++) st_n[i] = 0; for (int i = 0; i < 8; i++) begin k_n[i] = 0; k_c[i] = 0; end end
  always @(posedge clk_tgp) if (!rst && $test$plusargs("tgpspeed")) begin
    st_n[dut.tgp.core.state] <= st_n[dut.tgp.core.state] + 1;
    k_t <= k_t + 1;
    if (dut.tgp.retire) begin
      automatic int k = dut.tgp.core.d_lab ? 0 : dut.tgp.core.d_ldmov ? 1 : dut.tgp.core.d_ldi ? 2 :
                        dut.tgp.core.d_branch ? 3 : dut.tgp.core.d_repgrp ? 4 : dut.tgp.core.d_stm ? 5 :
                        dut.tgp.core.d_lipl ? 6 : 7;
      k_n[k] <= k_n[k] + 1;
      k_c[k] <= k_c[k] + (k_t + 1 - k_last);
      k_last <= k_t + 1;
    end
  end
  // +tgpspeed: the clocks the coprocessor waits - for a FIFO word (empty), for room in the FIFO out (full), for an
  // io answer (the RAM outside, the tables, the data ROM)
  longint w_fin = 0, w_fout = 0, w_io = 0, w_alu = 0;
  always @(posedge clk_tgp) if (!rst && $test$plusargs("tgpspeed")) begin
    if (dut.tgp.core.mem_stall && dut.tgp.fifo_rd) w_fin <= w_fin + 1;
    if (dut.tgp.core.mem_stall && dut.tgp.fifo_wr) w_fout <= w_fout + 1;
    if ((dut.tgp.core.io_rd || dut.tgp.core.io_wr) && !dut.tgp.core.io_ack) w_io <= w_io + 1;
    if (dut.tgp.core.state == 4'd8 && !dut.tgp.core.alu_ready) w_alu <= w_alu + 1;
  end
  // the transfers by kind: register to register, register to memory, memory to register, memory to memory
  longint m_rr = 0, m_rm = 0, m_mr = 0, m_mm = 0;
  always @(posedge clk_tgp) if (!rst && $test$plusargs("tgpspeed") && dut.tgp.core.state == 4'd2 && dut.tgp.core.first
                                && dut.tgp.core.d_ldmov) begin
    if (dut.tgp.core.x_src_reg && dut.tgp.core.x_dst_reg) m_rr <= m_rr + 1;
    else if (dut.tgp.core.x_src_reg) m_rm <= m_rm + 1;
    else if (dut.tgp.core.x_dst_reg) m_mr <= m_mr + 1;
    else m_mm <= m_mm + 1;
  end
  final if ($test$plusargs("tgpspeed"))
    $display("TGP moves: reg>reg %0d, reg>mem %0d, mem>reg %0d, mem>mem %0d", m_rr, m_rm, m_mr, m_mm);
  final if ($test$plusargs("tgpspeed"))
    $display("TGP waits: FIFO in empty %0d, FIFO out full %0d, io %0d, ALU (divide) %0d clocks", w_fin, w_fout, w_io, w_alu);
  final if ($test$plusargs("tgpspeed")) begin
    automatic string nm [16] = '{"FETCH", "FETCH_W", "SRC", "SRC_W", "LABA", "LABB_W", "DST", "DST_W",
                                 "ALU", "RETIRE", "BRUL_RD", "BRUL_W", "-", "-", "-", "-"};
    automatic string kn [8] = '{"lab", "ld/mov", "ldi", "branch", "0x0f group", "stm", "lipl", "other"};
    for (int i = 0; i < 12; i++) $display("TGP state %-8s %10d clocks (%5.1f %%)", nm[i], st_n[i], 100.0 * real'(st_n[i]) / real'(k_t));
    for (int i = 0; i < 8; i++) if (k_n[i] != 0)
      $display("TGP kind %-10s %9d instructions (%5.1f %%), %5.2f clocks each", kn[i], k_n[i],
               100.0 * real'(k_n[i]) / real'(t_ret), real'(k_c[i]) / real'(k_n[i]));
  end
  final if ($test$plusargs("tgpspeed"))
    $display("TGP: %0d clocks of its own, %0d instructions retired (%0.2f clocks an instruction), %0d clocks with the retire PC in the idle loop",
             t_clk, t_ret, real'(t_clk) / real'(t_ret), t_idle);
  final if ($test$plusargs("tgpspeed"))
    $display("TGP: clocks with a table/data ROM read outstanding %0d (%0.1f %%), with a RAM access outstanding %0d (%0.1f %%), FIFO words taken %0d",
             t_xw, 100.0 * real'(t_xw) / real'(t_clk), t_rw, 100.0 * real'(t_rw) / real'(t_clk), t_pop);
endmodule
