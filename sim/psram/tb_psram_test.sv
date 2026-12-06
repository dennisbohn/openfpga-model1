// SPDX-License-Identifier: GPL-3.0-or-later
//
// tb_psram_test: the PSRAM test build's top (rtl/psram/psram_test.sv) with two chip models on
// boards of different timing, a model of the PLL's dynamic phase steps (one step moves that
// chip's clock by 1/8 of a VCO period, 168 ps), and the screen written to PPM files. Short
// passes (256 words a sweep cell, 4096 a long pass, both split over the two dies) and a short
// power-up wait keep it fast. It checks that the sweep fills the maps, that the choice lands in
// the middle of a passing window, that the long test then passes, and it presses buttons.
//   +tck0=<ns> +tck1=<ns>   chip clock delay of each board at phase step 0 (defaults 4.0, 7.0)
`timescale 1ns/1ps

module tb_psram_test;
    localparam real TCLK = 13.468, STEP = 1.0e3 / 742.5 / 8.0;
    logic clk = 1'b0, clk_vid = 1'b0;
    always #(TCLK / 2.0) clk = !clk;
    always #(TCLK * 5.0 / 2.0) clk_vid = !clk_vid;

    logic        reset_n = 1'b0;
    logic [31:0] keys = 32'd0;
    wire  [4:0]  cntsel;
    wire         updn, phase_en;
    logic        phase_done = 1'b1;

    wire         c0_ck, c1_ck;
    wire [21:16] c0_a, c1_a;
    wire  [15:0] c0_dqo, c1_dqo, c0_h, c0_l, c1_h, c1_l;
    wire         c0_oe, c1_oe;
    wire         c0_adv, c0_cre, c0_ce0, c0_ce1, c0_oen, c0_we, c0_ub, c0_lb;
    wire         c1_adv, c1_cre, c1_ce0, c1_ce1, c1_oen, c1_we, c1_ub, c1_lb;
    wire  [23:0] rgb;
    wire         de, hs, vs;

    psram_test #(.SHORT_LOG2(8), .LONG_LOG2(12), .INIT_US(2), .WAKE_US(1), .PARK_CLKS(3000),
                 .CELL_CLKS(1 << 16)) dut (
        .clk(clk), .reset_n(reset_n), .pll_locked(1'b1), .cont1_key(keys),
        .pll_cntsel(cntsel), .pll_updn(updn), .pll_phase_en(phase_en), .pll_phase_done(phase_done),
        .cr0_ck_en(c0_ck), .cr0_a(c0_a), .cr0_dq_out(c0_dqo), .cr0_dq_oe(c0_oe), .cr0_dq_h(c0_h), .cr0_dq_l(c0_l),
        .cr0_adv_n(c0_adv), .cr0_cre(c0_cre), .cr0_ce0_n(c0_ce0), .cr0_ce1_n(c0_ce1), .cr0_oe_n(c0_oen),
        .cr0_we_n(c0_we), .cr0_ub_n(c0_ub), .cr0_lb_n(c0_lb),
        .cr1_ck_en(c1_ck), .cr1_a(c1_a), .cr1_dq_out(c1_dqo), .cr1_dq_oe(c1_oe), .cr1_dq_h(c1_h), .cr1_dq_l(c1_l),
        .cr1_adv_n(c1_adv), .cr1_cre(c1_cre), .cr1_ce0_n(c1_ce0), .cr1_ce1_n(c1_ce1), .cr1_oe_n(c1_oen),
        .cr1_we_n(c1_we), .cr1_ub_n(c1_ub), .cr1_lb_n(c1_lb),
        .clk_vid(clk_vid), .video_rgb(rgb), .video_de(de), .video_hs(hs), .video_vs(vs),
        .audio_mclk(), .audio_lrck(), .audio_dac());

    psram_board #(.ID(0)) b0 (.clk(clk), .ck_en(c0_ck), .a(c0_a), .dq_out(c0_dqo), .dq_oe(c0_oe),
        .adv_n(c0_adv), .cre(c0_cre), .ce0_n(c0_ce0), .ce1_n(c0_ce1), .oe_n(c0_oen), .we_n(c0_we),
        .ub_n(c0_ub), .lb_n(c0_lb), .dq_h(c0_h), .dq_l(c0_l));
    psram_board #(.ID(1)) b1 (.clk(clk), .ck_en(c1_ck), .a(c1_a), .dq_out(c1_dqo), .dq_oe(c1_oe),
        .adv_n(c1_adv), .cre(c1_cre), .ce0_n(c1_ce0), .ce1_n(c1_ce1), .oe_n(c1_oen), .we_n(c1_we),
        .ub_n(c1_ub), .lb_n(c1_lb), .dq_h(c1_h), .dq_l(c1_l));

    // ------------------------------------------------------------------ the PLL's phase steps
    real tck0 = 4.0, tck1 = 7.0;
    int  steps0 = 0, steps1 = 0;
    function automatic real wrap(input real t);
        real r;
        r = t;
        while (r >= TCLK) r = r - TCLK;
        while (r < 0.0) r = r + TCLK;
        return r;
    endfunction
    logic pe_d = 1'b0;
    always @(posedge clk) begin
        pe_d <= phase_en;
        if (phase_en && !pe_d) begin
            automatic logic [4:0] c = cntsel;
            automatic bit up = updn;
            fork begin
                repeat (3) @(posedge clk);
                phase_done = 1'b0;
                repeat (5) @(posedge clk);
                if (c == 5'd1) begin steps0 += up ? 1 : -1; b0.T_CK = wrap(tck0 + steps0 * STEP); end
                else if (c == 5'd2) begin steps1 += up ? 1 : -1; b1.T_CK = wrap(tck1 + steps1 * STEP); end
                else $display("ERROR: phase step on counter %0d", c);
                phase_done = 1'b1;
            end join_none
        end
    end

    // ------------------------------------------------------------------ the screen
    logic [23:0] frame [0:383][0:495];
    int fx = 0, fy = -1;
    bit line_had_de = 0;
    always @(posedge clk_vid) begin
        if (vs) begin fy = -1; line_had_de = 0; end
        if (hs) begin if (line_had_de) fy++; else if (fy < 0) fy = 0; fx = 0; line_had_de = 0; end
        if (de) begin
            if (fy >= 0 && fy < 384 && fx < 496) frame[fy][fx] = rgb;
            fx++; line_had_de = 1;
        end
    end
    task automatic save_frame(input string name);
        int f;
        f = $fopen(name, "wb");
        $fwrite(f, "P6\n496 384\n255\n");
        for (int y = 0; y < 384; y++)
            for (int x = 0; x < 496; x++)
                $fwrite(f, "%c%c%c", frame[y][x][23:16], frame[y][x][15:8], frame[y][x][7:0]);
        $fclose(f);
        $display("wrote %s", name);
    endtask
    task automatic wait_frames(input int n);
        repeat (n) begin @(posedge vs); end
        @(posedge vs);
    endtask

    task automatic press(input int bit_no);
        keys[bit_no] = 1'b1;
        repeat (20) @(posedge clk);
        keys[bit_no] = 1'b0;
        repeat (20) @(posedge clk);
    endtask

    task automatic print_map(input int k);
        string s;
        $display("sweep map of chip %0d (rows capture 0..4, columns phase step 0..79; # passed, . failed):", k);
        for (int c = 0; c < 5; c++) begin
            s = "";
            for (int p = 0; p < 80; p++) s = {s, dut.map_b[{k[0], 3'(c), 7'(p)}] ? "#" : "."};
            $display("  cap %0d %s", c, s);
        end
    endtask

    int e0, e1;
    initial begin
        if ($value$plusargs("tck0=%f", tck0)) ;
        if ($value$plusargs("tck1=%f", tck1)) ;
        b0.T_CK = tck0; b1.T_CK = tck1;
        $display("boards: chip clock %0.2f / %0.2f ns after clk at phase step 0, pins 5.0 ns, inputs 1.5 ns", tck0, tck1);
        repeat (20) @(posedge clk);
        reset_n = 1'b1;
        wait (dut.sq == dut.Q_LONG);
        print_map(0);
        print_map(1);
        $display("choice: chip 0 step %0d cap %0d window %0d steps (clock %0.2f ns), chip 1 step %0d cap %0d window %0d steps (clock %0.2f ns)",
                 dut.ph0, dut.cap0, dut.win0, b0.T_CK, dut.ph1, dut.cap1, dut.win1, b1.T_CK);
        e0 = b0.chip.n_err; e1 = b1.chip.n_err;
        $display("model errors during the sweep (bad phases on purpose): %0d / %0d", e0, e1);
        wait (dut.pass0 >= 3 && dut.pass1 >= 3);
        $display("long test: chip 0 %0d passes %0d errors, chip 1 %0d passes %0d errors, model errors since %0d / %0d",
                 dut.pass0, dut.err0, dut.pass1, dut.err1, b0.chip.n_err - e0, b1.chip.n_err - e1);
        wait_frames(1);
        save_frame("build/psram/sim/screen_long.ppm");

        // B: park in the middle of the traffic
        press(5);
        wait (dut.c0_parked && dut.c1_parked);
        $display("B: both parked, BCR %h %h / %h %h", b0.chip.bcr[0], b0.chip.bcr[1], b1.chip.bcr[0], b1.chip.bcr[1]);
        wait (!dut.park_btn && dut.c0_init && dut.c1_init);
        begin
            int p0, p1;
            p0 = dut.pass0; p1 = dut.pass1;
            wait (dut.pass0 >= p0 + 2 && dut.pass1 >= p1 + 2);
        end
        $display("after park: chip 0 %0d passes %0d errors, chip 1 %0d passes %0d errors, parks %0d",
                 dut.pass0, dut.err0, dut.pass1, dut.err1, dut.parks);

        // select chip 1, one step right, capture down: a change, the test starts again
        press(14); press(3); press(1);
        repeat (2000) @(posedge clk);
        $display("buttons: chip 1 now step %0d cap %0d (manual %0d), counters %0d/%0d", dut.ph1, dut.cap1, dut.manual, dut.pass1, dut.err1);
        wait (dut.pass1 >= 1);
        $display("after the change: chip 1 %0d passes %0d errors", dut.pass1, dut.err1);
        wait_frames(1);
        save_frame("build/psram/sim/screen_manual.ppm");
        $display("RESULT: long test errors %0d / %0d, model errors after the sweep %0d / %0d",
                 dut.err0, dut.err1, b0.chip.n_err - e0, b1.chip.n_err - e1);
        $finish;
    end
    initial begin
        #(2.0e9);
        $display("time limit: sq %0d", dut.sq);
        $finish;
    end
endmodule
