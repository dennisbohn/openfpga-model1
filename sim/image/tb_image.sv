// The image's two forms through m1_image into a memory full of junk: loading, filling, and what must stay.
// A (+plain=FILE, 44 MB) and B (+packed=FILE) one after the other, as with "Load Game": plain, packed, plain, packed.
// With the copy of the polygon ROM into PSRAM 0 (psram_copy) beside the filling, on one memory port with the priorities
// of rtl/m1/m1_pocket.sv: loading, the copy's reads, filling. The copy must be the image's last 16 MB.
`timescale 1ns/1ps
module tb_image;
  reg clk = 0; always #5 clk = ~clk;
  reg reset_n = 0, ready = 1, wr = 0;
  reg [31:0] addr = 0, wd = 0;
  wire ld_valid, clr_job, clr_ff, low_done, clr_done;
  wire [25:2] ld_addr, clr_addr; wire [31:0] ld_data;
  reg slot = 0;                                            // the memory takes a job every few clocks
  reg [7:0] lf = 8'h5A;
  always @(posedge clk) begin lf <= {lf[6:0], lf[7]^lf[5]^lf[4]^lf[3]}; slot <= lf[1:0] != 0; end
  wire cp_job, cp_done, cp_req; wire [25:2] cp_addr; wire [21:0] cp_pa; wire [6:0] cp_len; wire [31:0] cp_wd;
  wire ld_take = ld_valid && slot, cp_take = cp_job && !ld_valid && slot, clr_take = clr_job && !ld_valid && !cp_job && slot;
  // the memory's read words come some clocks later, one a clock
  reg [25:2] rq [$]; reg rv = 0; reg [31:0] rd; int lat = 0;
  always @(posedge clk) begin
    rv <= 0;
    if (cp_take) for (int i = 0; i < 8; i++) rq.push_back({cp_addr[25:5], 3'(i)});
    if (rq.size() == 0) lat <= 0; else if (lat < 5) lat <= lat + 1; else begin rv <= 1; rd <= mem[rq.pop_front()]; end
  end
  // the PSRAM: takes a burst when it is idle, a word every second clock
  reg [31:0] ps [0:(1<<22)-1]; reg pbusy = 0, pt = 0; reg [21:0] pa; reg [6:0] pn; int psw = 0;
  always @(posedge clk) begin
    pt <= pbusy && !pt && pn != 0;
    if (!pbusy) begin if (cp_req) begin pbusy <= 1; pa <= cp_pa; pn <= cp_len; end end
    else if (pt) begin ps[pa] <= cp_wd; pa <= pa + 1; pn <= pn - 1; psw <= psw + 1; end
    else if (pn == 0) pbusy <= 0;
  end
  psram_copy cp (.clk, .run(reset_n && ready && !ld_valid && low_done), .done(cp_done), .job_valid(cp_job), .job_ready(slot && !ld_valid),
      .job_addr(cp_addr), .rd_mine(rv), .rd_data(rd), .req_valid(cp_req), .req_ready(!pbusy), .req_addr(cp_pa), .req_len(cp_len),
      .wd_take(pt), .wdata(cp_wd));
  m1_image dut (.clk, .reset_n, .ready, .bridge_wr(wr), .bridge_addr(addr), .bridge_wr_data(wd), .ld_valid, .ld_addr, .ld_data,
      .ld_take(slot), .clr_job, .clr_addr, .clr_ff, .clr_take, .low_done, .clr_done);
  reg [31:0] mem [0:(1<<24)-1];
  reg [31:0] ref_ [0:(1<<24)-1];
  int fills = 0, lost = 0, late = 0, errors = 0;
  bit low_seen;
  always @(posedge clk) begin
    if (ld_take) mem[ld_addr] <= ld_data;
    if (clr_take) begin mem[clr_addr] <= {32{clr_ff}}; fills <= fills + 1; if (low_done && clr_addr < 24'hB00000) late <= late + 1; end
    if (wr && ld_valid && !ld_take) lost <= lost + 1;
  end
  task automatic put(input [31:0] a, input [31:0] d);
    addr <= a; repeat (3) @(posedge clk); wd <= d; wr <= 1; @(posedge clk); wr <= 0; repeat (3) @(posedge clk);
  endtask
  function automatic [31:0] tag(input [31:0] a, input int n); return 32'hC0DE0000 ^ (a * 7) ^ n; endfunction
  function automatic [31:0] sw(input [31:0] v); return {v[7:0], v[15:8], v[23:16], v[31:24]}; endfunction
  reg [7:0] buf_ [0:65535];
  int n_game = 0;
  // a game as the Pocket loads it: some files of their own before the image, some after
  task automatic game(input string file, input bit isref);
    int fd, n; logic [31:0] a, t0;
    n_game++;
    for (int i = 0; i < (1<<24); i++) if (i < 24'hFF0000) mem[i] = 32'hBAD00000 + i + n_game;     // junk
    reset_n <= 0; repeat (10) @(posedge clk);
    for (a = 0; a < 65536; a += 4) put(32'h10400000 + a, tag(a, 1));                              // the .sav
    for (a = 0; a < 128; a += 4) put(32'h11405000 + a, tag(a, 2));                                // the .eep
    fd = $fopen(file, "rb"); if (fd == 0) begin $display("FAIL: no %s", file); $finish; end
    a = 32'h14000000;
    while (1) begin
      n = $fread(buf_, fd); if (n <= 0) break;
      for (int i = 0; i < n; i += 4) put(a + i, {buf_[i], buf_[i+1], buf_[i+2], buf_[i+3]});
      a += n;
    end
    $fclose(fd);
    for (a = 0; a < 256; a += 4) put(32'h11406000 + a, tag(a, 3));
    for (a = 0; a < 1024; a += 4) put(32'h11407000 + a, tag(a, 4));
    for (a = 0; a < 4096; a += 4) put(32'h13FC0000 + a, tag(a, 5));                               // the description
    repeat (20) @(posedge clk);
    fills = 0; psw = 0; t0 = $time; reset_n <= 1; repeat (3) @(posedge clk);
    while (!clr_done || !cp_done) @(posedge clk);
    repeat (5) @(posedge clk);
    // what must be there: the image's window as the plain file gives it; the files of their own; zeros behind
    n = 0;
    for (int i = 0; i < 24'hFF0000; i++) begin
      logic [31:0] want; a = i * 4;
      if (a >= 32'h400000 && a < 32'h410000) want = sw(tag(a - 32'h400000, 1));
      else if (a >= 32'h1405000 && a < 32'h1405080) want = sw(tag(a - 32'h1405000, 2));
      else if (a >= 32'h1406000 && a < 32'h1406100) want = sw(tag(a - 32'h1406000, 3));
      else if (a >= 32'h1407000 && a < 32'h1407400) want = sw(tag(a - 32'h1407000, 4));
      else if (a >= 32'h1405000 && a < 32'h1408000) want = 32'hBAD00000 + i + n_game;              // (nobody's: untouched)
      else if (a >= 32'h2C00000) want = 0;
      else want = isref ? mem[i] : ref_[i];
      if (mem[i] !== want) begin n++; if (n <= 4) $display("  DIFFERENT at %h: %h, expected %h", a, mem[i], want); end
      if (isref) ref_[i] = mem[i];
    end
    for (a = 0; a < 4096; a += 4) if (mem[24'hFF0000 + a/4] !== sw(tag(a, 5))) n++;
    for (int i = 0; i < (1<<22); i++) if (ps[i] !== ref_[24'h700000 + i]) n++;                     // the copy
    if (psw != (1<<22)) begin $display("  the copy wrote %0d words", psw); n++; end
    errors += n;
    $display("%s: %0d words filled in %0d clocks, %0d differences, %0d lost, %0d late", file, fills, ($time - t0) / 10, n, lost, late);
  endtask
  initial begin
    string p, q;
    void'($value$plusargs("plain=%s", p)); void'($value$plusargs("packed=%s", q));
    game(p, 1); game(q, 0); game(p, 0); game(q, 0);
    if (errors == 0 && lost == 0 && late == 0) $display("PASS"); else $display("FAIL");
    $finish;
  end
endmodule
