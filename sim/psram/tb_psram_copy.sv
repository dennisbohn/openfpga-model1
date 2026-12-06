// SPDX-License-Identifier: GPL-3.0-or-later
//
// tb_psram_copy: rtl/psram/psram_copy.sv copying 16 MB from a model of the SDRAM's job port
// (line reads of 8 words, a few clocks of latency, now and then not ready) into one PSRAM chip
// (psram_burst, psram_board with psram_model), from power-up of the PSRAM on. Afterwards every
// word of the chip is compared with the source; the time from run to done is printed.
//   +blocks=<n>  stop the check after n blocks (default: all 65,536)
`timescale 1ns/1ps

module tb_psram_copy;
    localparam real TCLK = 13.468;
    logic clk = 1'b0;
    always #(TCLK / 2.0) clk = !clk;
    logic [63:0] cyc = 0;
    always @(posedge clk) cyc <= cyc + 1;

    function automatic logic [31:0] src(input logic [25:2] a);
        logic [31:0] x;
        x = {8'h5A, a} ^ 32'h1234_5678;
        x = x ^ (x << 13);
        x = x ^ (x >> 17);
        x = x ^ (x << 5);
        return x;
    endfunction

    // ------------------------------------------------------------------ the SDRAM's job port
    logic        job_valid, job_ready = 1'b0;
    logic [25:2] job_addr;
    logic        rd_valid = 1'b0;
    logic [31:0] rd_data = 32'd0;
    logic [25:2] q [$];                     // words still to come back
    int          lat = 0;
    always @(posedge clk) begin
        rd_valid <= 1'b0;
        if (job_valid && job_ready)
            for (int i = 0; i < 8; i++) q.push_back({job_addr[25:5], 3'(i)});
        if (q.size() != 0) begin
            if (lat < 5) lat <= lat + 1;
            else begin rd_valid <= 1'b1; rd_data <= src(q.pop_front()); end
        end else lat <= 0;
        job_ready <= q.size() < 8 && $urandom_range(3) != 0;
    end

    // ------------------------------------------------------------------ copy, controller, chip
    logic        run = 1'b0;
    wire         done, req_valid, req_ready, wd_take, rd_v;
    wire  [15:0] blocks;
    wire  [21:0] req_addr;
    wire   [6:0] req_len;
    wire  [31:0] wdata, ctl_rd, sum_src, sum_back;
    wire         cp_write;
    psram_copy cp (
        .clk(clk), .run(run), .done(done), .blocks(blocks),
        .job_valid(job_valid), .job_ready(job_ready), .job_addr(job_addr), .rd_mine(rd_valid), .rd_data(rd_data),
        .req_valid(req_valid), .req_ready(req_ready), .req_addr(req_addr), .req_len(req_len),
        .wd_take(wd_take), .wdata(wdata), .req_write(cp_write), .ps_rvalid(rd_v), .ps_rdata(ctl_rd),
        .sum_src(sum_src), .sum_back(sum_back));

    wire         ck_en, dq_oe, adv_n, cre, ce0_n, ce1_n, oe_n, we_n, ub_n, lb_n, init_done;
    wire [21:16] a;
    wire  [15:0] dq_out, dq_h, dq_l;
    psram_burst ctl (
        .clk(clk), .rst(1'b0), .park(1'b0), .init_done(init_done), .parked(), .cap(3'd1), .wr_adj(2'd0),
        .req_valid(req_valid), .req_ready(req_ready), .req_write(cp_write), .req_addr(req_addr), .req_len(req_len),
        .wd_take(wd_take), .wdata(wdata), .rd_valid(rd_v), .rd_data(ctl_rd),
        .ck_en(ck_en), .cram_a(a), .cram_dq_out(dq_out), .cram_dq_oe(dq_oe), .cram_dq_h(dq_h), .cram_dq_l(dq_l),
        .cram_adv_n(adv_n), .cram_cre(cre), .cram_ce0_n(ce0_n), .cram_ce1_n(ce1_n), .cram_oe_n(oe_n),
        .cram_we_n(we_n), .cram_ub_n(ub_n), .cram_lb_n(lb_n));
    psram_board #(.ID(0)) b (.clk(clk), .ck_en(ck_en), .a(a), .dq_out(dq_out), .dq_oe(dq_oe),
        .adv_n(adv_n), .cre(cre), .ce0_n(ce0_n), .ce1_n(ce1_n), .oe_n(oe_n), .we_n(we_n),
        .ub_n(ub_n), .lb_n(lb_n), .dq_h(dq_h), .dq_l(dq_l));

    initial begin
        logic [63:0] c0, c1;
        int nb, bad;
        nb = 65536;
        if ($value$plusargs("blocks=%d", nb)) ;
        repeat (10) @(posedge clk);
        run = 1'b1;
        c0 = cyc;
        wait (init_done);
        c1 = cyc;
        $display("PSRAM configured after %0d clocks; copying", c1 - c0);
        wait (done || (nb < 65536 && int'(blocks) == nb));
        $display("copy: %0d blocks in %0d clocks (%0.1f ms) from run, %0d clocks (%0.2f clocks a word) after the PSRAM was ready",
                 done ? 65536 : int'(blocks), cyc - c0, real'(cyc - c0) * TCLK / 1.0e6, cyc - c1,
                 real'(cyc - c1) / (64.0 * (done ? 65536.0 : real'(blocks))));
        repeat (200) @(posedge clk);
        bad = 0;
        begin
            logic [31:0] want_sum;
            want_sum = 32'd0;
            for (int w = 0; w < (done ? 65536 : nb) * 64; w++) want_sum += src(24'h700000 + 24'(w));
            $display("sums: from the SDRAM %h, read back %h, want %h: %s", sum_src, sum_back, want_sum,
                     (done && sum_src == want_sum && sum_back == want_sum) ? "SUMS OK" : "SUMS WRONG");
        end
        for (int w = 0; w < (done ? 65536 : nb) * 64; w++) begin
            logic [31:0] got;
            got = {b.chip.mem[{w[21], w[20:0], 1'b1}], b.chip.mem[{w[21], w[20:0], 1'b0}]};
            if (got != src(24'h700000 + 24'(w))) begin
                if (bad < 10) $display("word %h: %h, want %h", w, got, src(24'h700000 + 24'(w)));
                bad++;
            end
        end
        $display("RESULT: %0d words checked, %0d wrong, %0d model errors: %s", (done ? 65536 : nb) * 64, bad,
                 b.chip.n_err, (bad == 0 && b.chip.n_err == 0) ? "PASS" : "FAIL");
        $finish;
    end
endmodule
