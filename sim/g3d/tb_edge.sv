// Testbench of g3d_edge (stage C): the order stream and the quad records of
// sim/g3d/gen_g3d.py's memory image, its group table; afterwards every row's span list is
// followed through the row table and the block links (a block: the link, then seven span words; after the
// first block, chunks of eight blocks with consecutive numbers - checked too) and compared word for word with
// expect_spans.hex (tools/hw3d_model.py's EdgeWalker on the same quads; for the MAME frames
// that is spans.txt of tools/hw3d_dump.py).
//   +dir=<test directory>  +pic=0|1 (default 1)  and the memory timing of tb_mem
`timescale 1ns/1ps
module tb_edge;
  localparam int H = 384;
  logic clk = 1'b0, rst = 1'b1;
  always #5 clk = ~clk;

  logic [85:0] grp [0:63];
  logic [67:0] seg [0:1023];
  logic [5:0]  gt_addr;
  logic [85:0] gt_data;
  logic [9:0]  st_addr;
  logic [67:0] st_data;
  always_ff @(posedge clk) begin
    gt_data <= grp[gt_addr];
    st_data <= seg[st_addr];
  end

  logic        m_valid, m_ready, m_write, m_line, m_rvalid;
  logic [25:2] m_addr;
  logic [31:0] m_wdata, m_rdata;
  logic        m_ltake;
  logic [31:0] m_ldata;
  tb_mem mem (.clk, .m_valid, .m_ready, .m_write, .m_line, .m_addr, .m_wdata, .m_ldata, .m_ltake, .m_rvalid, .m_rdata);

  logic        start = 1'b0, start_sort = 1'b0, pic = 1'b1, busy, done, done_sort, overflow;
  logic [6:0]  n_groups;
  logic [17:0] rt_data;
  g3d_sortedge #(.UCODE("rtl/g3d/g3d_sortedge_ucode.mem")) dut (.clk, .rst, .p0_free(1'b0), .start_sort, .start_edge(start),
      .pic, .n_groups, .busy, .done_sort, .done_edge(done), .overflow, .gt_addr, .gt_data, .st_addr, .st_data,
      .rt_addr(11'd0), .rt_data, .m_valid, .m_ready, .m_write, .m_line, .m_p0(), .m_ldata, .m_ltake, .m_addr, .m_wdata, .m_rvalid, .m_rdata);

  logic [31:0] expect_w [0:262143];
  string  dir;
  int     fd, p, bad = 0, compared = 0, ip, blocks = 0;
  logic [31:0] v;
  longint clocks, sort_clocks = 0;
  logic [23:0] base;

  // clocks the walker waits: for records, for the divider, for the emitter
  longint c_rec = 0, c_div = 0, c_emit = 0;
  always_ff @(posedge clk) if (busy && dut.stall) begin
    if (dut.x_spec == 6'd1) c_rec <= c_rec + 1;
    if (dut.x_spec == 6'd3 || dut.x_spec == 6'd12 || dut.x_spec == 6'd13 || dut.rd_div) c_div <= c_div + 1;
    if (dut.x_spec == 6'd4 || dut.x_spec == 6'd5) c_emit <= c_emit + 1;
  end

  // a profile: clocks per microword (the word executing), written with +prof=<file>
  longint prof [0:1023];
  logic [9:0] pcx = '0;
  string pfile;
  always_ff @(posedge clk) if (busy) begin
    prof[pcx] <= prof[pcx] + 1;
    if (!dut.stall) pcx <= dut.pc_f;
  end
  final if ($value$plusargs("prof=%s", pfile)) begin
    int f;
    f = $fopen(pfile, "w");
    for (int i = 0; i < 1024; i++) $fdisplay(f, "%0d %0d", i, prof[i]);
    $fclose(f);
  end

  initial begin
    for (int i = 0; i < 1024; i++) prof[i] = 0;
    if (!$value$plusargs("dir=%s", dir)) dir = "build/sim/g3d/c";
    if ($value$plusargs("pic=%d", p)) pic = p[0];
    fd = $fopen({dir, "/cfg.txt"}, "r");
    void'($fscanf(fd, "%h", v));
    n_groups = v[6:0];
    $fclose(fd);
    $readmemh({dir, "/mem.hex"}, mem.mem);
    $readmemh({dir, "/grp.hex"}, grp);
    $readmemh({dir, "/seg.hex"}, seg);
    $readmemh({dir, "/expect_spans.hex"}, expect_w);
    repeat (4) @(posedge clk);
    rst <= 1'b0;
    @(posedge clk);
    // +chain=1: the sort first, from the segment tables; the edge walk then reads the order
    // stream the sort wrote (the stream of the test files is wiped first)
    if ($value$plusargs("chain=%d", p) && p != 0) begin
      for (int i = 0; i < 32768; i++) mem.mem[24'(26'h2FA0000 >> 2) + 24'(i)] = '0;
      start_sort <= 1'b1;
      @(posedge clk);
      start_sort <= 1'b0;
      clocks = 1;
      while (!done_sort && clocks < 64'd30000000) begin
        @(posedge clk);
        clocks++;
      end
      sort_clocks = clocks;
      @(posedge clk);
    end
    start <= 1'b1;
    @(posedge clk);
    start <= 1'b0;
    clocks = 1;
    while (!done && clocks < 64'd30000000) begin
      @(posedge clk);
      clocks++;
    end
    if (!done) $display("FAIL no done after %0d clocks (microword %0d)", clocks, dut.pc_f);
    base = pic ? 24'(26'h1100000 >> 2) : 24'(26'h1000000 >> 2);
    ip = 0;
    for (int layer = 0; layer < 2; layer++)
      for (int row = 0; row < H; row++) begin
        logic [17:0] e;
        logic [14:0] blk;
        int n, k, got, rowbad;
        logic [31:0] w;
        e = dut.rowtab.m[(2 * pic + layer) * H + row];
        n = expect_w[ip];
        ip++;
        blk = 15'(layer * H + row);
        got = 0;
        k = 0;
        rowbad = 0;
        for (int guard = 0; guard < 9000; guard++) begin
          int lim;
          lim = (blk == e[17:3]) ? e[2:0] : 7;
          for (int i = 0; i < lim; i++) begin
            w = mem.mem[base + {6'd0, blk, 3'(i + 1)}];
            if (k < n) begin
              compared++;
              if (w !== expect_w[ip + k]) begin
                if (bad < 8) $display("  layer %0d row %0d word %0d: %08x, expected %08x", layer, row, k, w, expect_w[ip + k]);
                bad++;
                rowbad++;
              end
            end
            k++;
          end
          if (blk == e[17:3]) break;
          blocks++;
          begin
            logic [14:0] nb;
            nb = mem.mem[base + {6'd0, blk, 3'd0}][14:0];
            // the first block and a chunk's last go on in a new chunk (a multiple of eight from 768 on), the
            // others in the block after them
            if ((blk < 768 || blk[2:0] == 3'd7) ? (nb < 768 || nb[2:0] != 3'd0) : nb != blk + 15'd1) begin
              if (bad < 8) $display("  layer %0d row %0d: block %0d goes on in %0d", layer, row, blk, nb);
              bad++;
            end
            blk = nb;
          end
        end
        if (k != n) begin
          if (bad < 8) $display("  layer %0d row %0d: %0d words, expected %0d", layer, row, k, n);
          bad += (k > n) ? k - n : n - k;
        end
        ip += n;
      end
    $display("C %s: %0d groups, %0d span words compared, %0d differ, overflow %0d; %0d clocks (sort before it %0d; walker waits: records %0d, divider %0d, emitter %0d; %0d blocks linked; memory: %0d line reads, %0d writes)",
             dir, n_groups, compared, bad, overflow, clocks, sort_clocks, c_rec, c_div, c_emit, blocks, mem.n_line, mem.n_write);
    $finish;
  end
endmodule
