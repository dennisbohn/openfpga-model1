// SPDX-License-Identifier: GPL-3.0-or-later
//
// psram_dps: one dynamic phase-shift step of one output counter of a Cyclone V altera_pll
// (pll_subtype "DPS") at a time, for the PSRAM test build: the chip clocks' phase is moved on
// the device instead of being rebuilt. Like core/src/fpga/core/pll_dps.v, with the counter
// chosen per step. A step is one eighth of a VCO period (168 ps at the 742.5 MHz VCO of the
// clk_74a PLL), 80 steps make one 74.25 MHz period. cntsel and updn are set first, phase_en
// is held for four scan clocks, then the PLL pulls phase_done low until the step is done.
`default_nettype none

module psram_dps (
    input  wire         clk,            // also the PLL's scanclk
    input  wire         step,           // one clock: make a step
    input  wire  [4:0]  counter,        // ... on this output counter
    input  wire         later,          // ... in this direction
    output wire         busy,

    output reg   [4:0]  cntsel = 5'd0,
    output reg          updn = 1'b0,
    output reg          phase_en = 1'b0,
    input  wire         phase_done
);
    localparam [2:0] S_IDLE = 3'd0, S_SET = 3'd1, S_EN = 3'd2, S_LOW = 3'd3, S_HIGH = 3'd4;
    reg  [2:0]  state = S_IDLE;
    reg  [9:0]  cnt = 10'd0;
    reg  [1:0]  done_s = 2'b11;

    assign busy = state != S_IDLE || step;

    always @(posedge clk) begin
        done_s <= {done_s[0], phase_done};
        cnt <= cnt + 10'd1;
        case (state)
        S_IDLE: if (step) begin cntsel <= counter; updn <= later; cnt <= 10'd0; state <= S_SET; end
        S_SET:  if (cnt == 10'd3) begin phase_en <= 1'b1; cnt <= 10'd0; state <= S_EN; end
        S_EN:   if (cnt == 10'd3) begin phase_en <= 1'b0; cnt <= 10'd0; state <= S_LOW; end
        S_LOW:  if (!done_s[1] || cnt == 10'd63) begin cnt <= 10'd0; state <= S_HIGH; end  // a step that never pulls it low ends anyway
        S_HIGH: if (done_s[1] || cnt == 10'd1023) state <= S_IDLE;
        default: state <= S_IDLE;
        endcase
    end
endmodule

`default_nettype wire
