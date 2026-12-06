// SPDX-License-Identifier: GPL-3.0-or-later
//
// psram_tester: drives one psram_burst through a test pass and counts the words it reads wrong
// (the PSRAM test build, rtl/psram/psram_test.sv). A pass over a region of the chip:
//   0  write it in 64-word bursts, pattern P
//   1  read it back in 64-word bursts, check P
//   2  write it in bursts of random length (1..64, never across a row), pattern Q
//   3  read it word by word (single-word requests), check Q
//   4  read it in bursts of random length, check Q
// The region is the whole chip (4M words, long = 1) or the first SHORT/2 words of each die
// (long = 0, a cell of the phase/capture sweep); a LONG_LOG2 below 22 (simulation) also splits
// the long region over both dies. The patterns are a hash of the address and a
// seed; P and Q differ, and the caller changes the seed every pass, so stale data shows.
// Requests go out back to back; every phase waits until its last word is written or checked.
`default_nettype none

module psram_tester #(
    parameter int SHORT_LOG2 = 16,      // words of a short pass, log2 (half on each die)
    parameter int LONG_LOG2  = 22       // words of a long pass (22: the whole chip)
) (
    input  wire         clk,
    input  wire         start,          // one clock: begin a pass (also restarts one under way)
    input  wire         long,
    input  wire  [31:0] seed,
    output reg          busy = 1'b0,
    output reg          done = 1'b0,    // one clock at the end of a pass
    output reg   [31:0] errors = 32'd0, // wrong words in this pass (saturates)
    output reg          bad_seen = 1'b0,// the first wrong word of the pass:
    output reg   [21:0] bad_addr = 22'd0,
    output reg   [31:0] bad_want = 32'd0,
    output reg   [31:0] bad_got = 32'd0,
    output reg   [2:0]  phase = 3'd0,

    output reg          req_valid = 1'b0,
    input  wire         req_ready,
    output reg          req_write = 1'b0,
    output reg   [21:0] req_addr = 22'd0,
    output reg   [6:0]  req_len = 7'd1,
    input  wire         wd_take,
    output reg   [31:0] wdata = 32'd0,
    input  wire         rd_valid,
    input  wire  [31:0] rd_data
);
    // the pattern of a word
    function automatic [31:0] pat(input [21:0] a, input [31:0] s);
        reg [31:0] x;
        begin
            x = {a[9:0], a} ^ s;
            x = x ^ {x[18:0], 13'd0};
            x = x ^ {17'd0, x[31:17]};
            x = x ^ {x[26:0], 5'd0};
            pat = x;
        end
    endfunction

    reg  [22:0] nw = 23'd0;             // words in the region
    // region index -> chip word address: the low half of the region on die 0, the high on die 1
    localparam [21:0] SMASK = (22'd1 << (SHORT_LOG2 - 1)) - 22'd1;
    localparam [21:0] LMASK = (22'd1 << (LONG_LOG2 - 1)) - 22'd1;
    function automatic [21:0] amap(input [22:0] i, input lg);
        amap = lg ? ((i[21:0] & LMASK) | {i[LONG_LOG2-1], 21'd0})
                  : ((i[21:0] & SMASK) | {i[SHORT_LOG2-1], 21'd0});
    endfunction

    reg         lg = 1'b0;
    reg  [31:0] sp = 32'd0, sq = 32'd0; // seeds of P and Q
    reg  [22:0] qi = 23'd0;             // next request's first word
    reg  [22:0] wi = 23'd0;             // next word to write
    reg  [22:0] ci = 23'd0;             // next word to check
    reg  [15:0] lfsr = 16'hACE1;
    reg  [31:0] want = 32'd0;           // the word the next read must return
    reg         issuing = 1'b0;

    wire        wr_ph   = phase == 3'd0 || phase == 3'd2;
    wire [31:0] ph_seed = (phase == 3'd0 || phase == 3'd1) ? sp : sq;
    wire [22:0] left    = nw - qi;
    wire [6:0]  to_row  = 7'd64 - {1'b0, qi[5:0]};
    wire [6:0]  rnd_len = {1'b0, lfsr[5:0]} + 7'd1;
    wire [6:0]  len0    = phase == 3'd3 ? 7'd1 : (phase == 3'd2 || phase == 3'd4) ? rnd_len : 7'd64;
    wire [6:0]  len1    = len0 > to_row ? to_row : len0;
    wire [6:0]  len     = {16'd0, len1} > left ? left[6:0] : len1;
    wire        ph_end  = !issuing && !req_valid && (wr_ph ? wi == nw : ci == nw);

    always @(posedge clk) begin
        done <= 1'b0;

        // the next request, one clock after the last was taken
        if (req_valid && req_ready) begin
            req_valid <= 1'b0;
            qi <= qi + {16'd0, req_len};
            lfsr <= {1'b0, lfsr[15:1]} ^ (lfsr[0] ? 16'hB400 : 16'h0000);
        end else if (busy && issuing && !req_valid) begin
            if (qi == nw) issuing <= 1'b0;
            else begin
                req_valid <= 1'b1;
                req_write <= wr_ph;
                req_addr  <= amap(qi, lg);
                req_len   <= len;
            end
        end

        // write data: the word for wi stands on wdata until it is taken
        if (wd_take) begin
            wi <= wi + 23'd1;
            wdata <= pat(amap(wi + 23'd1, lg), ph_seed);
        end

        // read data
        if (rd_valid) begin
            ci <= ci + 23'd1;
            want <= pat(amap(ci + 23'd1, lg), ph_seed);
            if (rd_data != want) begin
                if (errors != 32'hFFFFFFFF) errors <= errors + 32'd1;
                if (!bad_seen) begin
                    bad_seen <= 1'b1; bad_addr <= amap(ci, lg); bad_want <= want; bad_got <= rd_data;
                end
            end
        end

        // next phase
        if (busy && ph_end) begin
            if (phase == 3'd4) begin busy <= 1'b0; done <= 1'b1; end
            else begin
                phase <= phase + 3'd1;
                qi <= 23'd0; wi <= 23'd0; ci <= 23'd0; issuing <= 1'b1;
                wdata <= pat(amap(23'd0, lg), phase == 3'd1 ? sq : ph_seed);
                want  <= pat(amap(23'd0, lg), phase == 3'd1 ? sq : ph_seed);
            end
        end

        if (start) begin
            busy <= 1'b1; lg <= long; phase <= 3'd0; issuing <= 1'b1; req_valid <= 1'b0;
            nw <= long ? 23'(1 << LONG_LOG2) : 23'(1 << SHORT_LOG2);
            sp <= seed; sq <= {seed[15:0], seed[31:16]} ^ 32'hA5A55A5A;
            qi <= 23'd0; wi <= 23'd0; ci <= 23'd0;
            errors <= 32'd0; bad_seen <= 1'b0;
            wdata <= pat(amap(23'd0, long), seed);
            want  <= pat(amap(23'd0, long), seed);
        end
    end
endmodule

`default_nettype wire
