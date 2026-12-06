// SPDX-License-Identifier: GPL-3.0-or-later
//
// m1_sndrom: the sound board's program in the Pocket's SRAM (AS6C2016-55, 128K x 16,
// asynchronous), so that the 68000's fetches do not stand in the V60's way at the SDRAM
// (rtl/m1/m1_sys.sv). On the board's clock (40 MHz, 25 ns).
//
// After the reset the program's 64K words, or 128K with `big` (two ROMs of 128 KB), are copied from the system's memory into the SRAM
// (through m1_sys's path for the board's reads: ld_req/ld_addr/ld_ack/ld_data), then read back
// and summed: `ok` says the sums of both passes are equal. `ready` rises after that; the
// sound board is held in reset until then (about 0.2 s). From then on a rom_req is answered
// from the SRAM.
//
// An access takes four clocks (100 ns): the address (and a write's data) leave their registers
// with the first, /WE is low in the second and third (50 ns; the part wants 45), a read's data
// is taken with the fourth (75 ns after the address; the part gives it after 55).
`default_nettype none

module m1_sndrom (
    input  wire         clk,
    input  wire         rst_n,
    input  wire         big,                // two ROMs (128K words) instead of one (64K)
    output reg          ready = 1'b0,
    output reg          ok = 1'b0,

    // the board's program reads
    input  wire         rom_req,
    input  wire [17:1]  rom_addr,
    output reg          rom_ack = 1'b0,
    output reg  [15:0]  rom_data = 16'd0,

    // the copy's reads of the system's memory
    output reg          ld_req = 1'b0,
    output reg  [17:1]  ld_addr = 17'd0,
    input  wire         ld_ack,
    input  wire [15:0]  ld_data,

    // the SRAM's pins
    output reg  [16:0]  sram_a = 17'd0,
    output reg  [15:0]  sram_dq_out = 16'd0,
    output reg          sram_dq_oe = 1'b0,
    input  wire [15:0]  sram_dq_in,
    output reg          sram_oe_n = 1'b1,
    output reg          sram_we_n = 1'b1
);
    localparam [2:0] S_LREQ = 3'd0, S_LWAIT = 3'd1, S_ACC = 3'd2, S_VNEXT = 3'd3, S_IDLE = 3'd4, S_GAP = 3'd5;
    reg [2:0]  st = S_LREQ;
    reg [1:0]  ph = 2'd0;                  // the access's clock
    reg        wr = 1'b0, verify = 1'b0;
    reg [15:0] din = 16'd0;                // the pins' data, registered
    reg [31:0] sum_w = 32'd0, sum_r = 32'd0;
    wire [17:1] last = big ? 17'h1FFFF : 17'h0FFFF;

    always @(posedge clk) begin
        rom_ack <= 1'b0;
        din <= sram_dq_in;
        if (!rst_n) begin
            st <= S_LREQ; ready <= 1'b0; ok <= 1'b0; ld_req <= 1'b0; ld_addr <= 17'd0; verify <= 1'b0;
            sum_w <= 32'd0; sum_r <= 32'd0; ph <= 2'd0;
            sram_oe_n <= 1'b1; sram_we_n <= 1'b1; sram_dq_oe <= 1'b0;
        end else case (st)
        // ---- the copy: a word from the system's memory ...
        S_LREQ: begin ld_req <= 1'b1; st <= S_LWAIT; end
        S_LWAIT: if (ld_ack) begin
            ld_req <= 1'b0;
            sram_a <= ld_addr; sram_dq_out <= ld_data; sram_dq_oe <= 1'b1; sram_oe_n <= 1'b1;
            sum_w <= sum_w + {16'd0, ld_data};
            wr <= 1'b1; ph <= 2'd0; st <= S_ACC;
        end
        // ---- an access of the SRAM (the address is out since the clock before)
        S_ACC: begin
            ph <= ph + 2'd1;
            if (wr) begin
                sram_we_n <= !(ph == 2'd0 || ph == 2'd1);
                if (ph == 2'd3) begin
                    sram_dq_oe <= 1'b0;
                    if (ld_addr == last) begin
                        // ... then all of it read back
                        verify <= 1'b1; wr <= 1'b0; ld_addr <= 17'd0;
                        sram_a <= 17'd0; sram_oe_n <= 1'b0; ph <= 2'd0; st <= S_ACC;
                    end else begin ld_addr <= ld_addr + 17'd1; st <= S_LREQ; end
                end
            end else if (ph == 2'd3) begin
                // (din holds the pins of the clock before: 75 ns after the address)
                if (verify) begin sum_r <= sum_r + {16'd0, din}; st <= S_VNEXT; end
                else begin rom_data <= din; rom_ack <= 1'b1; st <= S_GAP; end
            end
        end
        S_VNEXT: begin
            if (ld_addr == last) begin
                verify <= 1'b0; ready <= 1'b1; ok <= sum_r == sum_w; st <= S_IDLE;
            end else begin
                ld_addr <= ld_addr + 17'd1; sram_a <= ld_addr + 17'd1; ph <= 2'd0; st <= S_ACC;
            end
        end
        // ---- the board's reads
        S_IDLE: if (rom_req) begin
            sram_a <= rom_addr; sram_oe_n <= 1'b0; wr <= 1'b0; ph <= 2'd0; st <= S_ACC;
        end
        // the board takes its request away with the ack
        S_GAP: if (!rom_req) st <= S_IDLE;
        default: st <= S_IDLE;
        endcase
    end
endmodule

`default_nettype wire
