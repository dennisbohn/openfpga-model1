// The sound board with fx68k (rtl/m1/m2_sound_board_pair.sv, what runs now) and with m68u
// (rtl/m1/m2_sound_board_m68u.sv) side by side, on the same input and the same memory, compared
// on every clock: the 68000's pins (AS, UDS, LDS, R/W, FC, the address while AS is low, the
// data of a write) and the board's sound outputs.
//
// The input is what the V60 sent the board in a run of the whole system (sim/m1sys/tb_m1sys.sv
// writes build/sim/m1sys/sound_rx.txt: "clock byte", clocks of clk_40 from the end of the
// board's reset); each board has its own 8-byte FIFO, filled at those clocks, as in m1_sys.
// Each board has its own memory channel for its program and samples, as m1_sys's: the program
// first, then the two MultiPCM, one request at a time, answered for one clock after a latency.
// The latency is a function of the channel's request count, so two boards that ask alike are
// answered alike, and it varies (by default 4 to 40 clocks), so that the 68000's wait states
// come in every phase.
//   +rx=FILE      the input (default build/m68u/sound_rx.txt)
//   +seconds=S    how long (default: until 1 s after the last byte)
//   +lat=N        a fixed latency instead
//   +raw=FILE     write board A's sound, 48,000 pairs a second, 16 bits, left first
//   +keep=1       go on after a difference (count them)
// Define IACK_VPA: both boards answer the interrupt acknowledge with VPA alone (no DTACK), as
// MAME's autovector; board A is then the pair board with that change (tools/sim_board2.sh
// derives it), board B the m68u board with IACK_DTACK 0.
`timescale 1ns/1ps
module tb_board2;
  logic clk = 1'b0, rst_n = 1'b0;
  always #12.5 clk = ~clk;
`ifdef IACK_VPA
  localparam bit IACK_DTACK = 1'b0;
