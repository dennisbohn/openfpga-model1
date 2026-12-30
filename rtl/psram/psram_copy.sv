// SPDX-License-Identifier: GPL-3.0-or-later
//
// psram_copy: copies a region of the SDRAM into a PSRAM chip, for the Model 1 core's polygon
// ROM (rtl/m1/m1_pocket.sv): the APF loads the memory image into the SDRAM, and image bytes
// 1C00000-2BFFFFF (16 MB) are then copied to PSRAM 0 from its offset 0, before the system
// leaves reset. Block by block: eight line reads (8 words each) from the SDRAM into a 64-word
// buffer, then one 64-word burst write into the PSRAM (psram_burst's request interface), whose
// words come from the buffer. One block takes about 280 clocks; 65,536 blocks about a quarter
// of a second.
//
// run high starts it (or lets it go on); run low stops it at once and clears done, so the
// next rise copies everything again. The caller keeps run low while the SDRAM is not ready or
// still being loaded; the PSRAM request waits by itself until psram_burst is configured. Only
// read words with rd_mine (the caller checks the job tag) belong to the copy. done rises when
// the PSRAM has finished the last block. (Until 2026-12-30 the whole region was read back then,
// for two sums the test builds showed: an eighth of a second of every start.)
`default_nettype none

module psram_copy #(
    parameter logic [25:2] SRC    = 24'h700000,     // first SDRAM word (byte 1C00000)
    parameter int          BLOCKS = 65536           // 64-word blocks (16 MB)
) (
    input  wire         clk,
    input  wire         run,
    output reg          done = 1'b0,

    output wire         job_valid,      // SDRAM line read
    input  wire         job_ready,
    output wire [25:2]  job_addr,
    input  wire         rd_mine,        // a read word of this copy
    input  wire  [31:0] rd_data,

    output reg          req_valid = 1'b0,   // PSRAM write of one block
    input  wire         req_ready,
    output wire [21:0]  req_addr,
    output wire  [6:0]  req_len,
    input  wire         wd_take,
    output reg   [31:0] wdata = 32'd0
);
    localparam [2:0] C_IDLE = 3'd0, C_READ = 3'd1, C_WRITE = 3'd2, C_LAST = 3'd3, C_DONE = 3'd4;
    reg  [2:0]  st = C_IDLE;
    reg  [15:0] blk = 16'd0;
    reg  [3:0]  ln = 4'd0;              // line reads issued in this block
    reg  [6:0]  got = 7'd0;             // words back
    reg  [5:0]  wi = 6'd0;              // the word the PSRAM takes next
    reg  [31:0] buffer [0:63];

    assign job_valid = st == C_READ && !ln[3];
    assign job_addr  = SRC + {8'd0, blk, ln[2:0], 3'd0};
    assign req_addr  = {blk, 6'd0};
    assign req_len   = 7'd64;

    always @(posedge clk) begin
        // the buffer: written in order as the words come, read ahead for the PSRAM
        if (st == C_READ && rd_mine && !got[6]) begin
            buffer[got[5:0]] <= rd_data;
            got <= got + 7'd1;
        end
        wdata <= buffer[wd_take ? wi + 6'd1 : wi];

        case (st)
        C_IDLE: if (run) begin
            st <= C_READ; blk <= 16'd0; ln <= 4'd0; got <= 7'd0;
        end
        C_READ: begin
            if (job_valid && job_ready) ln <= ln + 4'd1;
            if (got[6]) begin st <= C_WRITE; req_valid <= 1'b1; wi <= 6'd0; end
        end
        C_WRITE: begin
            if (req_valid && req_ready) req_valid <= 1'b0;
            if (wd_take) begin
                wi <= wi + 6'd1;
                if (wi == 6'd63) begin
                    ln <= 4'd0; got <= 7'd0;
                    if (blk == 16'(BLOCKS - 1)) st <= C_LAST;
                    else begin st <= C_READ; blk <= blk + 16'd1; end
                end
            end
        end
        C_LAST: if (req_ready) begin st <= C_DONE; done <= 1'b1; end
        default: ;
        endcase

        if (!run) begin st <= C_IDLE; done <= 1'b0; req_valid <= 1'b0; end
    end
endmodule

`default_nettype wire
