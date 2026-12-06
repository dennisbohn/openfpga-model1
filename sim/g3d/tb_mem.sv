// The SDRAM as the 3D blocks see it, for their testbenches: one job port of the shape that
// docs/stage4.md fixes (m_valid/m_ready, m_write, m_line, m_addr[25:2], m_wdata; m_rvalid,
// m_rdata), 16 M words of storage, jobs executed in the order they are taken (a read sees
// every write taken before it), read data returned in order. A line write (m_write and m_line:
// the edge walk's span blocks) takes its 8 words from m_ldata, one every second clock (m_ltake,
// as rtl/psram/psram_burst.sv does); no other job is taken meanwhile.
//
// Two timings, chosen with plusargs:
//   +mode=0  (default) a pipelined memory: a job is taken whenever m_ready is high, which is
//            the case in +rdy percent of the clocks (default 100, random otherwise); a read
//            answers +lat clocks after it was taken plus a random 0..+latr; the words of a
//            line come one every +gap clocks (1 or 2).
//   +mode=1  a memory that does one job at a time, as tools/hw3d_model.py counts the SDRAM:
//            a single read or a write keeps it busy +single / +wr clocks (default 6), a line
//            read +line clocks (default 22, its words one every +gap clocks at the end).
// Counts of jobs and busy clocks are kept for the reports.
`timescale 1ns/1ps
module tb_mem (
  input  logic        clk,
  input  logic        m_valid,
  output logic        m_ready,
  input  logic        m_write,
  input  logic        m_line,
  input  logic [25:2] m_addr,
  input  logic [31:0] m_wdata,
  input  logic [31:0] m_ldata,
  output logic        m_ltake,
  output logic        m_rvalid,
  output logic [31:0] m_rdata
);
  logic [31:0] mem [0:16777215];

  int mode = 0, rdy = 100, lat = 4, latr = 0, gap = 1, c_single = 6, c_line = 22, c_wr = 6;
  initial begin
    void'($value$plusargs("mode=%d", mode));
    void'($value$plusargs("rdy=%d", rdy));
    void'($value$plusargs("lat=%d", lat));
    void'($value$plusargs("latr=%d", latr));
    void'($value$plusargs("gap=%d", gap));
    void'($value$plusargs("single=%d", c_single));
    void'($value$plusargs("line=%d", c_line));
    void'($value$plusargs("wr=%d", c_wr));
    if (gap < 1) gap = 1;
  end

  longint now = 0, last_due = 0;
  longint n_single = 0, n_line = 0, n_write = 0, n_busy = 0;
  int busy = 0;
  longint      q_due[$];
  logic [31:0] q_dat[$];

  // whether the next clock takes a job
  logic rdy_rnd = 1'b1;
  always_ff @(posedge clk) rdy_rnd <= ($urandom_range(99) < rdy);
  int          lw_left = 0, lw_gap = 0;                 // a line write: its words to come
  logic [25:2] lw_addr;
  assign m_ready = lw_left == 0 && ((mode == 1) ? (busy == 0) : rdy_rnd);

  always_ff @(posedge clk) begin
    longint due;
    now <= now + 1;
    if (busy > 0) begin
      busy <= busy - 1;
      n_busy <= n_busy + 1;
    end
    m_ltake <= 1'b0;
    if (m_ltake) begin                                  // the word on m_ldata is taken
      mem[lw_addr] = m_ldata;
      lw_addr <= lw_addr + 24'd1;
      lw_left <= lw_left - 1;
    end else if (lw_left > 0) begin
      if (lw_gap > 0) lw_gap <= lw_gap - 1; else m_ltake <= 1'b1;
    end
    if (m_valid && m_ready) begin
      if (m_write && m_line) begin
        lw_left <= 8; lw_gap <= 1; lw_addr <= {m_addr[25:5], 3'b000};
        n_write <= n_write + 1;
        if (mode == 1) busy <= c_line - 1;
      end else if (m_write) begin
        mem[m_addr] = m_wdata;
        n_write <= n_write + 1;
        if (mode == 1) busy <= c_wr - 1;
      end else if (!m_line) begin
        n_single <= n_single + 1;
        if (mode == 1) begin
          due = now + c_single;
          busy <= c_single - 1;
        end else due = now + lat + $urandom_range(latr);
        if (due <= last_due) due = last_due + 1;
        q_due.push_back(due);
        q_dat.push_back(mem[m_addr]);
        last_due = due;
      end else begin
        n_line <= n_line + 1;
        if (mode == 1) begin
          due = now + c_line - 7 * gap;
          busy <= c_line - 1;
        end else due = now + lat + $urandom_range(latr);
        if (due <= last_due) due = last_due + 1;
        for (int k = 0; k < 8; k++) begin
          q_due.push_back(due + k * gap);
          q_dat.push_back(mem[{m_addr[25:5], k[2:0]}]);
        end
        last_due = due + 7 * gap;
      end
    end
    m_rvalid <= 1'b0;
    if (q_due.size() > 0 && q_due[0] <= now) begin
      m_rvalid <= 1'b1;
      m_rdata  <= q_dat[0];
      void'(q_due.pop_front());
      void'(q_dat.pop_front());
    end
  end

  function automatic int pending();
    return q_due.size();
  endfunction
endmodule