`else
  localparam bit IACK_DTACK = 1'b1;
`endif

  // ------------------------------------------------------------ the image's sound parts
  logic [7:0] prog [0:'h1ffff];          // epr-14870a.7 as vr.img has it (1420000)
  logic [7:0] smp  [0:'h3fffff];         // the samples of both chips (1800000, 1A00000)
  int  lat = 0;
  function automatic int latency(input longint n);
    longint unsigned h;
    if (lat != 0) return lat;
    h = (n * 64'd2654435761) & 64'hffffffff;
    return 4 + int'((h >> 16) % 37);
  endfunction

  // ------------------------------------------------------------ the input
  longint cyc = 0;
  int     fd_rx;
  longint ev_clk = -1;
  int     ev_byte;
  longint last_rx = 0, n_rx = 0;
  task automatic next_rx;
    if ($fscanf(fd_rx, "%d %h\n", ev_clk, ev_byte) != 2) ev_clk = -1;
  endtask
  // the byte of the log's clock goes into both FIFOs at the edge after it (one block decides)
  logic       rx_now = 1'b0;
  logic [7:0] rx_byte;
  always @(posedge clk) begin
    rx_now <= 1'b0;
    if (rst_n && ev_clk >= 0 && cyc == ev_clk) begin
      rx_now <= 1'b1; rx_byte <= 8'(ev_byte); n_rx++; last_rx = cyc;
      next_rx();
    end
  end

  // ------------------------------------------------------------ the two boards
  logic [7:0]  rxd [2];
  logic        rxv [2], rxa [2];
  logic        rreq [2], rack [2], p1req [2], p1ack [2], p2req [2], p2ack [2];
  logic [17:1] raddr [2];
  logic [15:0] rdata [2];
  logic [21:3] p1addr [2], p2addr [2];
  logic [63:0] pdata [2];
  logic signed [15:0] sl [2], sr [2];

`ifdef IACK_VPA
  m2_sound_board_fxvpa #(.TICK_NUM(20), .TICK_DEN(40), .PCM_CACHE(1'b1)) A (
`else
  m2_sound_board_pair #(.TICK_NUM(20), .TICK_DEN(40), .PCM_CACHE(1'b1)) A (
`endif
    .clk, .rst_n,
    .rx_data(rxd[0]), .rx_valid(rxv[0]), .rx_ack(rxa[0]), .tx_data(), .tx_valid(), .tx_ack(1'b1),
    .rom_req(rreq[0]), .rom_addr(raddr[0]), .rom_ack(rack[0]), .rom_data(rdata[0]),
    .ram_req(), .ram_addr(), .ram_we(), .ram_be(), .ram_wdata(), .ram_ack(1'b0), .ram_data(16'd0),
    .pcm1_rom_req(p1req[0]), .pcm1_rom_addr(p1addr[0]), .pcm1_rom_data(pdata[0]), .pcm1_rom_ack(p1ack[0]),
    .pcm2_rom_req(p2req[0]), .pcm2_rom_addr(p2addr[0]), .pcm2_rom_data(pdata[0]), .pcm2_rom_ack(p2ack[0]),
    .snd_l(sl[0]), .snd_r(sr[0]),
    .dbg_pc(), .dbg_insns(), .dbg_ym_writes(), .dbg_pcm_writes(), .dbg_pcm_samples(),
    .dbg_pcm_lat(), .dbg_pcm_miss(), .dbg_pcm_under(), .dbg_pcm_level()
  );
  m2_sound_board_m68u #(.TICK_NUM(20), .TICK_DEN(40), .PCM_CACHE(1'b1), .IACK_DTACK(IACK_DTACK)) B (
    .clk, .rst_n,
    .rx_data(rxd[1]), .rx_valid(rxv[1]), .rx_ack(rxa[1]), .tx_data(), .tx_valid(), .tx_ack(1'b1),
    .rom_req(rreq[1]), .rom_addr(raddr[1]), .rom_ack(rack[1]), .rom_data(rdata[1]),
    .ram_req(), .ram_addr(), .ram_we(), .ram_be(), .ram_wdata(), .ram_ack(1'b0), .ram_data(16'd0),
    .pcm1_rom_req(p1req[1]), .pcm1_rom_addr(p1addr[1]), .pcm1_rom_data(pdata[1]), .pcm1_rom_ack(p1ack[1]),
    .pcm2_rom_req(p2req[1]), .pcm2_rom_addr(p2addr[1]), .pcm2_rom_data(pdata[1]), .pcm2_rom_ack(p2ack[1]),
    .snd_l(sl[1]), .snd_r(sr[1]),
    .dbg_pc(), .dbg_insns(), .dbg_ym_writes(), .dbg_pcm_writes(), .dbg_pcm_samples(),
    .dbg_pcm_lat(), .dbg_pcm_miss(), .dbg_pcm_under(), .dbg_pcm_level()
  );

  // ------------------------------------------------------------ input FIFO and memory, per board
  for (genvar k = 0; k < 2; k++) begin : side
    logic [7:0] fifo [8];
    logic [3:0] wr = 4'd0, rd = 4'd0;
    int         taken = 0;
    assign rxv[k] = wr != rd;
    assign rxd[k] = fifo[rd[2:0]];
    always @(posedge clk) begin
      if (!rst_n) begin wr <= 4'd0; rd <= 4'd0; end
      else begin
        if (rx_now) begin fifo[wr[2:0]] <= rx_byte; wr <= wr + 4'd1; end
        if (rxa[k] && rxv[k]) begin rd <= rd + 4'd1; taken++; end
      end
    end

    // the channel: program first, then MultiPCM 1, then 2; one at a time
    typedef enum logic [1:0] {M_IDLE, M_WAIT, M_DROP} mst_t;
    mst_t   st = M_IDLE;
    logic [1:0] sel;
    int     cnt;
    longint nreq = 0;
    logic [21:0] base;
    always @(posedge clk) begin
      rack[k] <= 1'b0; p1ack[k] <= 1'b0; p2ack[k] <= 1'b0;
      if (!rst_n) st <= M_IDLE;
      else unique case (st)
        M_IDLE: begin
          if (rreq[k])       begin sel <= 2'd0; st <= M_WAIT; cnt <= latency(nreq); nreq <= nreq + 1; end
          else if (p1req[k]) begin sel <= 2'd1; st <= M_WAIT; cnt <= latency(nreq); nreq <= nreq + 1; end
          else if (p2req[k]) begin sel <= 2'd2; st <= M_WAIT; cnt <= latency(nreq); nreq <= nreq + 1; end
        end
        M_WAIT: if (cnt > 1) cnt <= cnt - 1;
          else begin
            unique case (sel)
              2'd0: begin
                rdata[k] <= {prog[{raddr[k][16:1], 1'b1}], prog[{raddr[k][16:1], 1'b0}]};
                rack[k] <= 1'b1;
              end
              2'd1: begin
                base = {1'b0, p1addr[k][20:3], 3'b000};
                for (int i = 0; i < 8; i++) pdata[k][8*i +: 8] <= smp[base + i];
                p1ack[k] <= 1'b1;
              end
              default: begin
                base = {1'b1, p2addr[k][20:3], 3'b000};
                for (int i = 0; i < 8; i++) pdata[k][8*i +: 8] <= smp[base + i];
                p2ack[k] <= 1'b1;
              end
            endcase
            st <= M_DROP;
          end
        default: if (!(sel == 2'd0 ? rreq[k] : sel == 2'd1 ? p1req[k] : p2req[k])) st <= M_IDLE;
      endcase
    end
  end

  // ------------------------------------------------------------ the comparison
  longint stop_at = 0, diffs = 0, bus_cycles = 0, writes = 0, pairs = 0, nonzero = 0, ticks = 0;
  int     peak = 0, fd_raw = 0, s_acc = 0;
  bit     keep = 1'b0;
  logic   as_d = 1'b1;
  function automatic int mag(input logic signed [15:0] v);
    return v < 0 ? -int'(v) : int'(v);
  endfunction

  task automatic report_end;
    $display("%0d clocks (%0.2f s): %0d bytes in, %0d bus cycles (%0d writes), %0d sample pairs at 48 kHz, %0d not zero, peak %0d",
             cyc, real'(cyc) / 40.0e6, n_rx, bus_cycles, writes, pairs, nonzero, peak);
    $display("bytes taken by the boards: %0d, %0d; board A's 68000 waited for its program %0d times",
             side[0].taken, side[1].taken, side[0].nreq);
    if (diffs == 0) $display("PASS the two boards are equal on every clock: pins of the 68000 and sound");
    else $display("FAIL %0d clocks differ", diffs);
    if (fd_raw != 0) $fclose(fd_raw);
    $finish;
  endtask

  always @(posedge clk) if (rst_n) begin
    bit bad;
    string what;
    cyc <= cyc + 1;
    // the 68000's pins
    bad = 1'b0; what = "";
    if (A.asn !== B.asn || A.udsn !== B.udsn || A.ldsn !== B.ldsn || A.rwn !== B.rwn) begin
      bad = 1'b1; what = "strobes";
    end else if (!A.asn && (A.eab !== B.eab || A.fc !== B.fc)) begin
      bad = 1'b1; what = "address/FC";
    end else if (!A.asn && !A.rwn && (!A.udsn || !A.ldsn) && A.oedb !== B.oedb) begin
      bad = 1'b1; what = "write data";
    end else if (sl[0] !== sl[1] || sr[0] !== sr[1]) begin
      bad = 1'b1; what = "sound";
    end else if (rxa[0] !== rxa[1]) begin
      bad = 1'b1; what = "input taken";
    end
    if (bad) begin
      diffs++;
      if (diffs <= 10)
        $display("clock %0d: %s differ: fx68k AS %b UDS %b LDS %b RW %b FC %0d A %06x D %04x snd %0d %0d / m68u AS %b UDS %b LDS %b RW %b FC %0d A %06x D %04x snd %0d %0d (m68u at %06x)",
                 cyc, what, A.asn, A.udsn, A.ldsn, A.rwn, A.fc, {A.eab, 1'b0}, A.oedb, sl[0], sr[0],
                 B.asn, B.udsn, B.ldsn, B.rwn, B.fc, {B.eab, 1'b0}, B.oedb, sl[1], sr[1],
                 B.u_cpu.rfa[17][23:0] - 24'd4);
      if (!keep) report_end();
    end
    as_d <= A.asn;
    if (!A.asn && as_d) begin
      bus_cycles++;
      if (!A.rwn) writes++;
    end
    // the sound as the Pocket takes it, 48,000 pairs a second
    if (s_acc + 48000 >= 40000000) begin
      s_acc <= s_acc + 48000 - 40000000;
      pairs++;
      if (sl[0] != 0 || sr[0] != 0) nonzero++;
      if (mag(sl[0]) > peak) peak = mag(sl[0]);
      if (mag(sr[0]) > peak) peak = mag(sr[0]);
      if (fd_raw != 0) $fwrite(fd_raw, "%c%c%c%c", sl[0][7:0], sl[0][15:8], sr[0][7:0], sr[0][15:8]);
    end else s_acc <= s_acc + 48000;
    if ((stop_at != 0 && cyc >= stop_at) || (stop_at == 0 && ev_clk < 0 && cyc >= last_rx + 40000000))
      report_end();
  end

  initial begin
    int fd, n;
    real secs;
    string name;
    void'($value$plusargs("lat=%d", lat));
    void'($value$plusargs("keep=%d", keep));
    if ($value$plusargs("seconds=%f", secs)) stop_at = longint'(secs * 40.0e6);
    if ($value$plusargs("raw=%s", name)) fd_raw = $fopen(name, "wb");
    name = "build/m68u/sound_rx.txt";
    void'($value$plusargs("rx=%s", name));
    fd_rx = $fopen(name, "r");
    if (fd_rx == 0) begin
      $display("FAIL no input %s", name);
      $finish;
    end
    next_rx();
    fd = $fopen("build/image/vr.img", "rb");
    if (fd == 0) begin
      $display("FAIL no build/image/vr.img (tools/make_image.py)");
      $finish;
    end
    void'($fseek(fd, 'h1420000, 0));
    n = $fread(prog, fd);
    void'($fseek(fd, 'h1800000, 0));
    n += $fread(smp, fd);
    $fclose(fd);
    $readmemh("rtl/m68u/m68u_um0.mem", B.u_cpu.um0);
    $readmemh("rtl/m68u/m68u_um1.mem", B.u_cpu.um1);
    $readmemh("rtl/m68u/m68u_um2.mem", B.u_cpu.um2);
    $readmemh("rtl/m68u/m68u_um3.mem", B.u_cpu.um3);
    $readmemh("rtl/m68u/m68u_sync.mem", B.u_cpu.stab);
    $readmemh("rtl/m68u/m68u_dtab.mem", B.u_cpu.dtab);
    repeat (8) @(negedge clk);
    rst_n = 1'b1;
  end
endmodule
