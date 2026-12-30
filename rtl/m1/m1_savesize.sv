// SPDX-License-Identifier: GPL-3.0-or-later
//
// m1_savesize: makes the Pocket write a game's save files even when the card has none yet.
//
// On Quit the Pocket reads each nonvolatile slot's size from the core's data slot table (core_bridge_cmd, bridge
// F800_2000: per slot of core/data.json, in its order, the ID and then the size) and writes a file of that size; it
// makes the file, and its folder, where there is none. A slot whose file was not there is entered with size 0 while
// the game loads, and "Skipping readback because the slot's reported size ... is 0" is all that happens then (the
// Pocket's log, 2026-12-30). So the core enters the sizes itself. The memory of a missing save is no matter: the
// Pocket fills it with FF (bit 5 of the slot's parameters), as an erased EEPROM and a blank battery RAM.
//
// WHEN: once after each Reset Exit (reset_n rising). The Pocket enters its own sizes while it loads, the sizes of an
// instance JSON's "memory_writes" even before that - both too early; Reset Exit comes after the last of them, and
// again after every other game loaded from the core's menu. A game left before that has nothing to save.
// Not all the time: the Pocket reads the table through the RAM's other port.
//
// An existing save has these sizes already: nothing changes for it.
module m1_savesize #(
    parameter [9:0]  IDX_A = 10'd1,             // the slots' places in core/data.json (not their IDs)
    parameter [9:0]  IDX_B = 10'd2,
    parameter [31:0] SIZE_A = 32'd128,          // Settings (the EEPROM)
    parameter [31:0] SIZE_B = 32'd65536         // Backup RAM
) (
    input  wire         clk,                    // clk_74a, the table's port A
    input  wire         reset_n,                // from core_bridge_cmd: low from Reset Enter to Reset Exit
    output wire [9:0]   dt_addr,
    output wire         dt_we,
    output wire [31:0]  dt_data
);
  reg [1:0] n = 2'd0;                           // 0: loading, 1 and 2: a size each, 3: done
  always @(posedge clk) n <= !reset_n ? 2'd0 : (n == 2'd3) ? 2'd3 : n + 2'd1;

  assign dt_we   = n[0] ^ n[1];
  assign dt_addr = n[1] ? {IDX_B[8:0], 1'b1} : {IDX_A[8:0], 1'b1};
  assign dt_data = n[1] ? SIZE_B : SIZE_A;
endmodule
