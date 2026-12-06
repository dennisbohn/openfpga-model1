// SPDX-License-Identifier: GPL-3.0-or-later
//
// psram_model: a behavioural model of one AS1C8M16PL-70BIN (two dies of 4M x 16, address and
// data multiplexed, CE0#/CE1#) for checking psram_burst, from the Alliance datasheet (Rev 1.0,
// Aug 2018). It is strict about what the controller must get right and reports every breach
// as an error (counted in n_err, the first 40 printed):
//   - configuration through CRE in both forms: asynchronous (clock static, the value taken
//     at the rising edge of WE# or CE#; tWP 45 ns, tCW 70 ns, the value held to the end) and
//     synchronous (value taken at the edge with ADV# low; applied when CE# rises after the
//     burst-of-one write has completed, i.e. after latency + 1 edges with CE# low); reserved
//     register bits must be 0; a die in synchronous mode ignores the asynchronous form unless
//     +acfg_sync is given (both behaviours have been reported);
//   - array accesses only in synchronous mode with fixed latency, no wrap, continuous burst;
//     the address at the edge with ADV# low; a write takes halfword i at edge LC+1+i, a read
//     drives halfword i from edge LC+i on (valid tACLK after it, held tKOH after the next);
//   - rows of 128 halfwords: a write may not cross one; a read that reaches the next row must
//     be ended (CE# high) by the second edge after its last data;
//   - CE# low at most tCEM (4 us) while an access is open, CE# high between two accesses
//     either clocked or longer than 15 ns (refresh opportunity), CE# not high during latency;
//   - no clock edge while CE# is low and the die is asynchronous; no clocked access to a die
//     in deep power-down or within tPU after it woke; CE0# and CE1# never low together;
//   - no asynchronous array access at all (so the software access sequence at 3FFFFFh can
//     not happen; it is also detected on its own);
//   - setup tSP / hold tHD of every input at each clock edge while a die is selected, and no
//     contention on A/DQ. A breach also spoils the data, as on a real chip: the rest of the
//     access writes and reads garbage, and a halfword written at the edge before a hold breach
//     is garbage.
// The chip's outputs are modelled with their worst timing: after a launching edge the bus is
// undefined from tKOH to tACLK; it is undefined at once when CE# or OE# rises (tHZ has no
// minimum) and stops being driven tHZ later. dq_o_ok tells the testbench whether the value is
// defined; the testbench puts random bits on the bus where it is not.
`timescale 1ns/1ps

module psram_model #(
    parameter int  ID     = 0,
    parameter real T_SP   = 3.0,        // input setup to CLK
    parameter real T_HD   = 2.0,        // input hold after CLK
    parameter real T_ACLK = 7.0,        // CLK to output valid (108 MHz grade; 9.0 for 83 MHz)
    parameter real T_KOH  = 2.0,        // output hold after CLK
    parameter real T_OLZ  = 3.0,        // OE# low to output driven
    parameter real T_HZ   = 7.0,        // CE#/OE# high to output released
    parameter real T_CEM  = 4000.0,     // CE# low at most
    parameter real T_PU   = 150000.0,   // after leaving deep power-down
    parameter real T_DPDX = 10000.0,    // CE# low to leave deep power-down
    parameter real T_WP   = 45.0,       // asynchronous WE# low
    parameter real T_CW   = 70.0,       // asynchronous CE# low to the end of a write
    parameter real T_AVS  = 5.0         // asynchronous address setup to ADV# high
) (
    input  wire         clk,
    input  wire         ce0_n,
    input  wire         ce1_n,
    input  wire         adv_n,
    input  wire         cre,
    input  wire         oe_n,
    input  wire         we_n,
    input  wire         ub_n,
    input  wire         lb_n,
    input  wire [21:16] a,
    input  wire  [15:0] dq_i,           // what the FPGA drives onto A/DQ
    input  wire         dq_i_en,        // ... and whether it does
    output logic [15:0] dq_o = 16'd0,   // what the chip drives
    output logic        dq_o_en = 1'b0, // ... whether it does
    output logic        dq_o_ok = 1'b0  // ... and whether the value is defined
);
    import psram_pkg::*;

    logic [15:0] mem [0:(1 << 23) - 1];    // {die, halfword address}
    logic [15:0] bcr [0:1];
    logic [15:0] rcr [0:1];
    bit          dpd [0:1];
    realtime     pu_end [0:1];
    realtime     ce_fall [0:1];
    realtime     ce_rise [0:1];
    bit          ce_acc [0:1];             // an access began in this CE# low time
    bit          acc_prev [0:1];           // ... in the one before
    bit          clk_hi [0:1];             // a clock edge came while CE# was high
    int          edges_low [0:1];          // clock edges since CE# fell

    // the synchronous access in progress
    bit          act = 0;
    int          ad, ak, alc, xk;
    bit          areg, awr;
    logic [21:0] ast;
    logic [15:0] aval;
    logic [1:0]  asel;
    bit          rd_out = 0;               // a read: the chip drives while OE# is low
    bit          acc_bad = 0;              // a setup or hold breach in this access
    bit          setup_bad = 0;            // ... at this clock edge
    bit          lw_v = 0;                 // the last edge wrote mem[lw_a]
    logic [22:0] lw_a;
    int          gen = 0;                  // output events of an ended access are dropped

    // asynchronous operations
    bit          as_lat [0:1];
    bit          as_wr [0:1];
    bit          as_cre [0:1];
    logic [21:0] as_adr [0:1];
    realtime     as_wfall [0:1];
    int          sw_reads [0:1];

    // input timing
    realtime     t_ctl = -1.0e9, t_dq = -1.0e9, t_adr = -1.0e9, last_edge = -1.0e9;
    bit          last_sel = 0, last_dq_en = 0;

    bit          acfg_sync = 0;
    int          trace = 0;                // +mtrace=<n>: print the first n array events
    int          wlat = 0, rlat = 0;       // +wlat=<k> +rlat=<k>: a chip whose first write / read
                                           // data edge is k edges later than the datasheet's

    // results
    int n_err = 0, n_print = 0;
    int n_edges = 0, n_rd_bursts = 0, n_wr_bursts = 0, n_rd_hw = 0, n_wr_hw = 0;
    int n_sreg = 0, n_areg = 0, n_areg_ignored = 0, n_clk_async_hi = 0, n_top = 0, n_wake = 0;
    int n_rowend_rd = 0;

    task automatic err(input string s);
        n_err++;
        if (n_print < 40) begin
            $display("[%0t ns] psram_model %0d: ERROR %s", $realtime, ID, s);
            n_print++;
        end
    endtask

    function automatic int lc_of(input logic [15:0] b);
        return b[13:11] == 3'd0 ? 8 : int'(b[13:11]);
    endfunction

    function automatic bit selected(input int d);
        return d == 0 ? !ce0_n : !ce1_n;
    endfunction

    initial begin
        acfg_sync = $test$plusargs("acfg_sync");
        if ($value$plusargs("mtrace=%d", trace)) ;
        if ($value$plusargs("wlat=%d", wlat)) ;
        if ($value$plusargs("rlat=%d", rlat)) ;
        for (int d = 0; d < 2; d++) begin
            bcr[d] = 16'h9D1F; rcr[d] = 16'h0010; dpd[d] = 0; pu_end[d] = 0.0;
            ce_fall[d] = 0.0; ce_rise[d] = 0.0; ce_acc[d] = 0; acc_prev[d] = 0; clk_hi[d] = 0;
            edges_low[d] = 0; as_lat[d] = 0; as_wr[d] = 0; as_cre[d] = 0; as_adr[d] = 0;
            as_wfall[d] = 0.0; sw_reads[d] = 0;
        end
        for (int i = 0; i < (1 << 23); i++) mem[i] = init_hw(i >> 22, 22'(i));
    end

    // ------------------------------------------------------------------ registers
    task automatic apply_reg(input int d, input logic [1:0] sel, input logic [15:0] v, input bit sync);
        case (sel)
        2'b10: begin
            if (v[9] || v[7:6] != 2'b00 || v[5:4] == 2'b11 || v[13:11] == 3'd1 || v[13:11] == 3'd7 ||
                !(v[2:0] inside {3'd1, 3'd2, 3'd3, 3'd4, 3'd7}))
                err($sformatf("die %0d: BCR %h has reserved bits", d, v));
            bcr[d] = v;
        end
        2'b00: begin
            if (v[15:7] != 9'd0 || v[3]) err($sformatf("die %0d: RCR %h has reserved bits", d, v));
            rcr[d] = v;
        end
        2'b01: err($sformatf("die %0d: write to the read-only DIDR", d));
        default: err($sformatf("die %0d: register select 11", d));
        endcase
        if (sync) n_sreg++; else n_areg++;
    endtask

    // ------------------------------------------------------------------ outputs
    task automatic launch(input logic [15:0] v, input bit ok);
        int g;
        g = gen;
        fork
            begin #(T_KOH);  if (g == gen) dq_o_ok = 1'b0; end
            begin #(T_ACLK); if (g == gen) begin dq_o = v; dq_o_ok = ok; end end
        join_none
    endtask

    // the output buffer: on T_OLZ after OE# low during a read, released T_HZ after it ends
    task automatic out_on(input int g);
        fork begin #(T_OLZ); if (g == gen && rd_out && !oe_n) dq_o_en = 1'b1; end join_none
    endtask
    task automatic out_off(input int g);
        fork begin #(T_HZ); if (g == gen) dq_o_en = 1'b0; end join_none
    endtask
    always @(rd_out or oe_n) begin
        if (rd_out && !oe_n) out_on(gen);
        else begin
            gen++;
            dq_o_ok = 1'b0;
            out_off(gen);
        end
    end

    always @(dq_i_en or dq_o_en) if (dq_i_en && dq_o_en) err("contention on A/DQ");

    // ------------------------------------------------------------------ input timing
    task automatic spoil();
        acc_bad = 1;
        if (lw_v) begin mem[lw_a] = 16'($urandom); lw_v = 0; end
    endtask
    always @(ce0_n or ce1_n or adv_n or we_n or oe_n or cre or ub_n or lb_n or a) begin
        if (last_sel && $realtime - last_edge < T_HD) begin
            err($sformatf("hold: a control or A pin changed %0.2f ns after the clock", $realtime - last_edge));
            spoil();
        end
        t_ctl = $realtime;
    end
    always @(dq_i or dq_i_en) begin
        if (last_sel && last_dq_en && $realtime - last_edge < T_HD) begin
            err($sformatf("hold: A/DQ changed %0.2f ns after the clock", $realtime - last_edge));
            spoil();
        end
        t_dq = $realtime;
    end
    always @(a or dq_i) t_adr = $realtime;

    // ------------------------------------------------------------------ chip clock
    task automatic end_access(input realtime t);
        if (areg) begin
            if (acc_bad) err($sformatf("die %0d: register write with a setup/hold breach (value lost)", ad));
            else if (ak >= alc + 1) apply_reg(ad, asel, aval, 1);
            else err($sformatf("die %0d: CE# high before the register write completed (%0d of %0d edges)", ad, ak, alc + 1));
        end else if (ak < alc + 1)
            err($sformatf("die %0d: CE# high during the %s latency", ad, awr ? "write" : "read"));
        act = 0;
        rd_out = 0;
    endtask

    task automatic sync_edge(input int d, input realtime t);
        if (!adv_n) begin
            if (act) err($sformatf("die %0d: ADV# low during an access", d));
            if (t < pu_end[d]) err($sformatf("die %0d: access within tPU after waking", d));
            act = 1; ad = d; areg = cre; awr = !we_n; ast = {a, dq_i}; ak = 0; alc = lc_of(bcr[d]); xk = -1;
            acc_bad = setup_bad;
            ce_acc[d] = 1;
            if (!dq_i_en) err("address not driven at the address edge");
            if (areg) begin
                asel = a[19:18]; aval = dq_i;
                if (!awr) err("synchronous register read (not expected)");
                if (a[21:20] != 2'd0 || a[17:16] != 2'd0) err("register write with reserved address bits");
            end else begin
                if (!bcr[d][14]) err($sformatf("die %0d: array access with variable latency (BCR %h)", d, bcr[d]));
                if (!bcr[d][3] || bcr[d][2:0] != 3'b111)
                    err($sformatf("die %0d: array access with wrap or a fixed burst length (BCR %h)", d, bcr[d]));
                if (awr) n_wr_bursts++; else begin n_rd_bursts++; rd_out = 1; end
            end
        end else if (act && ad == d) begin
            ak++;
            if (setup_bad) acc_bad = 1;
            if (!areg && awr) begin
                if (ak >= alc + 1 + wlat && (!ub_n || !lb_n)) begin
                    int i;
                    logic [21:0] w;
                    i = ak - alc - 1 - wlat; w = ast + 22'(i);
                    if (i > 0 && w[6:0] == 7'd0) err($sformatf("die %0d: write burst from %h crossed a row", d, ast));
                    else if (!dq_i_en) err("write data not driven");
                    else begin
                        if (trace > 0) begin trace--; $display("[%0t] model: die %0d write %h <= %h", $realtime, d, w, dq_i); end
                        if (!lb_n) mem[{d[0], w}][7:0]  = dq_i[7:0];
                        if (!ub_n) mem[{d[0], w}][15:8] = dq_i[15:8];
                        n_wr_hw++;
                        if (w == 22'h3FFFFF) n_top++;
                    end
                end
            end else if (!areg) begin
                if (ak >= alc + rlat) begin
                    int i;
                    logic [21:0] w;
                    i = ak - alc - rlat; w = ast + 22'(i);
                    if (xk < 0 && i > 0 && w[6:0] == 7'd0) begin xk = ak; n_rowend_rd++; end
                    if (xk >= 0) begin
                        launch(16'd0, 1'b0);       // the row change: nothing valid
                        if (ak >= xk + 2) err($sformatf("die %0d: read burst from %h kept going past the end of its row", d, ast));
                    end else begin
                        if (trace > 0) begin trace--; $display("[%0t] model: die %0d read %h -> %h", $realtime, d, w, mem[{d[0], w}]); end
                        launch(mem[{d[0], w}], !ub_n && !lb_n && !acc_bad);
                        n_rd_hw++;
                        if (w == 22'h3FFFFF) n_top++;
                    end
                end
            end
        end
    endtask

    always @(posedge clk) begin
        realtime t;
        bit sel_any;
        t = $realtime;
        n_edges++;
        sel_any = !ce0_n || !ce1_n;
        lw_v = 0;
        setup_bad = 0;
        if (sel_any) begin
            if (t - t_ctl < T_SP) begin err($sformatf("setup: a control or A pin changed %0.2f ns before the clock", t - t_ctl)); setup_bad = 1; end
            if (dq_i_en && t - t_dq < T_SP) begin err($sformatf("setup: A/DQ changed %0.2f ns before the clock", t - t_dq)); setup_bad = 1; end
        end
        last_edge = t; last_sel = sel_any; last_dq_en = dq_i_en;
        for (int d = 0; d < 2; d++) begin
            if (!selected(d)) begin
                clk_hi[d] = 1;
                if (bcr[d][15]) n_clk_async_hi++;
            end else begin
                edges_low[d]++;
                if (bcr[d][15]) err($sformatf("die %0d: clock edge while CE# is low and the die is asynchronous", d));
                else if (dpd[d]) err($sformatf("die %0d: clocked access in deep power-down", d));
                else sync_edge(d, t);
            end
        end
    end

    // ------------------------------------------------------------------ CE#
    task automatic async_write_end(input int d, input realtime t);
        as_wr[d] = 0;
        if (t - as_wfall[d] < T_WP) err($sformatf("die %0d: asynchronous WE# low only %0.1f ns", d, t - as_wfall[d]));
        if (t - ce_fall[d] < T_CW) err($sformatf("die %0d: asynchronous write only %0.1f ns after CE#", d, t - ce_fall[d]));
        if (!as_lat[d]) err($sformatf("die %0d: asynchronous write without an address", d));
        else if (as_cre[d] && cre) begin
            if (!dq_i_en || dq_i != as_adr[d][15:0] || t - t_adr < 20.0)
                err($sformatf("die %0d: register value not held to the end of the write", d));
            if (dpd[d]) err($sformatf("die %0d: register write in deep power-down", d));
            else if (t < pu_end[d]) err($sformatf("die %0d: register write within tPU after waking", d));
            else if (!bcr[d][15] && !acfg_sync) n_areg_ignored++;
            else apply_reg(d, as_adr[d][19:18], as_adr[d][15:0], 0);
        end else begin
            err($sformatf("die %0d: asynchronous array write at %h", d, as_adr[d]));
            if (as_adr[d] == 22'h3FFFFF && sw_reads[d] >= 2) err($sformatf("die %0d: software access sequence", d));
        end
    endtask

    task automatic ce_change(input int d, input bit v);
        realtime t;
        t = $realtime;
        if (!v) begin
            if (!selected(1 - d)) ;
            else err("CE0# and CE1# low together");
            if (!bcr[d][15] && acc_prev[d] && !clk_hi[d] && t - ce_rise[d] <= 15.0)
                err($sformatf("die %0d: no refresh opportunity between two accesses", d));
            ce_fall[d] = t; ce_acc[d] = 0; edges_low[d] = 0; as_lat[d] = 0; as_wr[d] = 0;
        end else begin
            if (as_wr[d]) async_write_end(d, t);
            if (act && ad == d) end_access(t);
            if (ce_acc[d] && t - ce_fall[d] > T_CEM)
                err($sformatf("die %0d: CE# low %0.0f ns during an access (tCEM)", d, t - ce_fall[d]));
            if (dpd[d] && t - ce_fall[d] >= T_DPDX) begin
                dpd[d] = 0; rcr[d][4] = 1'b1; pu_end[d] = t + T_PU; n_wake++;
            end else if (!dpd[d] && !rcr[d][4]) dpd[d] = 1;
            acc_prev[d] = ce_acc[d]; ce_rise[d] = t; clk_hi[d] = 0;
        end
    endtask

    always @(ce0_n) ce_change(0, ce0_n);
    always @(ce1_n) ce_change(1, ce1_n);

    // ------------------------------------------------------------------ asynchronous operations
    // An operation is asynchronous when no clock edge has come since CE# fell.
    always @(posedge adv_n) begin
        for (int d = 0; d < 2; d++) if (selected(d) && edges_low[d] == 0) begin
            as_lat[d] = 1; as_adr[d] = {a, dq_i}; as_cre[d] = cre;
            if (!dq_i_en) err("asynchronous address not driven");
            if ($realtime - t_adr < T_AVS) err("asynchronous address setup to ADV# high");
        end
    end
    always @(negedge we_n) begin
        for (int d = 0; d < 2; d++) if (selected(d) && edges_low[d] == 0) begin
            as_wr[d] = 1; as_wfall[d] = $realtime;
        end
    end
    always @(posedge we_n) begin
        for (int d = 0; d < 2; d++) if (as_wr[d]) async_write_end(d, $realtime);
    end
    always @(negedge oe_n) begin
        for (int d = 0; d < 2; d++) if (selected(d) && edges_low[d] == 0 && !cre) begin
            err($sformatf("die %0d: asynchronous array read at %h", d, as_adr[d]));
            if (as_lat[d] && as_adr[d] == 22'h3FFFFF) sw_reads[d]++;
            else sw_reads[d] = 0;
        end
    end
endmodule
