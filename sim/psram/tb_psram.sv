// SPDX-License-Identifier: GPL-3.0-or-later
//
// tb_psram: psram_burst against psram_model (one chip, two dies) with the board in between:
//   clk          74.25 MHz, the controller's clock (the clock at its registers)
//   +tout=<ns>   clk edge to the controller's pins at the chip (clock tree, IO register, pad,
//                board); default 5.0
//   +tck=<ns>    clk edge to the chip clock's rising edge at the chip (PLL phase, DDIO, pad,
//                board); default 9.0
//   +tin=<ns>    chip pin to the FPGA's input register (board, pad); default 1.5
//   +cap=<n>     the controller's read capture setting; default 1
// With the defaults the chip samples the pins 4 ns after they change (tSP 3, tHD 2 ns: inside)
// and a read halfword is valid at the FPGA from 4.0 to 12.5 ns after its data slot's clk edge,
// so only cap 1 (6.7 ns) samples it inside.
//
// Runs (tools/sim_psram.sh): the full run (default), or +capsweep (each capture setting with a
// fresh start and a short random test). +acfg_sync makes the model's dies take asynchronous
// register writes in synchronous mode too. +nreq=<n> random requests in the main random test.
// +wadj=<-1..1> sets the controller's write adjust; +wlat=<k> / +rlat=<k> make the model a chip
// whose first write / read data edge is k edges late. Debug: +mtrace=<n> (the model's first n
// array events), +rtrace=<n> (the first n read words), +btrace=<ns> (the bus for 150 ns).
//
// The full run: power-on start, timing of bursts and single words, a random test of bursts and
// single words against a reference of the whole chip (both dies, row ends, the top address,
// reads after writes), directed row-boundary accesses, park in the middle of traffic and
// release (data must survive), a restart from dies a "previous core" left synchronous with
// other latencies (code 6 and code 8), a restart from a die with variable latency and wrap and
// a die in deep power-down. Every read word is compared with the reference; the model counts
// every breach of the chip's rules.
`timescale 1ns/1ps

module tb_psram;
    import psram_pkg::*;

    localparam real TCLK = 13.468;
    real T_OUT = 5.0, T_CK = 9.0, T_IN = 1.5;
    int  CAP = 1;

    // ------------------------------------------------------------------ clocks
    logic clk = 1'b0;
    always #(TCLK / 2.0) clk = !clk;
    logic [63:0] cyc = 0;
    always @(posedge clk) cyc <= cyc + 1;

    // ------------------------------------------------------------------ controller
    logic        rst = 1'b1, park = 1'b0;
    logic [2:0]  cap = 3'd1;
    logic [1:0]  wadj = 2'd0;
    logic        req_valid = 1'b0, req_write = 1'b0;
    logic [21:0] req_addr = 22'd0;
    logic [6:0]  req_len = 7'd1;
    logic [31:0] wdata = 32'd0;
    wire         req_ready, wd_take, rd_valid, init_done, parked, ck_en;
    wire  [31:0] rd_data;
    wire [21:16] p_a;
    wire  [15:0] p_dq_out;
    wire         p_dq_oe, p_adv_n, p_cre, p_ce0_n, p_ce1_n, p_oe_n, p_we_n, p_ub_n, p_lb_n;
    logic [15:0] dq_h = 16'd0, dq_l = 16'd0;

    psram_burst dut (
        .clk(clk), .rst(rst), .park(park), .init_done(init_done), .parked(parked), .cap(cap), .wr_adj(wadj),
        .req_valid(req_valid), .req_ready(req_ready), .req_write(req_write), .req_addr(req_addr),
        .req_len(req_len), .wd_take(wd_take), .wdata(wdata), .rd_valid(rd_valid), .rd_data(rd_data),
        .ck_en(ck_en), .cram_a(p_a), .cram_dq_out(p_dq_out), .cram_dq_oe(p_dq_oe),
        .cram_dq_h(dq_h), .cram_dq_l(dq_l), .cram_adv_n(p_adv_n), .cram_cre(p_cre),
        .cram_ce0_n(p_ce0_n), .cram_ce1_n(p_ce1_n), .cram_oe_n(p_oe_n), .cram_we_n(p_we_n),
        .cram_ub_n(p_ub_n), .cram_lb_n(p_lb_n));

    // ------------------------------------------------------------------ board
    // the pins as the chip sees them, T_OUT after the clk edge (transport delay)
    localparam int PW = 6 + 16 + 1 + 8;
    wire  [PW-1:0] pins = {p_a, p_dq_out, p_dq_oe, p_adv_n, p_cre, p_ce0_n, p_ce1_n, p_oe_n, p_we_n, p_ub_n, p_lb_n};
    logic [PW-1:0] pc = {6'd0, 16'd0, 1'b0, 8'b1_0_1_1_1_1_1_1};
    // (Verilator evaluates the right side of "x <= #d y" after the delay, so the delays here
    // are forked processes that keep their own copy of the value: transport delays)
    task automatic to_chip(input logic [PW-1:0] v);
        fork begin #(T_OUT); pc = v; end join_none
    endtask
    always @(pins) to_chip(pins);
    wire [21:16] c_a = pc[30:25];
    wire  [15:0] c_dq = pc[24:9];
    wire         c_dq_en = pc[8], c_adv_n = pc[7], c_cre = pc[6], c_ce0_n = pc[5], c_ce1_n = pc[4];
    wire         c_oe_n = pc[3], c_we_n = pc[2], c_ub_n = pc[1], c_lb_n = pc[0];

    // the chip clock: the PLL's copy of clk gated by the DDIO register (ck_en taken at its
    // rising edge), arriving T_CK after the clk edge
    logic clk_ps = 1'b0, clk_ps_d = 1'b0, ck_h = 1'b0;
    bit cfg_done = 0;                       // the plusargs are read
    initial begin
        wait (cfg_done);
        #(TCLK / 2.0 + T_CK);
        forever begin clk_ps = 1'b1; #(TCLK / 2.0); clk_ps = 1'b0; #(TCLK / 2.0); end
    end
    always @(posedge clk_ps) ck_h <= ck_en;
    initial begin
        wait (cfg_done);
        #(TCLK / 2.0 + T_CK + 0.05);
        forever begin clk_ps_d = 1'b1; #(TCLK / 2.0); clk_ps_d = 1'b0; #(TCLK / 2.0); end
    end
    wire chip_clk = clk_ps_d & ck_h;

    wire [15:0] m_dq;
    wire        m_en, m_ok;
    psram_model #(.ID(0)) chip (
        .clk(chip_clk), .ce0_n(c_ce0_n), .ce1_n(c_ce1_n), .adv_n(c_adv_n), .cre(c_cre), .oe_n(c_oe_n),
        .we_n(c_we_n), .ub_n(c_ub_n), .lb_n(c_lb_n), .a(c_a), .dq_i(c_dq), .dq_i_en(c_dq_en),
        .dq_o(m_dq), .dq_o_en(m_en), .dq_o_ok(m_ok));

    // what the chip drives, as it reaches the FPGA's input registers T_IN later
    logic [17:0] fb = 18'd0;
    task automatic to_fpga(input logic [17:0] v);
        fork begin #(T_IN); fb = v; end join_none
    endtask
    always @(m_dq or m_en or m_ok) to_fpga({m_ok, m_en, m_dq});
    function automatic logic [15:0] sample();
        return (fb[17] && fb[16]) ? fb[15:0] : 16'($urandom);
    endfunction
    // DDIO input register: dq_h the pin at the rising edge, dq_l the one at the falling edge before
    logic [15:0] dq_lat = 16'd0;
    always @(negedge clk) dq_lat <= sample();
    real bt0 = -1.0;
    initial if ($value$plusargs("btrace=%f", bt0)) ;
    always @(clk) if (bt0 >= 0.0 && $realtime >= bt0 && $realtime < bt0 + 150.0)
        $display("[%0t] tb: clk=%0d fb ok=%0d en=%0d dq=%h  m: ok=%0d en=%0d dq=%h chip_oe_n=%0d ce0=%0d", $realtime, clk, fb[17], fb[16], fb[15:0], m_ok, m_en, m_dq, c_oe_n, c_ce0_n);
    always @(posedge clk) begin dq_h <= sample(); dq_l <= dq_lat; end

    // ------------------------------------------------------------------ reference and traffic
    logic [31:0] ref_mem [0:(1 << 22) - 1];
    logic [31:0] wq [$];                    // words of the writes, in order
    logic [31:0] rq [$];                    // words the reads must return, in order
    int n_acc = 0, n_rd_words = 0, n_bad = 0, n_bad_print = 0;
    int tr_rd = 0;
    initial if ($value$plusargs("rtrace=%d", tr_rd)) ;
    logic [63:0] acc_cyc [$];
    logic [63:0] last_rd_cyc = 0;

    always @(posedge clk) begin
        if (req_valid && req_ready) begin n_acc <= n_acc + 1; acc_cyc.push_back(cyc); end
        if (wd_take) begin
            if (wq.size() == 0) $fatal(1, "wd_take with no write data left");
            void'(wq.pop_front());
        end
        if (rd_valid) begin
            logic [31:0] e;
            if (rq.size() == 0) $fatal(1, "rd_valid with no read outstanding");
            e = rq.pop_front();
            n_rd_words <= n_rd_words + 1;
            last_rd_cyc <= cyc;
            if (tr_rd > 0) begin tr_rd--; $display("[%0t] tb: read %h expected %h", $realtime, rd_data, e); end
            if (rd_data !== e) begin
                n_bad <= n_bad + 1;
                if (n_bad_print < 20) begin
                    $display("[%0t ns] DATA ERROR: read %h, expected %h", $realtime, rd_data, e);
                    n_bad_print <= n_bad_print + 1;
                end
            end
        end
    end
    always @(negedge clk) wdata <= wq.size() != 0 ? wq[0] : 32'hBAD0BAD0;

    // one request: held from a falling edge until the controller takes it
    task automatic issue(input bit wr, input logic [21:0] addr, input int len);
        int n0;
        if (len < 1 || len > 64 || int'(addr[5:0]) + len > 64) $fatal(1, "bad request %h %0d", addr, len);
        for (int i = 0; i < len; i++) begin
            if (wr) begin
                logic [31:0] d;
                d = $urandom;
                ref_mem[addr + 22'(i)] = d;
                wq.push_back(d);
            end else rq.push_back(ref_mem[addr + 22'(i)]);
        end
        @(negedge clk);
        n0 = n_acc;
        req_valid = 1'b1; req_write = wr; req_addr = addr; req_len = 7'(len);
        while (n_acc == n0) @(negedge clk);
        req_valid = 1'b0;
    endtask

    task automatic drain();
        int k;
        k = 0;
        while ((rq.size() != 0 || wq.size() != 0 || !req_ready) && k < 100000) begin @(negedge clk); k++; end
        repeat (8) @(negedge clk);
        if (rq.size() != 0 || wq.size() != 0) $fatal(1, "traffic did not finish");
    endtask

    task automatic wait_init(input string what);
        logic [63:0] c0;
        c0 = cyc;
        while (!init_done) begin
            @(negedge clk);
            if (cyc - c0 > 64'd40000) $fatal(1, "%s: init_done did not come", what);
        end
        $display("%s: configured after %0d clocks (%0.1f us); dies: BCR %h %h, RCR %h %h", what, cyc - c0,
                 real'(cyc - c0) * TCLK / 1000.0, chip.bcr[0], chip.bcr[1], chip.rcr[0], chip.rcr[1]);
        if (chip.bcr[0] != 16'h6D1F || chip.bcr[1] != 16'h6D1F || chip.rcr[0] != 16'h0010 || chip.rcr[1] != 16'h0010)
            begin $display("ERROR: registers not as configured"); n_reg_bad++; end
    endtask
    int n_reg_bad = 0;

    // a random request: both dies, row ends, the first and last rows, single words and bursts,
    // now and then a read of what was just written
    logic [21:0] last_wa = 0;
    int          last_wl = 1;
    task automatic random_req();
        int r, len;
        bit wr;
        logic [21:0] addr;
        r = $urandom_range(99);
        addr[21] = 1'($urandom);
        case ($urandom_range(9))
        0:       addr[20:6] = 15'd0;
        1:       addr[20:6] = 15'h7FFF;
        default: addr[20:6] = 15'($urandom);
        endcase
        if (r < 15) begin len = 1; addr[5:0] = $urandom_range(1) ? 6'd63 : 6'd0; end
        else if (r < 45) begin len = 1; addr[5:0] = 6'($urandom); end
        else if (r < 60) begin len = 64; addr[5:0] = 6'd0; end
        else if (r < 70) begin addr[5:0] = 6'($urandom); len = 64 - int'(addr[5:0]); end
        else begin addr[5:0] = 6'($urandom); len = 1 + $urandom_range(63); if (int'(addr[5:0]) + len > 64) len = 64 - int'(addr[5:0]); end
        wr = 1'($urandom);
        if (!wr && $urandom_range(4) == 0) begin addr = last_wa; len = last_wl; end
        if (wr) begin last_wa = addr; last_wl = len; end
        issue(wr, addr, len);
    endtask

    task automatic random_test(input string what, input int n);
        int b0, w0, e0;
        b0 = n_bad; w0 = n_rd_words; e0 = chip.n_err;
        for (int i = 0; i < n; i++) random_req();
        drain();
        $display("%s: %0d requests, %0d words read and checked, %0d wrong, %0d model errors", what, n,
                 n_rd_words - w0, n_bad - b0, chip.n_err - e0);
    endtask

    // clocks from one accepted request to the next, over a run of equal requests
    task automatic timing_run(input string what, input bit wr, input int len, input int count, input logic [21:0] base);
        int a0;
        logic [63:0] c0, c1;
        drain();
        a0 = acc_cyc.size();
        for (int i = 0; i < count; i++) issue(wr, base + 22'(i * 64), len);
        drain();
        c0 = acc_cyc[a0]; c1 = acc_cyc[a0 + count - 1];
        $display("timing %-24s: %0d requests, %0.2f clocks each (%0.2f clocks per word)", what, count,
                 real'(c1 - c0) / real'(count - 1), real'(c1 - c0) / real'(count - 1) / real'(len));
    endtask

    // a single read on an idle controller: clocks from taking it to the word
    task automatic latency_run(input logic [21:0] addr);
        logic [63:0] c0;
        int a0;
        drain();
        a0 = acc_cyc.size();
        issue(0, addr, 1);
        drain();
        c0 = acc_cyc[a0];
        $display("timing single read latency       : %0d clocks from the clock it is taken to rd_valid", last_rd_cyc - c0);
    endtask

    // ------------------------------------------------------------------ the runs
    int nreq = 20000;
    bit capsweep = 0;

    initial begin
        if ($value$plusargs("tout=%f", T_OUT)) ;
        if ($value$plusargs("tck=%f", T_CK)) ;
        if ($value$plusargs("tin=%f", T_IN)) ;
        if ($value$plusargs("cap=%d", CAP)) ;
        if ($value$plusargs("nreq=%d", nreq)) ;
        begin int w; if ($value$plusargs("wadj=%d", w)) wadj = 2'(w); end
        capsweep = $test$plusargs("capsweep");
        cap = 3'(CAP);
        cfg_done = 1;
        $display("board: pins at the chip %0.2f ns, chip clock %0.2f ns after the clk edge, inputs %0.2f ns; cap %0d%s",
                 T_OUT, T_CK, T_IN, CAP, $test$plusargs("acfg_sync") ? "; dies take asynchronous register writes in synchronous mode" : "");
        for (int w = 0; w < (1 << 22); w++)
            ref_mem[w] = {init_hw(w >> 21, {21'(w), 1'b1}), init_hw(w >> 21, {21'(w), 1'b0})};
        repeat (4) @(negedge clk);
        rst = 1'b0;

        if (capsweep) begin
            int b0, e0;
            for (int c = 0; c < 8; c++) begin
                cap = 3'(c);
                rst = 1'b1; repeat (2) @(negedge clk); rst = 1'b0;
                wait_init($sformatf("cap %0d", c));
                b0 = n_bad; e0 = chip.n_err;
                random_test($sformatf("cap %0d", c), 1500);
                $display("CAPSWEEP cap %0d: %s (%0d wrong words, %0d model errors)", c,
                         (n_bad == b0 && chip.n_err == e0) ? "pass" : "FAIL", n_bad - b0, chip.n_err - e0);
            end
        end else begin
            wait_init("power-on (dies asynchronous)");

            // timing
            timing_run("write 64 words", 1, 64, 16, 22'h000000);
            timing_run("read 64 words", 0, 64, 16, 22'h000000);
            timing_run("write 1 word", 1, 1, 32, 22'h200000);
            timing_run("read 1 word", 0, 1, 32, 22'h200000);
            timing_run("write 8 words", 1, 8, 32, 22'h001000);
            timing_run("read 8 words", 0, 8, 32, 22'h001000);
            latency_run(22'h000040);

            random_test("random (power-on start)", nreq);

            // row boundaries on both dies: last word of a row, a row-end burst, top and bottom
            for (int d = 0; d < 2; d++) begin
                logic [21:0] b;
                b = {1'(d), 21'd0};
                issue(1, b | 22'h1FFFC0, 64); issue(0, b | 22'h1FFFC0, 64);       // top row
                issue(1, b | 22'h1FFFFF, 1);  issue(0, b | 22'h1FFFFF, 1);        // top word
                issue(1, b | 22'h00003F, 1);  issue(0, b | 22'h00003F, 1);        // end of row 0
                issue(1, b | 22'h000040, 1);  issue(0, b | 22'h000040, 1);        // start of row 1
                issue(1, b | 22'h00007C, 4);  issue(0, b | 22'h00007C, 4);        // last 4 of row 1
                issue(0, b | 22'h00003F, 1);  issue(0, b | 22'h000000, 64);
            end
            drain();
            $display("row boundaries: done, %0d wrong words so far, %0d model errors so far", n_bad, chip.n_err);

            // park in the middle of traffic
            begin
                int e0, a0;
                fork
                    begin for (int i = 0; i < 60; i++) random_req(); end
                    begin
                        repeat (300) @(negedge clk);
                        park = 1'b1;
                        a0 = n_acc;
                        while (!parked) @(negedge clk);
                        e0 = chip.n_edges;
                        repeat (400) @(negedge clk);
                        $display("park: parked; BCR %h %h (want 9D1F), %0d chip clock edges and %0d requests taken in 400 clocks of park",
                                 chip.bcr[0], chip.bcr[1], chip.n_edges - e0, n_acc - a0);
                        if (chip.bcr[0] != 16'h9D1F || chip.bcr[1] != 16'h9D1F || chip.n_edges != e0 || n_acc != a0) n_reg_bad++;
                        park = 1'b0;
                        wait_init("after park");
                    end
                join
                drain();
                random_test("random (after park, data kept)", nreq / 10);
            end

            // a previous core left both dies synchronous: code 6 and code 8
            rst = 1'b1;
            repeat (2) @(negedge clk);
            chip.bcr[0] = 16'h751F; chip.bcr[1] = 16'h451F;
            rst = 1'b0;
            wait_init("previous core: synchronous, codes 6 and 8");
            random_test("random (after that start)", nreq / 10);

            // variable latency with wrap on die 0, deep power-down on die 1
            rst = 1'b1;
            repeat (2) @(negedge clk);
            chip.bcr[0] = 16'h1D11; chip.rcr[1] = 16'h0000; chip.dpd[1] = 1;
            rst = 1'b0;
            wait_init("previous core: variable latency and wrap, deep power-down");
            $display("        (dies woken from deep power-down: %0d)", chip.n_wake);
            random_test("random (after that start)", nreq / 10);
        end

        drain();
        $display("model: %0d clock edges, %0d read bursts, %0d write bursts, %0d halfwords written, %0d driven by reads,",
                 chip.n_edges, chip.n_rd_bursts, chip.n_wr_bursts, chip.n_wr_hw, chip.n_rd_hw);
        $display("       %0d register writes synchronous, %0d asynchronous, %0d asynchronous ones ignored in synchronous mode,",
                 chip.n_sreg, chip.n_areg, chip.n_areg_ignored);
        $display("       %0d accesses of the top halfword 3FFFFF, %0d reads that reached a row end, %0d clock edges seen by an asynchronous die with CE# high",
                 chip.n_top, chip.n_rowend_rd, chip.n_clk_async_hi);
        $display("RESULT: %0d requests, %0d words read and checked, %0d wrong, %0d model errors, %0d register checks failed: %s",
                 n_acc, n_rd_words, n_bad, chip.n_err, n_reg_bad,
                 (n_bad == 0 && chip.n_err == 0 && n_reg_bad == 0) ? "PASS" : "FAIL");
        $finish;
    end

    initial begin
        #(4.0e9);
        $fatal(1, "time limit");
    end
endmodule
