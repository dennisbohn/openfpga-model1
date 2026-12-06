// SPDX-License-Identifier: GPL-3.0-or-later
//
// psram_test: the PSRAM test build for the Pocket (core_top.v with PSRAM_TEST defined, built by
// tools/build_psramtest.sh). Both PSRAM chips, each with its own psram_burst and psram_tester,
// and a screen that tells what they do. No memory image, no Model 1.
//
// WHAT IT DOES
// 1. Sweep: for each of the 80 phase steps of the chip clocks (one PLL output per chip, moved
//    in steps of 168 ps, a whole 13.47 ns period) and each read capture setting 0..4, both
//    controllers are restarted (wake, power-up wait, configuration) and run a short pass
//    (64K words: 32K on each die, five phases of burst/single/random-length writes and reads).
//    A cell passes when no word was read wrong. 400 cells, about 8 s.
// 2. Choice, per chip: of all capture settings the one with the longest run of passing phase
//    steps (counted around the circle), the phase in the middle of that run.
// 3. Long test with that setting, forever: passes over the whole chip (4M words, both dies, all
//    five phases, about one second a pass), the pattern changing every pass. Errors and passes
//    are counted per chip, the first wrong word is kept.
// Buttons (during the long test): left/right move the selected chip's phase by one step,
// up/down change its capture setting, select picks the other chip (">" marks it), A restarts
// the long test, B parks both chips for half a second in the middle of the traffic (the data
// must survive it), start runs the sweep again, the shoulder buttons L/R move the write data of
// both chips one slot earlier/later (psram_burst's wr_adj, -1..+1, for chips whose first write
// edge is not the datasheet's) and run the sweep again. Every change restarts the long test and
// clears its counters. While the APF holds reset_n low the chips are parked.
//
// SCREEN (496 x 384, text 16 x 16 dots a character, see tools/psram_screen.py for the layout),
// made on the video clock alone, so it appears even if nothing else runs: under everything dim
// colour bars and a white block moving along the bottom; VIDEO FRAME counts the frames; RST
// shows reset_n from the APF (HIGH once the core runs), PLL the lock of the PSRAM clock PLL,
// CLK74 a counter on clk_74a (it changes four times a second while clk_74a runs). Then per chip: state (SWEEP, MOVING, INIT, TESTING, PASS, FAIL, PARKED), errors and passes of the
// long test (hex), the phase step (0..79 from the build's phase) and the PLL phase it means
// (ns), the capture setting, the width of the passing window that was chosen (steps), the first
// wrong word (chip word address, wanted, got); then the sweep maps: per chip five rows (capture
// 0..4, top to bottom) of 80 cells (phase step 0..79, left to right): green passed, red failed,
// grey not yet tested, yellow under test, white the setting in use.
`default_nettype none

module psram_test #(
    parameter int PH0_STEPS  = 59,      // the PLL's phase of chip clock 0 and 1 in the build, in
    parameter int PH1_STEPS  = 59,      // 1/8 VCO steps (must match core/src/fpga/core/pll_cram.v)
    parameter int SHORT_LOG2 = 16,      // words of a sweep cell's pass
    parameter int LONG_LOG2  = 22,      // words of a long pass (the whole chip)
    parameter int INIT_US    = 150,     // controller timing (shortened in simulation)
    parameter int WAKE_US    = 12,
    parameter int PARK_CLKS  = 1 << 25, // B: half a second
    parameter int CELL_CLKS  = 1 << 23, // a sweep cell that takes longer failed
    parameter int SWEEP_CAPS = 5
) (
    input  wire         clk,            // clk_74a
    input  wire         reset_n,
    input  wire         pll_locked,
    input  wire  [31:0] cont1_key,

    output wire  [4:0]  pll_cntsel,
    output wire         pll_updn,
    output wire         pll_phase_en,
    input  wire         pll_phase_done,

    output wire         cr0_ck_en,
    output wire [21:16] cr0_a,
    output wire  [15:0] cr0_dq_out,
    output wire         cr0_dq_oe,
    input  wire  [15:0] cr0_dq_h,
    input  wire  [15:0] cr0_dq_l,
    output wire         cr0_adv_n, cr0_cre, cr0_ce0_n, cr0_ce1_n, cr0_oe_n, cr0_we_n, cr0_ub_n, cr0_lb_n,

    output wire         cr1_ck_en,
    output wire [21:16] cr1_a,
    output wire  [15:0] cr1_dq_out,
    output wire         cr1_dq_oe,
    input  wire  [15:0] cr1_dq_h,
    input  wire  [15:0] cr1_dq_l,
    output wire         cr1_adv_n, cr1_cre, cr1_ce0_n, cr1_ce1_n, cr1_oe_n, cr1_we_n, cr1_ub_n, cr1_lb_n,

    input  wire         clk_vid,        // 14.85 MHz
    output reg   [23:0] video_rgb = 24'd0,
    output reg          video_de = 1'b0,
    output reg          video_hs = 1'b0,
    output reg          video_vs = 1'b0,

    output wire         audio_mclk,
    output wire         audio_lrck,
    output wire         audio_dac
);
    // ------------------------------------------------------------------ inputs
    reg  [2:0]  rn_s = 3'd0, lk_s = 3'd0;
    reg  [15:0] key_s = 16'd0, key_d = 16'd0;
    always @(posedge clk) begin
        rn_s  <= {rn_s[1:0], reset_n};
        lk_s  <= {lk_s[1:0], pll_locked};
        key_s <= cont1_key[15:0];
        key_d <= key_s;
    end
    wire [15:0] hit = key_s & ~key_d;
    wire k_up = hit[0], k_down = hit[1], k_left = hit[2], k_right = hit[3], k_a = hit[4], k_b = hit[5];
    wire k_l = hit[8], k_r = hit[9], k_select = hit[14], k_start = hit[15];

    // ------------------------------------------------------------------ the chips
    reg         c_rst = 1'b1;
    reg         park_btn = 1'b0;
    wire        c_park = park_btn || !rn_s[2];
    reg  [2:0]  cap0 = 3'd2, cap1 = 3'd2;
    reg  [1:0]  wadj = 2'd0;                // write latency adjust of both chips: -1, 0, +1

    wire        c0_init, c0_parked, c0_ready, c0_take, c0_rv;
    wire [31:0] c0_rd;
    wire        t0_valid, t0_write, t0_busy, t0_done, t0_bad;
    wire [21:0] t0_addr, t0_bad_addr;
    wire [6:0]  t0_len;
    wire [31:0] t0_wdata, t0_errors, t0_bad_want, t0_bad_got;
    wire        c1_init, c1_parked, c1_ready, c1_take, c1_rv;
    wire [31:0] c1_rd;
    wire        t1_valid, t1_write, t1_busy, t1_done, t1_bad;
    wire [21:0] t1_addr, t1_bad_addr;
    wire [6:0]  t1_len;
    wire [31:0] t1_wdata, t1_errors, t1_bad_want, t1_bad_got;
    reg         t_start = 1'b0, t_long = 1'b0;
    reg  [31:0] seed0 = 32'h1234_5678, seed1 = 32'h8765_4321;
    reg         st0 = 1'b0, st1 = 1'b0;     // a tester's own restart in the long test

    psram_burst #(.INIT_US(INIT_US), .WAKE_US(WAKE_US)) u_c0 (
        .clk(clk), .rst(c_rst), .park(c_park), .init_done(c0_init), .parked(c0_parked), .cap(cap0), .wr_adj(wadj),
        .req_valid(t0_valid), .req_ready(c0_ready), .req_write(t0_write), .req_addr(t0_addr), .req_len(t0_len),
        .wd_take(c0_take), .wdata(t0_wdata), .rd_valid(c0_rv), .rd_data(c0_rd),
        .ck_en(cr0_ck_en), .cram_a(cr0_a), .cram_dq_out(cr0_dq_out), .cram_dq_oe(cr0_dq_oe),
        .cram_dq_h(cr0_dq_h), .cram_dq_l(cr0_dq_l), .cram_adv_n(cr0_adv_n), .cram_cre(cr0_cre),
        .cram_ce0_n(cr0_ce0_n), .cram_ce1_n(cr0_ce1_n), .cram_oe_n(cr0_oe_n), .cram_we_n(cr0_we_n),
        .cram_ub_n(cr0_ub_n), .cram_lb_n(cr0_lb_n));
    psram_tester #(.SHORT_LOG2(SHORT_LOG2), .LONG_LOG2(LONG_LOG2)) u_t0 (
        .clk(clk), .start(t_start || st0), .long(t_long), .seed(seed0), .busy(t0_busy), .done(t0_done),
        .errors(t0_errors), .bad_seen(t0_bad), .bad_addr(t0_bad_addr), .bad_want(t0_bad_want), .bad_got(t0_bad_got),
        .phase(), .req_valid(t0_valid), .req_ready(c0_ready), .req_write(t0_write), .req_addr(t0_addr),
        .req_len(t0_len), .wd_take(c0_take), .wdata(t0_wdata), .rd_valid(c0_rv), .rd_data(c0_rd));

    psram_burst #(.INIT_US(INIT_US), .WAKE_US(WAKE_US)) u_c1 (
        .clk(clk), .rst(c_rst), .park(c_park), .init_done(c1_init), .parked(c1_parked), .cap(cap1), .wr_adj(wadj),
        .req_valid(t1_valid), .req_ready(c1_ready), .req_write(t1_write), .req_addr(t1_addr), .req_len(t1_len),
        .wd_take(c1_take), .wdata(t1_wdata), .rd_valid(c1_rv), .rd_data(c1_rd),
        .ck_en(cr1_ck_en), .cram_a(cr1_a), .cram_dq_out(cr1_dq_out), .cram_dq_oe(cr1_dq_oe),
        .cram_dq_h(cr1_dq_h), .cram_dq_l(cr1_dq_l), .cram_adv_n(cr1_adv_n), .cram_cre(cr1_cre),
        .cram_ce0_n(cr1_ce0_n), .cram_ce1_n(cr1_ce1_n), .cram_oe_n(cr1_oe_n), .cram_we_n(cr1_we_n),
        .cram_ub_n(cr1_ub_n), .cram_lb_n(cr1_lb_n));
    psram_tester #(.SHORT_LOG2(SHORT_LOG2), .LONG_LOG2(LONG_LOG2)) u_t1 (
        .clk(clk), .start(t_start || st1), .long(t_long), .seed(seed1), .busy(t1_busy), .done(t1_done),
        .errors(t1_errors), .bad_seen(t1_bad), .bad_addr(t1_bad_addr), .bad_want(t1_bad_want), .bad_got(t1_bad_got),
        .phase(), .req_valid(t1_valid), .req_ready(c1_ready), .req_write(t1_write), .req_addr(t1_addr),
        .req_len(t1_len), .wd_take(c1_take), .wdata(t1_wdata), .rd_valid(c1_rv), .rd_data(c1_rd));

    // ------------------------------------------------------------------ phase steps
    reg         dps_step = 1'b0, dps_later = 1'b0;
    reg  [4:0]  dps_cnt = 5'd1;
    wire        dps_busy;
    psram_dps u_dps (
        .clk(clk), .step(dps_step), .counter(dps_cnt), .later(dps_later), .busy(dps_busy),
        .cntsel(pll_cntsel), .updn(pll_updn), .phase_en(pll_phase_en), .phase_done(pll_phase_done));

    reg  [6:0]  ph0 = 7'd0, ph1 = 7'd0;     // phase step of each chip clock from the build's phase
    reg  [6:0]  tg0 = 7'd0, tg1 = 7'd0;     // where it is to go
    wire [6:0]  fw0 = tg0 >= ph0 ? tg0 - ph0 : tg0 + 7'd80 - ph0;     // steps forward to the target
    wire [6:0]  fw1 = tg1 >= ph1 ? tg1 - ph1 : tg1 + 7'd80 - ph1;
    function automatic [6:0] inc80(input [6:0] v); inc80 = v == 7'd79 ? 7'd0 : v + 7'd1; endfunction
    function automatic [6:0] dec80(input [6:0] v); dec80 = v == 7'd0 ? 7'd79 : v - 7'd1; endfunction

    // ------------------------------------------------------------------ sweep map
    // map_a for the screen ({tested, passed}), map_b for the choice (passed)
    (* ramstyle = "M10K" *) reg [1:0] map_a [0:2047];
    (* ramstyle = "M10K" *) reg       map_b [0:2047];
    reg         mw = 1'b0;
    reg  [10:0] mw_a = 11'd0;
    reg  [1:0]  mw_d = 2'd0;
    always @(posedge clk) if (mw) begin map_a[mw_a] <= mw_d; map_b[mw_a] <= mw_d[0]; end

    // ------------------------------------------------------------------ sequencer
    localparam [3:0] Q_WAIT = 4'd0, Q_CLEAR = 4'd1, Q_CELL_RST = 4'd2, Q_CELL_RUN = 4'd3, Q_STEP = 4'd4,
                     Q_SELECT = 4'd5, Q_MOVE = 4'd6, Q_LONG_RST = 4'd7, Q_LONG = 4'd8;
    reg  [3:0]  sq = Q_WAIT;
    reg  [26:0] tmr = 27'd0;
    reg  [2:0]  sc = 3'd0;                  // capture setting under test
    reg  [6:0]  col = 7'd0;                 // columns swept
    reg  [11:0] cells_bcd = 12'd0;          // cells done, three BCD digits
    reg         cd0 = 1'b0, cd1 = 1'b0;     // the cell's pass is done, per chip
    reg         sweeping = 1'b0, manual = 1'b0, sel = 1'b0;
    reg  [6:0]  win0 = 7'd0, win1 = 7'd0;   // passing window chosen (steps)
    reg  [2:0]  bc0 = 3'd2, bc1 = 3'd2;     // its capture setting
    reg  [6:0]  be0 = 7'd0, be1 = 7'd0;     // its last step
    reg  [31:0] err0 = 32'd0, err1 = 32'd0, pass0 = 32'd0, pass1 = 32'd0;
    reg         kept0 = 1'b0, kept1 = 1'b0;
    reg  [21:0] ba0 = 22'd0, ba1 = 22'd0;
    reg  [31:0] bw0 = 32'd0, bw1 = 32'd0, bg0 = 32'd0, bg1 = 32'd0;
    reg  [7:0]  parks = 8'd0;
    reg  [25:0] park_tmr = 26'd0;

    // the choice: scan map_b, two laps of each row
    reg         sl_v = 1'b0, sl_fin = 1'b0;
    reg         sa_k = 1'b0, s1_k = 1'b0;
    reg  [2:0]  sa_c = 3'd0, s1_c = 3'd0;
    reg  [7:0]  sa_j = 8'd0, s1_j = 8'd0;
    reg         mb_q = 1'b0;
    reg  [6:0]  run = 7'd0;
    wire [6:0]  sa_jm = sa_j >= 8'd80 ? 7'(sa_j - 8'd80) : sa_j[6:0];
    wire [6:0]  s1_jm = s1_j >= 8'd80 ? 7'(s1_j - 8'd80) : s1_j[6:0];
    wire [6:0]  run_n = !mb_q ? 7'd0 : (s1_j == 8'd0 ? 7'd1 : (run == 7'd80 ? 7'd80 : run + 7'd1));

    function automatic [6:0] center(input [6:0] e, input [6:0] w);
        reg [6:0] off;
        begin
            off = (w - 7'd1) >> 1;
            center = e >= off ? e - off : e + 7'd80 - off;
        end
    endfunction

    function automatic [11:0] bcd_inc(input [11:0] v);
        begin
            bcd_inc = v;
            if (v[3:0] != 4'd9) bcd_inc[3:0] = v[3:0] + 4'd1;
            else begin
                bcd_inc[3:0] = 4'd0;
                if (v[7:4] != 4'd9) bcd_inc[7:4] = v[7:4] + 4'd1;
                else begin bcd_inc[7:4] = 4'd0; bcd_inc[11:8] = v[11:8] + 4'd1; end
            end
        end
    endfunction

    function automatic [31:0] sat_add(input [31:0] a, input [31:0] b);
        reg [32:0] s;
        begin s = {1'b0, a} + {1'b0, b}; sat_add = s[32] ? 32'hFFFFFFFF : s[31:0]; end
    endfunction

    task automatic clear_counts;
        begin
            err0 <= 32'd0; err1 <= 32'd0; pass0 <= 32'd0; pass1 <= 32'd0; kept0 <= 1'b0; kept1 <= 1'b0;
            ba0 <= 22'd0; ba1 <= 22'd0; bw0 <= 32'd0; bw1 <= 32'd0; bg0 <= 32'd0; bg1 <= 32'd0;
        end
    endtask

    always @(posedge clk) begin
        t_start <= 1'b0; st0 <= 1'b0; st1 <= 1'b0;
        dps_step <= 1'b0;
        mw <= 1'b0;
        tmr <= tmr + 27'd1;
        sl_v <= 1'b0;

        // B: park both chips for a while, the traffic waits
        if (park_tmr != 26'd0) begin
            park_tmr <= park_tmr - 26'd1;
            if (park_tmr == 26'd1) park_btn <= 1'b0;
        end

        case (sq)
        Q_WAIT: if (rn_s[2] && lk_s[2]) begin
            sq <= Q_CLEAR; tmr <= 27'd0;
        end

        // a new sweep: forget the old map
        Q_CLEAR: begin
            mw <= 1'b1; mw_a <= tmr[10:0]; mw_d <= 2'b00;
            c_rst <= 1'b1; sweeping <= 1'b1; manual <= 1'b0;
            sc <= 3'd0; col <= 7'd0; cells_bcd <= 12'd0;
            if (tmr[10:0] == 11'h7FF) begin sq <= Q_CELL_RST; tmr <= 27'd0; end
        end

        // one cell: restart both controllers with capture setting sc, a short pass on each chip
        Q_CELL_RST: begin
            c_rst <= 1'b1; cap0 <= sc; cap1 <= sc;
            if (tmr == 27'd15) begin
                c_rst <= 1'b0; t_long <= 1'b0; t_start <= 1'b1;
                seed0 <= {seed0[30:0], seed0[31]} ^ 32'h9E3779B9; seed1 <= {seed1[30:0], seed1[31]} ^ 32'h7F4A7C15;
                cd0 <= 1'b0; cd1 <= 1'b0; sq <= Q_CELL_RUN; tmr <= 27'd0;
            end
        end
        Q_CELL_RUN: begin
            if (t0_done) cd0 <= 1'b1;
            if (t1_done) cd1 <= 1'b1;
            if ((cd0 && cd1) || tmr == 27'(CELL_CLKS)) begin
                // two writes into the map, chip 0 now and chip 1 in the next state
                mw <= 1'b1; mw_a <= {1'b0, sc, ph0}; mw_d <= {1'b1, cd0 && t0_errors == 32'd0};
                cells_bcd <= bcd_inc(cells_bcd);
                c_rst <= 1'b1; tmr <= 27'd0;
                sq <= Q_STEP;
                tg0 <= ph0; tg1 <= ph1;
                if (sc == 3'(SWEEP_CAPS - 1)) begin tg0 <= inc80(ph0); tg1 <= inc80(ph1); end
            end
        end
        // chip 1's map entry, then (after the last capture setting) one phase step on each clock
        Q_STEP: begin
            if (tmr == 27'd0) begin mw <= 1'b1; mw_a <= {1'b1, sc, ph1}; mw_d <= {1'b1, cd1 && t1_errors == 32'd0}; end
            else if (!dps_busy && !dps_step) begin
                if (ph0 != tg0) begin dps_step <= 1'b1; dps_cnt <= 5'd1; dps_later <= 1'b1; ph0 <= inc80(ph0); end
                else if (ph1 != tg1) begin dps_step <= 1'b1; dps_cnt <= 5'd2; dps_later <= 1'b1; ph1 <= inc80(ph1); end
                else begin
                    tmr <= 27'd0;
                    if (sc != 3'(SWEEP_CAPS - 1)) begin sc <= sc + 3'd1; sq <= Q_CELL_RST; end
                    else begin
                        sc <= 3'd0; col <= col + 7'd1;
                        if (col == 7'd79) begin
                            sq <= Q_SELECT; sweeping <= 1'b0;
                            sa_k <= 1'b0; sa_c <= 3'd0; sa_j <= 8'd0; sl_fin <= 1'b0;
                            win0 <= 7'd0; win1 <= 7'd0; bc0 <= 3'd2; bc1 <= 3'd2; be0 <= ph0; be1 <= ph1;
                        end else sq <= Q_CELL_RST;
                    end
                end
            end
        end

        // the longest run of passing steps of any capture setting, per chip
        Q_SELECT: begin
            if (!sl_fin) begin
                sl_v <= 1'b1; s1_k <= sa_k; s1_c <= sa_c; s1_j <= sa_j;
                mb_q <= map_b[{sa_k, sa_c, sa_jm}];
                sa_j <= sa_j + 8'd1;
                if (sa_j == 8'd159) begin
                    sa_j <= 8'd0; sa_c <= sa_c + 3'd1;
                    if (sa_c == 3'(SWEEP_CAPS - 1)) begin
                        sa_c <= 3'd0; sa_k <= 1'b1;
                        if (sa_k) sl_fin <= 1'b1;
                    end
                end
            end else if (!sl_v) begin
                // the middle of the window; without a window the phase stays and capture 2 is used
                tg0 <= win0 != 7'd0 ? center(be0, win0) : ph0;
                tg1 <= win1 != 7'd0 ? center(be1, win1) : ph1;
                cap0 <= bc0; cap1 <= bc1;
                sq <= Q_MOVE; tmr <= 27'd0;
            end
        end

        // move each chip clock to its target, the shorter way round
        Q_MOVE: begin
            c_rst <= 1'b1;
            if (!dps_busy && !dps_step) begin
                if (ph0 != tg0) begin
                    dps_step <= 1'b1; dps_cnt <= 5'd1; dps_later <= (fw0 <= 7'd40);
                    ph0 <= (fw0 <= 7'd40) ? inc80(ph0) : dec80(ph0);
                end else if (ph1 != tg1) begin
                    dps_step <= 1'b1; dps_cnt <= 5'd2; dps_later <= (fw1 <= 7'd40);
                    ph1 <= (fw1 <= 7'd40) ? inc80(ph1) : dec80(ph1);
                end else begin sq <= Q_LONG_RST; tmr <= 27'd0; end
            end
        end

        // the long test: fresh start of both controllers, then passes over the whole chips
        Q_LONG_RST: begin
            c_rst <= 1'b1;
            if (tmr == 27'd15) begin
                c_rst <= 1'b0; t_long <= 1'b1; t_start <= 1'b1; clear_counts(); sq <= Q_LONG;
            end
        end
        Q_LONG: begin
            if (t0_done) begin
                pass0 <= pass0 + 32'd1; err0 <= sat_add(err0, t0_errors);
                if (t0_bad && !kept0) begin kept0 <= 1'b1; ba0 <= t0_bad_addr; bw0 <= t0_bad_want; bg0 <= t0_bad_got; end
                seed0 <= {seed0[30:0], seed0[31]} ^ 32'h9E3779B9; st0 <= 1'b1;
            end
            if (t1_done) begin
                pass1 <= pass1 + 32'd1; err1 <= sat_add(err1, t1_errors);
                if (t1_bad && !kept1) begin kept1 <= 1'b1; ba1 <= t1_bad_addr; bw1 <= t1_bad_want; bg1 <= t1_bad_got; end
                seed1 <= {seed1[30:0], seed1[31]} ^ 32'h7F4A7C15; st1 <= 1'b1;
            end
            if (k_select) sel <= !sel;
            if (k_left || k_right) begin
                manual <= 1'b1; sq <= Q_MOVE; tmr <= 27'd0;
                if (!sel) tg0 <= k_right ? inc80(ph0) : dec80(ph0);
                else      tg1 <= k_right ? inc80(ph1) : dec80(ph1);
            end else if (k_up || k_down) begin
                manual <= 1'b1; sq <= Q_LONG_RST; tmr <= 27'd0;
                if (!sel) cap0 <= k_up ? cap0 + 3'd1 : cap0 - 3'd1;
                else      cap1 <= k_up ? cap1 + 3'd1 : cap1 - 3'd1;
            end else if (k_a) begin
                sq <= Q_LONG_RST; tmr <= 27'd0;
            end else if (k_start) begin
                sq <= Q_CLEAR; tmr <= 27'd0;
            end else if (k_l || k_r) begin
                // write latency adjust (-1, 0, +1): everything depends on it, so sweep again
                wadj <= k_r ? (wadj == 2'b01 ? 2'b01 : wadj + 2'd1) : (wadj == 2'b11 ? 2'b11 : wadj - 2'd1);
                sq <= Q_CLEAR; tmr <= 27'd0;
            end else if (k_b && park_tmr == 26'd0) begin
                park_btn <= 1'b1; park_tmr <= 26'(PARK_CLKS); parks <= parks + 8'd1;
            end
        end
        default: sq <= Q_WAIT;
        endcase

        // the choice, one map bit a clock (the read above lands in mb_q a clock later)
        if (sl_v) begin
            run <= run_n;
            if (!s1_k && run_n > win0) begin win0 <= run_n; bc0 <= s1_c; be0 <= s1_jm; end
            if ( s1_k && run_n > win1) begin win1 <= run_n; bc1 <= s1_c; be1 <= s1_jm; end
        end

    end

    // ------------------------------------------------------------------ status for the screen
    // Made on clk; the screen (below) reads it on clk_vid without synchronising: a value that
    // changes while a dot is drawn may show torn in that dot, nothing worse.
    reg  [31:0] hb = 32'd0;                 // clk_74a heartbeat, the screen shows bits 31:24
    always @(posedge clk) hb <= hb + 32'd1;
    reg  [15:0] frame = 16'd0;              // video frames (clk_vid)

    // hex slots (32 bits each), see tools/psram_screen.py; 11 the video frame, 12 the heartbeat
    wire [31:0] slot10 = {16'd0, parks, 1'b0, cap1, 1'b0, cap0};
    wire [415:0] stat = {{24'd0, hb[31:24]}, {16'd0, frame}, slot10, bg1, bw1, {10'd0, ba1},
                         bg0, bw0, {10'd0, ba0}, pass1, pass0, err1, err0};

    function automatic [7:0] dec2(input [6:0] v);       // 0..99 as two BCD digits
        reg [3:0] t;
        begin
            t = v >= 7'd90 ? 4'd9 : v >= 7'd80 ? 4'd8 : v >= 7'd70 ? 4'd7 : v >= 7'd60 ? 4'd6 :
                v >= 7'd50 ? 4'd5 : v >= 7'd40 ? 4'd4 : v >= 7'd30 ? 4'd3 : v >= 7'd20 ? 4'd2 :
                v >= 7'd10 ? 4'd1 : 4'd0;
            dec2 = {t, 4'(v - 7'(t * 4'd10))};
        end
    endfunction
    reg  [7:0]  d_ph0 = 8'd0, d_ph1 = 8'd0, d_win0 = 8'd0, d_win1 = 8'd0;
    always @(posedge clk) begin
        d_ph0 <= dec2(ph0); d_ph1 <= dec2(ph1); d_win0 <= dec2(win0); d_win1 <= dec2(win1);
    end

    // words: 0 chip 0 state, 1 chip 1 state, 2 mode, 3/4 the selection mark, 5 write adjust,
    // 6 reset_n, 7 PLL lock
    localparam [4:0] W_NONE = 5'd0, W_SWEEP = 5'd1, W_PASS = 5'd2, W_FAIL = 5'd3, W_INIT = 5'd4,
                     W_PARKED = 5'd5, W_TESTING = 5'd6, W_LONG = 5'd7, W_MOVING = 5'd8, W_MARK = 5'd9,
                     W_SELECTING = 5'd10, W_MANUAL = 5'd11, W_M1 = 5'd12, W_P0 = 5'd13, W_P1 = 5'd14,
                     W_HIGH = 5'd15, W_LOW = 5'd16, W_LOCKED = 5'd17, W_NOLOCK = 5'd18;
    wire        in_long = sq == Q_LONG || sq == Q_LONG_RST;
    function automatic [4:0] chip_word(input parked, input init, input [31:0] err, input [31:0] passes);
        chip_word = sweeping ? W_SWEEP : !in_long ? W_MOVING : parked ? W_PARKED : !init ? W_INIT :
                    err != 32'd0 ? W_FAIL : passes == 32'd0 ? W_TESTING : W_PASS;
    endfunction
    reg  [4:0]  w0 = 5'd0, w1 = 5'd0, w2 = 5'd0;
    always @(posedge clk) begin
        w0 <= chip_word(c0_parked, c0_init, err0, pass0);
        w1 <= chip_word(c1_parked, c1_init, err1, pass1);
        w2 <= sweeping ? W_SWEEP : sq == Q_SELECT ? W_SELECTING : sq == Q_MOVE ? W_MOVING :
              in_long ? (manual ? W_MANUAL : W_LONG) : W_INIT;
    end

    // ------------------------------------------------------------------ picture
    // Made entirely on clk_vid (14.85 MHz, one dot a clock) from counters that run from its
    // first clock, so a picture comes out whatever else does or does not run: dim colour bars,
    // a block moving along the bottom and the frame counter (VIDEO FRAME) come from the video
    // clock alone; RESET (reset_n from the APF) and PLL (lock of the PSRAM clock PLL) are
    // synchronised straight into it; CLK74 (a clk_74a counter) changes only while clk_74a runs;
    // the rest of the text and the maps show the PSRAM test. 632 x 408 dots (the Model 1
    // core's timing), 496 x 384 shown from (HB, VB), 57.6 Hz; VS one dot at the frame's first
    // dot, HS one dot at the third dot of each line, both in the blanking.
    localparam int HB = 64, VB = 16;
    localparam int MAP0_Y = 258, MAP1_Y = 306, MAP_X = 8;
    reg  [9:0]  hx = 10'd0, vy = 10'd0;
    wire [9:0]  px = hx - 10'(HB), py = vy - 10'(VB);
    wire        de0 = hx >= 10'(HB) && hx < 10'(HB + 496) && vy >= 10'(VB) && vy < 10'(VB + 384);
    reg  [2:0]  rn_v = 3'd0, lk_v = 3'd0;   // reset_n and the PLL lock on clk_vid
    // map cell counters: column mp (dot mx in it), row mc (line my in it) of map mk
    reg  [6:0]  mp = 7'd0;
    reg  [2:0]  mx = 3'd0, my = 3'd0, mc = 3'd0;
    reg         in_mx = 1'b0, in_my = 1'b0, mk = 1'b0;
    always @(posedge clk_vid) begin
        rn_v <= {rn_v[1:0], reset_n};
        lk_v <= {lk_v[1:0], pll_locked};
        hx <= hx == 10'd631 ? 10'd0 : hx + 10'd1;
        if (hx == 10'd631) begin
            vy <= vy == 10'd407 ? 10'd0 : vy + 10'd1;
            if (vy == 10'd407) frame <= frame + 16'd1;
        end
        // across a line
        if (px == 10'(MAP_X - 1)) begin in_mx <= 1'b1; mx <= 3'd0; mp <= 7'd0; end
        else if (in_mx) begin
            mx <= mx == 3'd5 ? 3'd0 : mx + 3'd1;
            if (mx == 3'd5) begin
                mp <= mp + 7'd1;
                if (mp == 7'd79) in_mx <= 1'b0;
            end
        end
        // down the screen, once a line
        if (hx == 10'd631) begin
            if (py == 10'(MAP0_Y - 1) || py == 10'(MAP1_Y - 1)) begin
                in_my <= 1'b1; my <= 3'd0; mc <= 3'd0; mk <= py == 10'(MAP1_Y - 1);
            end else if (in_my) begin
                my <= my == 3'd5 ? 3'd0 : my + 3'd1;
                if (my == 3'd5) begin
                    mc <= mc + 3'd1;
                    if (mc == 3'(SWEEP_CAPS - 1)) in_my <= 1'b0;
                end
            end
        end
    end

    // the PLL phase of each chip clock in ns, from the table (one chip per clock)
    reg         ns_sel = 1'b0, ns_sel_d = 1'b0, ns_sel_dd = 1'b0;
    reg  [6:0]  ns_a = 7'd0;
    wire [15:0] ns_q;
    reg  [15:0] ns0 = 16'd0, ns1 = 16'd0;
    wire [7:0]  abs0 = 8'(PH0_STEPS) + {1'b0, ph0};
    wire [7:0]  abs1 = 8'(PH1_STEPS) + {1'b0, ph1};
    always @(posedge clk_vid) begin
        ns_sel <= !ns_sel; ns_sel_d <= ns_sel; ns_sel_dd <= ns_sel_d;
        ns_a <= ns_sel ? (abs1 >= 8'd80 ? 7'(abs1 - 8'd80) : abs1[6:0]) : (abs0 >= 8'd80 ? 7'(abs0 - 8'd80) : abs0[6:0]);
        if (ns_sel_dd) ns1 <= ns_q; else ns0 <= ns_q;
    end
    // decimal digits, index 0 first: ph0 ph1 ns0 ns1 win0 win1 cells
    function automatic [3:0] digit(input [4:0] i);
        case (i)
        5'd0: digit = d_ph0[7:4];   5'd1: digit = d_ph0[3:0];
        5'd2: digit = d_ph1[7:4];   5'd3: digit = d_ph1[3:0];
        5'd4: digit = ns0[15:12];   5'd5: digit = ns0[11:8];  5'd6: digit = ns0[7:4];  5'd7: digit = ns0[3:0];
        5'd8: digit = ns1[15:12];   5'd9: digit = ns1[11:8];  5'd10: digit = ns1[7:4]; 5'd11: digit = ns1[3:0];
        5'd12: digit = d_win0[7:4]; 5'd13: digit = d_win0[3:0];
        5'd14: digit = d_win1[7:4]; 5'd15: digit = d_win1[3:0];
        5'd16: digit = cells_bcd[11:8]; 5'd17: digit = cells_bcd[7:4]; 5'd18: digit = cells_bcd[3:0];
        default: digit = 4'd0;
        endcase
    endfunction

    function automatic [23:0] word_colour(input [4:0] w);
        word_colour = (w == W_PASS || w == W_HIGH || w == W_LOCKED) ? 24'h40ff40 :
                      (w == W_FAIL || w == W_LOW || w == W_NOLOCK) ? 24'hff4040 :
                      w == W_MARK ? 24'hffffff : 24'hffd040;
    endfunction

    // what is under the text and the maps: dim colour bars and a block moving along the bottom
    function automatic [23:0] backdrop(input [9:0] x, input [9:0] y, input [15:0] f);
        reg [9:0] d;
        begin
            d = x - {f[7:0], 1'b0};
            if (y >= 10'd376 && d < 10'd16) backdrop = 24'hffffff;
            else case (x[8:6])
            3'd0: backdrop = 24'h404040;  3'd1: backdrop = 24'h404000;
            3'd2: backdrop = 24'h004040;  3'd3: backdrop = 24'h004000;
            3'd4: backdrop = 24'h400040;  3'd5: backdrop = 24'h400000;
            3'd6: backdrop = 24'h000040;  default: backdrop = 24'h000000;
            endcase
        end
    endfunction

    // four stages: template and map cell (1), character and word (2), font line (3), dot (4)
    wire [9:0]  tpl_q;
    wire [7:0]  font_q;
    wire [5:0]  word_q;
    wire [4:0]  wid = tpl_q[7:4] == 4'd0 ? w0 : tpl_q[7:4] == 4'd1 ? w1 : tpl_q[7:4] == 4'd2 ? w2 :
                      tpl_q[7:4] == 4'd3 ? (!sel ? W_MARK : W_NONE) : tpl_q[7:4] == 4'd4 ? (sel ? W_MARK : W_NONE) :
                      tpl_q[7:4] == 4'd5 ? (wadj == 2'b11 ? W_M1 : wadj == 2'b01 ? W_P1 : W_P0) :
                      tpl_q[7:4] == 4'd6 ? (rn_v[2] ? W_HIGH : W_LOW) : (lk_v[2] ? W_LOCKED : W_NOLOCK);
    reg  [2:0]  sy1 = 3'd0, sy2 = 3'd0, sy3 = 3'd0;     // {vs, hs, de}
    reg  [9:0]  px1 = 10'd0, px2 = 10'd0, px3 = 10'd0, py1 = 10'd0, py2 = 10'd0, py3 = 10'd0;
    reg         on1 = 1'b0, on2 = 1'b0, on3 = 1'b0;     // a map cell
    reg         cy1 = 1'b0, cy2 = 1'b0, cy3 = 1'b0;     // ... under test
    reg         cw1 = 1'b0, cw2 = 1'b0, cw3 = 1'b0;     // ... in use
    reg  [1:0]  map_q = 2'd0, mq2 = 2'd0, mq3 = 2'd0;
    reg  [1:0]  k2 = 2'd0;
    reg  [5:0]  ch2 = 6'd0;
    reg  [23:0] col2 = 24'd0, col3 = 24'd0;
    wire [5:0]  ch3 = k2 == 2'd2 ? word_q : ch2;
    wire [6:0]  cur_p = mk ? ph1 : ph0;
    wire [2:0]  cur_c = mk ? cap1 : cap0;
    wire        txt = font_q[3'd7 - px3[3:1]];

    psram_screen_rom u_rom (
        .clk(clk_vid), .tpl_a({py[8:4], px[8:4]}), .tpl_q(tpl_q), .font_c(ch3), .font_y(py2[3:1]), .font_q(font_q),
        .word_id(wid), .word_pos(tpl_q[3:0]), .word_q(word_q), .ns_a(ns_a), .ns_q(ns_q));

    always @(posedge clk_vid) begin
        // stage 1
        sy1 <= {hx == 10'd0 && vy == 10'd0, hx == 10'd3, de0};
        px1 <= px; py1 <= py;
        on1 <= in_mx && in_my && mx != 3'd5 && my != 3'd5;
        map_q <= map_a[{mk, mc, mp}];
        cy1 <= sweeping && mc == sc && mp == cur_p;
        cw1 <= !sweeping && mc == cur_c && mp == cur_p;
        // stage 2
        sy2 <= sy1; px2 <= px1; py2 <= py1; on2 <= on1; cy2 <= cy1; cw2 <= cw1; mq2 <= map_q;
        k2 <= tpl_q[9:8];
        case (tpl_q[9:8])
        2'd0:    begin ch2 <= tpl_q[5:0]; col2 <= 24'hffffff; end
        2'd1:    begin ch2 <= {2'b00, stat[{tpl_q[7:0], 2'b00} +: 4]}; col2 <= 24'hc0e0ff; end
        2'd2:    col2 <= word_colour(wid);
        default: begin ch2 <= {2'b00, digit(tpl_q[4:0])}; col2 <= 24'hc0e0ff; end
        endcase
        // stage 3
        sy3 <= sy2; px3 <= px2; py3 <= py2; on3 <= on2; cy3 <= cy2; cw3 <= cw2; mq3 <= mq2;
        col3 <= col2;
        // stage 4: the dot
        video_vs <= sy3[2];
        video_hs <= sy3[1];
        video_de <= sy3[0];
        if (!sy3[0])  video_rgb <= 24'h000000;
        else if (on3) video_rgb <= cy3 ? 24'hffff00 : cw3 ? 24'hffffff :
                                   !mq3[1] ? 24'h404040 : mq3[0] ? 24'h00b000 : 24'hc00000;
        else if (txt) video_rgb <= col3;
        else          video_rgb <= backdrop(px3, py3, frame);
    end

    // ------------------------------------------------------------------ sound: silence
    // the Model 1 core's I2S timing (MCLK 12.288 MHz, LRCK 48 kHz) with zero samples
    reg  [13:0] m_acc = 14'd0;
    reg         mclk = 1'b0;
    reg  [7:0]  m_div = 8'd0;
    always @(posedge clk) begin
        if (m_acc >= 14'd8279) begin
            m_acc <= m_acc - 14'd8279;
            mclk  <= ~mclk;
            if (mclk) m_div <= m_div + 8'd1;
        end else m_acc <= m_acc + 14'd4096;
    end
    assign audio_mclk = mclk;
    assign audio_lrck = m_div[7];
    assign audio_dac  = 1'b0;
endmodule

`default_nettype wire
