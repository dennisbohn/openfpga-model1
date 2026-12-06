// Testbench of the sort (stage B) of g3d_sortedge: the records of sim/g3d/gen_g3d.py's memory image, its
// segment and group tables; the order stream the block writes is compared word for word with
// expect_order.txt (the order of tools/hw3d_model.py's sort_group).
//   +dir=<test directory>  and the memory timing of tb_mem (+mode, +lat, +latr, +gap, +rdy)
`timescale 1ns/1ps
module tb_sort;
  logic clk = 1'b0, rst = 1'b1;
  always #5 clk = ~clk;

  logic [67:0] seg [0:1023];
  logic [85:0] grp [0:63];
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

  logic       start = 1'b0, busy, done, done_edge, overflow;
  logic [6:0] n_groups;
  logic [17:0] rt_data;
  g3d_sortedge #(.UCODE("rtl/g3d/g3d_sortedge_ucode.mem")) dut (.clk, .rst, .p0_free(1'b0), .start_sort(start),
      .start_edge(1'b0), .pic(1'b0), .n_groups, .busy, .done_sort(done), .done_edge, .overflow,
      .gt_addr, .gt_data, .st_addr, .st_data, .rt_addr(11'd0), .rt_data,
      .m_valid, .m_ready, .m_write, .m_line, .m_p0(), .m_ldata, .m_ltake, .m_addr, .m_wdata, .m_rvalid, .m_rdata);

  localparam logic [23:0] ORDER_W = 24'(26'h2FA0000 >> 2);
  string  dir;
  int     fd, n_expect, bad, first_bad;
  logic [31:0] expect_w [0:65535];
  logic [31:0] v;
  longint clocks;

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
    if (!$value$plusargs("dir=%s", dir)) dir = "build/sim/g3d/b";
    fd = $fopen({dir, "/cfg.txt"}, "r");
    void'($fscanf(fd, "%h", v)); n_groups = v[6:0];
    void'($fscanf(fd, "%h", v)); n_expect = v;
    $fclose(fd);
    $readmemh({dir, "/mem.hex"}, mem.mem);
    $readmemh({dir, "/seg.hex"}, seg);
    $readmemh({dir, "/grp.hex"}, grp);
    $readmemh({dir, "/expect_order.txt"}, expect_w);
    repeat (4) @(posedge clk);
    rst <= 1'b0;
    @(posedge clk);
    start <= 1'b1;
    @(posedge clk);
    start <= 1'b0;
    clocks = 1;
    while (!done && clocks < 64'd50000000) begin
      @(posedge clk);
      clocks++;
    end
    if (!done) $display("FAIL no done after %0d clocks", clocks);
    bad = 0;
    first_bad = -1;
    for (int i = 0; i < n_expect; i++)
      if (mem.mem[ORDER_W + 24'(i)] !== expect_w[i]) begin
        if (bad < 5) $display("  order word %0d: %08x, expected %08x", i, mem.mem[ORDER_W + 24'(i)], expect_w[i]);
        bad++;
      end
    $display("B %s: %0d groups, %0d order words compared, %0d differ; %0d clocks (memory: %0d single reads, %0d line reads, %0d writes)",
             dir, n_groups, n_expect, bad, clocks, mem.n_single, mem.n_line, mem.n_write);
    $finish;
  end
endmodule
