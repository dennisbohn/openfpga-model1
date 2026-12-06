// The MiSTer core's two MultiPCM chips (m2_multipcm) and the shared pair (rtl/m1/m1_mpcm_pair.sv)
// side by side on the same register writes and the same sample ROMs, each side with its own
// m2_pcm_fetch and m2_pcm_rate as the sound board wires them (40 MHz, cache and rate stage on).
// Compared on every clock: both chips' ROM requests (request, address, slot), sample strobes and
// sample outputs, and behind them the memory requests and the rate stages' outputs.
//   +log=FILE    the register writes: lines "clock chip addr data bank1 bank2" as
//                sim/m1sys/tb_m1sys.sv logs them from the whole system (default
//                build/sim/m1sys/pcm_writes.txt), or tools/mpcm_stress.py makes them
//   +lat=N       the sample memory answers N clocks after the request (default 14)
//   +latrnd=1    ... after 2 to 49 clocks, different for every request
//   +clocks=N    stop after N clocks (default: 20,000 clocks after the last write)
//   +raw=FILE    write the original chips' sample pairs (chip 1 l r, chip 2 l r; 16 bits each)
`timescale 1ns/1ps
module tb_mpcm2;
  logic clk = 1'b0, rst_n = 1'b0;
  always #12.5 clk = ~clk;

  // ------------------------------------------------------------ the sample ROMs
  // build/image/vr.img has mpr-14873.32 at 1800000 and mpr-14876.4 at 1A00000, 2 MB each
  logic [7:0] rom [0:'h400000-1];

  // ------------------------------------------------------------ the stimulus
  logic        cs1 = 1'b0, cs2 = 1'b0, we = 1'b0;
  logic [1:0]  addr = 2'd0;
  logic [7:0]  wdata = 8'd0;
  logic [1:0]  bank1 = 2'd0, bank2 = 2'd0;
  longint      cyc = 0, last_clk = 0, stop_at = 0;
  int          fd_log, fd_raw = 0;
  longint      ev_clk;
  int          ev_chip, ev_addr, ev_data, ev_b1, ev_b2;
  bit          ev_valid = 1'b0, log_done = 1'b0;
  longint      n_writes = 0;

  task automatic next_event;
    int n;
    n = $fscanf(fd_log, "%d %d %d %x %d %d\n", ev_clk, ev_chip, ev_addr, ev_data, ev_b1, ev_b2);
    ev_valid = (n == 6);
    if (!ev_valid) log_done = 1'b1;
  endtask

  // the inputs of clock edge `cyc` are set on the falling edge before it
  always @(negedge clk) if (rst_n) begin
    cs1 <= 1'b0; cs2 <= 1'b0; we <= 1'b0;
    while (ev_valid && ev_clk < cyc) next_event();
    if (ev_valid && ev_clk == cyc) begin
      cs1 <= (ev_chip == 1); cs2 <= (ev_chip == 2); we <= 1'b1;
      addr <= ev_addr[1:0]; wdata <= ev_data[7:0];
      bank1 <= ev_b1[1:0]; bank2 <= ev_b2[1:0];
      n_writes <= n_writes + 1;
      last_clk <= cyc;
      next_event();
    end
  end

  // ------------------------------------------------------------ the sample memory, one port
  // A request is answered after its latency with the line of eight bytes; the latency is a
  // function of the port's request count, so two sides that ask alike are answered alike.
  int lat = 14;
  bit latrnd = 1'b0;
  function automatic int latency(input int n);
    int unsigned h;
    if (!latrnd) return lat;
    h = n * 32'd2654435761;
    return 2 + int'((h >> 16) % 48);
  endfunction

  // ------------------------------------------------------------ the original
  wire        o_ce [2], o_req [2], o_ack [2], o_stb [2], o_mreq [2];
  wire [4:0]  o_slot [2];
  wire [21:0] o_addr [2];
  wire [7:0]  o_dat [2];
  wire [21:3] o_maddr [2];
  wire signed [15:0] o_l [2], o_r [2], o_fl [2], o_fr [2];
  // ------------------------------------------------------------ the pair
  wire        n_ce [2], n_req [2], n_ack [2], n_stb [2], n_mreq [2];
  wire [4:0]  n_slot [2];
  wire [21:0] n_addr [2];
  wire [7:0]  n_dat [2];
  wire [21:3] n_maddr [2];
  wire signed [15:0] n_l [2], n_r [2], n_fl [2], n_fr [2];
  wire        n_overlap;

  logic        o_mack [2], n_mack [2];
  logic [63:0] o_mdat [2], n_mdat [2];

  for (genvar k = 0; k < 2; k++) begin : side
    wire       cs = k == 0 ? cs1 : cs2;
    wire [1:0] bank = k == 0 ? bank1 : bank2;
    m2_multipcm u_pcm (
      .clk(clk), .ce(o_ce[k]), .rst(!rst_n),
      .cs(cs), .we(we), .addr(addr), .wdata(wdata), .rdata(),
      .rom_req(o_req[k]), .rom_slot(o_slot[k]), .rom_addr(o_addr[k]),
      .rom_data(o_dat[k]), .rom_ack(o_ack[k]),
      .bank_sel(bank), .sample_stb(o_stb[k]), .out_l(o_l[k]), .out_r(o_r[k])
    );
    m2_pcm_fetch #(.BYPASS(1'b0)) u_ofetch (
      .clk(clk), .rst_n(rst_n),
      .c_req(o_req[k]), .c_slot(o_slot[k]), .c_addr(o_addr[k]), .c_ack(o_ack[k]), .c_data(o_dat[k]),
      .m_req(o_mreq[k]), .m_addr(o_maddr[k]), .m_ack(o_mack[k]), .m_data(o_mdat[k]),
      .dbg_mean_lat(), .dbg_miss_1k()
    );
    m2_pcm_rate #(.BYPASS(1'b0), .CE_DEN(40), .OUT_DEN(40_000_000)) u_orate (
      .clk(clk), .rst_n(rst_n), .ce(o_ce[k]),
      .s_valid(o_stb[k]), .s_l(o_l[k]), .s_r(o_r[k]), .o_l(o_fl[k]), .o_r(o_fr[k]),
      .dbg_underruns(), .dbg_level()
    );
    m2_pcm_fetch #(.BYPASS(1'b0)) u_nfetch (
      .clk(clk), .rst_n(rst_n),
      .c_req(n_req[k]), .c_slot(n_slot[k]), .c_addr(n_addr[k]), .c_ack(n_ack[k]), .c_data(n_dat[k]),
      .m_req(n_mreq[k]), .m_addr(n_maddr[k]), .m_ack(n_mack[k]), .m_data(n_mdat[k]),
      .dbg_mean_lat(), .dbg_miss_1k()
    );
    m2_pcm_rate #(.BYPASS(1'b0), .CE_DEN(40), .OUT_DEN(40_000_000)) u_nrate (
      .clk(clk), .rst_n(rst_n), .ce(n_ce[k]),
      .s_valid(n_stb[k]), .s_l(n_l[k]), .s_r(n_r[k]), .o_l(n_fl[k]), .o_r(n_fr[k]),
      .dbg_underruns(), .dbg_level()
    );

    // the memory behind each fetch
    for (genvar s = 0; s < 2; s++) begin : mem
      wire        req = s == 0 ? o_mreq[k] : n_mreq[k];
      wire [21:3] ma  = s == 0 ? o_maddr[k] : n_maddr[k];
      logic        ack = 1'b0;
      logic [63:0] dat = 64'd0;
      int          cnt = 0, nreq = 0;
      bit          busy = 1'b0, drop = 1'b0;
      logic [21:0] base;
      always @(posedge clk) begin
        ack <= 1'b0;
        if (!rst_n) begin busy <= 1'b0; drop <= 1'b0; end
        else if (drop) begin if (!req) drop <= 1'b0; end
        else if (!busy) begin
          if (req) begin busy <= 1'b1; cnt <= latency(nreq); nreq <= nreq + 1; end
        end
        else if (cnt > 1) cnt <= cnt - 1;
        else begin
          // as rtl/m1/m1_sys.sv maps it: 2 MB a chip, the line's first byte in the low bits
          base = {k[0], ma[20:3], 3'b000};
          for (int i = 0; i < 8; i++) dat[8*i +: 8] <= rom[base + i];
          ack <= 1'b1; busy <= 1'b0; drop <= 1'b1;
        end
      end
      if (s == 0) begin : o
        assign o_mack[k] = ack;
        assign o_mdat[k] = dat;
      end else begin : n
        assign n_mack[k] = ack;
        assign n_mdat[k] = dat;
      end
    end
  end

  m1_mpcm_pair u_pair (
    .clk(clk), .rst(!rst_n),
    .ce1(n_ce[0]), .cs1(cs1), .we1(we), .addr1(addr), .wdata1(wdata), .rdata1(),
    .rom_req1(n_req[0]), .rom_slot1(n_slot[0]), .rom_addr1(n_addr[0]),
    .rom_data1(n_dat[0]), .rom_ack1(n_ack[0]),
    .bank_sel1(bank1), .sample_stb1(n_stb[0]), .out_l1(n_l[0]), .out_r1(n_r[0]),
    .ce2(n_ce[1]), .cs2(cs2), .we2(we), .addr2(addr), .wdata2(wdata), .rdata2(),
    .rom_req2(n_req[1]), .rom_slot2(n_slot[1]), .rom_addr2(n_addr[1]),
    .rom_data2(n_dat[1]), .rom_ack2(n_ack[1]),
    .bank_sel2(bank2), .sample_stb2(n_stb[1]), .out_l2(n_l[1]), .out_r2(n_r[1]),
    .dbg_overlap(n_overlap)
  );

  // ------------------------------------------------------------ the comparison
  longint pairs [2], pair_diff [2], nonzero [2], port_diff [2], rate_diff [2], mem_diff [2];
  longint rom_reads [2], act_sum [2], keyons [2];
  int     act_max [2], peak [2], shown = 0;
  function automatic int active(input int k);
    int n;
    n = 0;
    for (int i = 0; i < 28; i++)
      n += k == 0 ? int'(side[0].u_pcm.s_active[i]) : int'(side[1].u_pcm.s_active[i]);
    return n;
  endfunction
  function automatic int mag(input logic signed [15:0] v);
    return v < 0 ? -int'(v) : int'(v);
  endfunction

  always @(posedge clk) if (rst_n) begin
    cyc <= cyc + 1;
    for (int k = 0; k < 2; k++) begin
      bit bad;
      bad = o_req[k] !== n_req[k] || o_stb[k] !== n_stb[k] || o_l[k] !== n_l[k] || o_r[k] !== n_r[k]
            || (o_req[k] && (o_addr[k] !== n_addr[k] || o_slot[k] !== n_slot[k]));
      if (bad) begin
        port_diff[k]++;
        if (shown < 20) begin
          shown++;
          $display("clock %0d chip %0d: original req %b addr %06x slot %0d stb %b out %0d %0d / pair req %b addr %06x slot %0d stb %b out %0d %0d",
                   cyc, k + 1, o_req[k], o_addr[k], o_slot[k], o_stb[k], o_l[k], o_r[k],
                   n_req[k], n_addr[k], n_slot[k], n_stb[k], n_l[k], n_r[k]);
        end
      end
      if (o_fl[k] !== n_fl[k] || o_fr[k] !== n_fr[k]) rate_diff[k]++;
      if (o_mreq[k] !== n_mreq[k] || (o_mreq[k] && o_maddr[k] !== n_maddr[k])) mem_diff[k]++;
      if (o_req[k] && o_ack[k]) rom_reads[k]++;
      if (o_stb[k]) begin
        int a;
        pairs[k]++;
        // the sample values at the strobe: the pair's are those of its own strobe, which the
        // line above has already required to be in the same clock
        if (!n_stb[k] || o_l[k] !== n_l[k] || o_r[k] !== n_r[k]) pair_diff[k]++;
        if (o_l[k] != 0 || o_r[k] != 0) nonzero[k]++;
        if (mag(o_l[k]) > peak[k]) peak[k] = mag(o_l[k]);
        if (mag(o_r[k]) > peak[k]) peak[k] = mag(o_r[k]);
        a = active(k);
        act_sum[k] += a;
        if (a > act_max[k]) act_max[k] = a;
      end
      else if (n_stb[k]) pair_diff[k]++;
    end
    if (cs1 && we && addr == 2'd0 && side[0].u_pcm.cur_reg == 3'd4 && wdata[7]) keyons[0]++;
    if (cs2 && we && addr == 2'd0 && side[1].u_pcm.cur_reg == 3'd4 && wdata[7]) keyons[1]++;
    if (fd_raw != 0 && o_stb[0])
      $fwrite(fd_raw, "%c%c%c%c%c%c%c%c", o_l[0][7:0], o_l[0][15:8], o_r[0][7:0], o_r[0][15:8],
              o_l[1][7:0], o_l[1][15:8], o_r[1][7:0], o_r[1][15:8]);

    if ((stop_at != 0 && cyc >= stop_at) || (stop_at == 0 && log_done && cyc >= last_clk + 20000)) begin
      longint bad_total;
      $display("%0d clocks (%0.2f s), %0d clocks with a register write", cyc, real'(cyc) / 40.0e6, n_writes);
      bad_total = 0;
      for (int k = 0; k < 2; k++) begin
        $display("chip %0d: %0d sample pairs compared, %0d differ; %0d clocks with a port difference, %0d memory request, %0d rate output",
                 k + 1, pairs[k], pair_diff[k], port_diff[k], mem_diff[k], rate_diff[k]);
        $display("        %0d pairs not zero, peak %0d, %0d key-on clocks, voices active per sample: mean %0.1f, most %0d; %0d ROM bytes read",
                 nonzero[k], peak[k], keyons[k], pairs[k] != 0 ? real'(act_sum[k]) / real'(pairs[k]) : 0.0,
                 act_max[k], rom_reads[k]);
        bad_total += pair_diff[k] + port_diff[k] + mem_diff[k] + rate_diff[k];
      end
      if (n_overlap) $display("FAIL the pair saw ce1 in the clock after ce2");
      if (bad_total == 0 && !n_overlap && pairs[0] != 0 && pairs[1] != 0) $display("PASS");
      else $display("FAIL");
      if (fd_raw != 0) $fclose(fd_raw);
      $finish;
    end
  end

  initial begin
    int fd, n;
    string name;
    for (int k = 0; k < 2; k++) begin
      pairs[k] = 0; pair_diff[k] = 0; nonzero[k] = 0; port_diff[k] = 0; rate_diff[k] = 0;
      mem_diff[k] = 0; rom_reads[k] = 0; act_sum[k] = 0; keyons[k] = 0; act_max[k] = 0; peak[k] = 0;
    end
    void'($value$plusargs("lat=%d", lat));
    void'($value$plusargs("latrnd=%d", latrnd));
    void'($value$plusargs("clocks=%d", stop_at));
    if ($value$plusargs("raw=%s", name)) fd_raw = $fopen(name, "wb");
    name = "build/sim/m1sys/pcm_writes.txt";
    void'($value$plusargs("log=%s", name));
    fd_log = $fopen(name, "r");
    if (fd_log == 0) begin
      $display("FAIL no write log %s", name);
      $finish;
    end
    next_event();
    fd = $fopen("build/image/vr.img", "rb");
    if (fd == 0) begin
      $display("FAIL no build/image/vr.img (tools/make_image.py)");
      $finish;
    end
    void'($fseek(fd, 'h1800000, 0));
    n = $fread(rom, fd);
    $fclose(fd);
    if (n != 'h400000) begin
      $display("FAIL build/image/vr.img: %0d bytes of sample ROM read", n);
      $finish;
    end
    repeat (8) @(negedge clk);
    rst_n = 1'b1;
  end
endmodule
