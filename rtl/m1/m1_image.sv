// SPDX-License-Identifier: GPL-3.0-or-later
//
// m1_image: what the Pocket loads, on its way into the SDRAM, and the memory nobody loads.
//
// TWO WINDOWS of the bridge write the memory: 1000_0000 as it is (the saves, the rules, the description), and
// 1400_0000 the game's image (data slot 7, <game>.bin: the memory 000_0000 - 2BF_FFFF, made on a PC from the MAME
// set). The image leaves alone what comes from files of their own: the backup RAM (040_0000 - 040_FFFF, the .sav),
// the settings as loaded (140_5000, the .eep), the rules and tables (140_6000, 140_7000). So the order in which the
// Pocket loads the slots does not matter, and an image can never overwrite a save.
//
// THE IMAGE'S FILE has one of two forms, told apart by its first word; both give the same memory.
//   PLAIN (until 1.0.0): the 44 MB as they are.
//   PACKED (tools/build_roms.py, pack): half of the 44 MB is filling, and the Pocket takes about 35 seconds for them.
//     In pages of 64 KB, only those with something in them are in the file. Page 0 of the file is its head: "M1PK", and
//     from byte 1000 on 1,024 words (low byte first): bits 9-0 of word k are the memory page where the file's page k
//     goes; bits 11-10 of word p say what the memory's page p is filled with if it is not in the file: 0 nothing (it
//     is in the file, or none of the image's business), 1 zeros, 2 FF.
//
// FILLING, when the loading is over (reset_n has risen): the pages the head names, for a packed image; then, for
// both, the memory behind the image (2C0_0000 - 3FB_FFFF: the colour RAM, the light parameters, the polygon RAM ...),
// which is zero when MAME starts - the Pocket's SDRAM holds whatever was there, and the first 3D scenes came out as
// stripes. Not the last 256 KB: the game's description lies there. The system stays in reset until done; the copy of
// the polygon ROM into PSRAM 0 waits for low_done, when the image is whole. In all a packed image starts about a tenth
// of a second later than a plain one (sim/image/tb_image.sv, tools/sim_image.sh).
`default_nettype none

module m1_image (
    input  wire         clk,
    input  wire         reset_n,                    // low while the Pocket loads
    input  wire         ready,                      // the SDRAM is

    input  wire         bridge_wr,                  // (at least 88 clocks apart; the address stands well before)
    input  wire [31:0]  bridge_addr,
    input  wire [31:0]  bridge_wr_data,

    output reg          ld_valid = 1'b0,            // a loading write
    output reg  [25:2]  ld_addr,
    output reg  [31:0]  ld_data,
    input  wire         ld_take,

    output wire         clr_job,                    // a filling write
    output wire [25:2]  clr_addr,
    output reg          clr_ff = 1'b0,              // ... of FF (else 00)
    input  wire         clr_take,
    output wire         low_done,                   // the image's part of the memory is whole
    output reg          clr_done = 1'b0
);
  localparam [31:0] MAGIC = "M1PK";                 // (the file's first byte is in the word's top byte)
  wire        hit   = bridge_wr && bridge_addr[31:26] == 6'b000100;
  wire        img   = bridge_wr && bridge_addr[31:26] == 6'b000101;
  wire        head  = bridge_addr[25:16] == 10'd0;
  wire        first = head && bridge_addr[15:2] == 14'd0;
  wire        magic = bridge_wr_data == MAGIC;
  reg         packed_f = 1'b0;                      // the file being loaded (or loaded last) is a packed one

  // the head's table: read by the file's page while loading, by the memory's page while filling
  (* ramstyle = "M10K, no_rw_check" *) reg [11:0] map [0:1023];
  reg  [11:0] map_q;
  reg  [25:2] ca = 24'hB00000;                      // the filling's address
  always @(posedge clk) begin
    if (img && packed_f && head && bridge_addr[15:12] == 4'h1)
      map[bridge_addr[11:2]] <= {bridge_wr_data[19:16], bridge_wr_data[31:24]};
    map_q <= map[reset_n ? ca[25:16] : bridge_addr[25:16]];
  end

  // ------------------------------------------------------------------ loading
  wire [9:0]  page  = (img && packed_f && !head) ? map_q[9:0] : bridge_addr[25:16];
  wire [13:0] page4 = {page, bridge_addr[15:12]};
  wire        keep  = page == 10'h040 || page4 == 14'h1405 || page4 == 14'h1406 || page4 == 14'h1407;
  wire        body  = first ? !magic : !(packed_f && head);         // not the head of a packed file
  always @(posedge clk) begin
    if (img && first) packed_f <= magic;
    if (hit || (img && body && !keep)) begin
      ld_valid <= 1'b1;
      ld_addr  <= {page, bridge_addr[15:2]};
      ld_data  <= {bridge_wr_data[7:0], bridge_wr_data[15:8], bridge_wr_data[23:16], bridge_wr_data[31:24]};
    end else if (ld_take) ld_valid <= 1'b0;
  end

  // ------------------------------------------------------------------ filling
  localparam [1:0] F_LOOK = 2'd0, F_TELL = 2'd1, F_FILL = 2'd2;
  reg  [1:0]  fs = F_LOOK;
  wire        behind = ca[25:22] >= 4'hB;           // 2C0_0000 and on: zeros
  // (the pages with the backup RAM and with the settings are never filled, whatever the head says)
  wire        spare  = ca[25:16] == 10'h040 || ca[25:16] == 10'h140;
  assign      clr_job  = fs == F_FILL && !ld_valid && ready;
  assign      clr_addr = ca;
  assign      low_done = behind;
  always @(posedge clk) begin
    case (fs)
    F_LOOK: fs <= F_TELL;                           // the table's word for this page is read
    F_TELL: begin
      clr_ff <= !behind && map_q[11];
      if (behind || (map_q[11:10] != 2'd0 && !spare)) fs <= F_FILL;
      else begin ca[25:16] <= ca[25:16] + 10'd1; fs <= F_LOOK; end
    end
    F_FILL: if (clr_take) begin
      ca <= ca + 24'd1;
      if (&ca[15:2]) begin
        fs <= F_LOOK;
        if (ca[25:16] == 10'h3FB) begin clr_done <= 1'b1; fs <= 2'd3; end
      end
    end
    default: ;                                      // done
    endcase
    if (!reset_n) begin fs <= F_LOOK; clr_done <= 1'b0; ca <= packed_f ? 24'd0 : 24'hB00000; end
  end
endmodule

`default_nettype wire
