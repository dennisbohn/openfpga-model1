// SPDX-License-Identifier: GPL-3.0-or-later
//
// m1_eeset: the game's settings in its EEPROM image (2026-11-29; it took over m1_eefix's work). The I/O board's
// 93C46 is 32 words at BASE in the SDRAM (byte 4k+j of the image is [8j+7:8j] of word k). Every Model 1 game here
// keeps its test-menu settings there (found in MAME 2026-11-29, build/research_<game>/), each game with its own
// checksum. HOW the checksum goes and WHICH BYTES ARE WHICH SETTING is the game's business, not this circuit's:
// both come with the game, in its settings file (games/<set>/settings.json -> tools/settings.py ->
// <set>_settings.bin, data slot 6, also in the SDRAM at DEF - 16 words):
//   word 1   [7:0] the number of fields        [8] two blocks: the settings at 0x08-0x43 and a copy at 0x44-0x7F
//            [9] the checksum takes the bytes in file order (else pairwise swapped: 0B 0A 0D 0C ...)
//            [10] the game's shift register (the byte shifted in at the bottom, polynomial 1021 on the bit that
//                 leaves at the top; else CRC-16/XMODEM: the byte into the top)
//            [11] the checksum low byte first     [12] bytes 0x0A/0x0B are not in the checksum (a save counter)
//            [13] the file carries the game's own default image (words 16-47)   [31:16] the checksum's start
//   words 2-9 the fields: [6:0] the byte (0x0A..0x7F; two blocks: in block 1)  [15:8] the mask  [16] valid
//            [17] MONITOR  [18] invert (raw = value ^ mask)
// The checksum covers bytes 0x0A (or 0x0C) to the end of block 1 (0x7F, or 0x43 with two blocks) and sits in bytes
// 8-9. Found: Virtua Racing / Virtua Formula XMODEM from 0x0A; Virtua Fighter XMODEM from 0x0C; Wing War two blocks,
// shift register from 0x0DEB, file order, low byte first; Star Wars two blocks, shift register from 0x9758.
// A field is the WHOLE byte (the games use each setting byte as a table index and never mask it - a stray bit shows
// garbage or worse, research_vr): the value written is the menu's byte (inverted where the field says so); the mask
// only says which bits the menu's value has.
//
// The I/O board reads the chip only when it is reset, so the image is changed while the system is held in reset:
// at the start, and at the restart that follows a change in the core menu (run high; once until run goes low):
//   1. a saved EEPROM is taken over: the Pocket loads the save into the 32 words at STAGE; unless it is blank (FF:
//      a new save file) it is copied to BASE. (Until 2026-11-29 only a save beginning "ESAG" was taken: Wing War's
//      and Star Wars' settings were lost at every start.) ONCE A LOADING, at the first start (`taken`): the save
//      at STAGE stays as the Pocket loaded it, and until 2026-12-03 every restart copied it again - over what the
//      core menu and the game's test menu had set since. (The user, Virtua Racing started with Easy + Export:
//      Difficulty set to Normal, then Country to Japan - and the Difficulty was Easy again.)
//   2. if BASE is blank (no save, no image in the ROM set) and the file has the game's default image, that is
//      copied to BASE - what the game itself would make (Star Wars does not finish that write, research_swa);
//   3. if BASE is blank still, nothing more is done; else every field the core menu changed since the last start
//      (apply) is written, the MONITOR field gets `monitor` unless keep, every other field is READ into the menu's
//      value; if anything changed, the changed words and the checksum (and block 2) are written.
// While the game runs, its own writes of the EEPROM (the test menu's saves, seen on the bus: snoop) update the
// fields' values too: the EEPROM is what counts, the core menu follows it.
`default_nettype none

module m1_eeset #(
    parameter [25:2] BASE  = 24'h501000,          // byte 1404000: the EEPROM the I/O board reads
    parameter [25:2] STAGE = 24'h501400,          // byte 1405000: where the Pocket loads the save
    parameter [25:2] DEF   = 24'h501D10,          // byte 1407440: the settings file's word 16, the default image
    parameter int    NF    = 8
) (
    input  wire         clk,
    input  wire         run,
    output reg          done = 1'b0,
    input  wire         clear,                     // a game is being loaded: the table and the values are forgotten

    input  wire         tab_we,                    // the game's settings file, its word tab_k (1 and 2..9 here)
    input  wire [3:0]   tab_k,
    input  wire [31:0]  tab_data,

    input  wire         val_we,                    // the core menu sets field val_k (written at the next start)
    input  wire [2:0]   val_k,
    input  wire [7:0]   val_data,
    input  wire [2:0]   rd_k,                      // the core menu reads field rd_k back
    output wire [7:0]   rd_val,

    input  wire         monitor,                   // MONITOR for this start: 1 16:9 WIDE, 0 4:3 NORMAL
    input  wire         keep,                      // leave MONITOR as it is
    output wire         has_monitor,               // the game has a MONITOR field
    output reg          found_wide = 1'b0,         // MONITOR as found at the start
    output reg          mon_upd = 1'b0,            // the game itself changed MONITOR (one clock): mon_val
    output reg          mon_val = 1'b0,

    input  wire         snoop_we,                  // the game writes word snoop_k of its EEPROM
    input  wire [4:0]   snoop_k,
    input  wire [31:0]  snoop_d,
    input  wire [3:0]   snoop_m,

    output wire         job_valid,
    input  wire         job_ready,
    output wire         job_write,
    output wire [25:2]  job_addr,
    output wire [31:0]  job_wdata,
    input  wire         rd_valid,                  // a read word of this block
    input  wire [31:0]  rd_data
);
    // ---------------------------------------------------------------- the table and the values
    // (the byte, the mask and the invert bit of each field in a small memory: written once as the game loads, read
    // at the field being looked at)
    // (in block RAM since 2026-12-02 - an MLAB is a whole LAB, and the build was one LAB short: the fields are
    // looked at one a clock from field 0, so the word read is that of the next field, f_ra below)
    (* ramstyle = "M10K, no_rw_check" *) reg [15:0] f_tab [NF];
    reg  [NF-1:0] f_ok = '0, f_mon = '0, f_app = '0;
    reg  [7:0]  f_val  [NF];
    reg         c_two = 1'b0, c_ford = 1'b0, c_lfsr = 1'b0, c_le = 1'b0, c_skip = 1'b0, c_def = 1'b0;
    reg  [15:0] c_init = 16'd0;
    assign rd_val      = f_val[rd_k];
    assign has_monitor = |(f_ok & f_mon);

    // ---------------------------------------------------------------- the pass and the snoop
    localparam [3:0] S_IDLE = 4'd0, S_SRD = 4'd1, S_SWAIT = 4'd2, S_SWR = 4'd3, S_RD = 4'd4, S_WAIT = 4'd5,
                     S_FLD = 4'd6, S_CRC = 4'd7, S_WB = 4'd8, S_WR = 4'd9, S_DONE = 4'd10, S_SNOOP = 4'd11,
                     S_CPR = 4'd12, S_CPW = 4'd13, S_CPWAIT = 4'd14;
    reg  [3:0]  st = S_IDLE;
    reg  [4:0]  sk = 5'd0;                         // the word being copied (save, default image)
    reg         sdef = 1'b0;                       // ... from the default image (else from the save)
    reg  [4:0]  k = 5'd0;                          // the word
    reg  [31:0] w = 32'd0;                         // its contents (with the fields written)
    reg  [3:0]  wm = 4'd0;                         // the snoop: the bytes written
    reg  [2:0]  f = 3'd0;                          // the field being looked at
    reg  [1:0]  j = 2'd0;                          // the byte of the word in checksum order
    reg  [2:0]  bi = 3'd0;                         // its bit (the checksum takes one bit a clock, the highest first)
    reg  [15:0] crc = 16'd0;
    reg  [15:0] w2 = 16'd0;                        // bytes 0x0A, 0x0B as written (for the last write)
    reg         wchg = 1'b0;                       // this word changed
    reg         any = 1'b0;                        // a field was written in this pass
    reg         taken = 1'b0;                      // a pass was finished since the game was loaded: the save is in
    wire [4:0]  k_last = c_two ? 5'd16 : 5'd31;   // the last word the checksum covers

    assign job_valid = st == S_RD || st == S_WB || st == S_WR || st == S_SRD || st == S_SWR || st == S_CPR || st == S_CPW;
    assign job_write = st == S_WB || st == S_WR || st == S_SWR || st == S_CPW;
    assign job_addr  = st == S_SRD ? (sdef ? DEF : STAGE) + {19'd0, sk} : st == S_SWR ? BASE + {19'd0, sk} :
                       st == S_CPW ? BASE + {19'd0, k + 5'd15} :                 // two blocks: block 2 = block 1
                       BASE + {19'd0, st == S_WR ? 5'd2 : k};
    assign job_wdata = st == S_SWR ? w : st == S_CPW ? w :
                       st == S_WR ? (c_le ? {w2, crc[15:8], crc[7:0]} : {w2, crc[7:0], crc[15:8]}) : w;

    // the field f against the word k: its byte, and what the pass does with it
    wire [2:0]  f_ra   = (st == S_FLD || st == S_SNOOP) ? f + 3'd1 : 3'd0;     // (outside: field 0, where a look begins)
    reg  [15:0] f_t;
    always @(posedge clk) f_t <= f_tab[f_ra];
    wire [6:0]  f_off  = f_t[6:0];
    wire [7:0]  f_mask = f_t[15:8];
    wire        f_hit  = f_ok[f] && f_off[6:2] == k && (st != S_SNOOP || wm[f_off[1:0]]);
    wire [7:0]  f_byte = w[8*f_off[1:0] +: 8];
    wire [7:0]  f_imask = f_t[7] ? f_mask : 8'd0;      // (bit 7 of the table's byte field: invert)
    wire        f_wr   = st == S_FLD && (f_app[f] || (f_mon[f] && !keep));
    wire [7:0]  f_new  = f_mon[f] ? {7'd0, monitor} : f_val[f] ^ f_imask;          // the whole byte
    wire [7:0]  f_got  = (f_byte ^ f_imask) & f_mask;                              // the byte as the menu's value

    // the byte the checksum takes now: pairwise swapped (word 2: bytes 0x0B, 0x0A; the others their bytes 1, 0, 3,
    // 2) or in file order (word 2: 0x0A, 0x0B)
    wire [1:0]  bsel = c_ford ? ((k == 5'd2) ? {1'b1, j[0]} : j) : ((k == 5'd2) ? {1'b1, ~j[0]} : {j[1], ~j[0]});
    wire [7:0]  cb   = w[8*bsel +: 8];
    wire        cbit = cb[3'd7 - bi];
    // one bit: the games' shift register (the bit in at the bottom, 1021 on the bit that leaves) or CRC-16/XMODEM
    // (the bit against the top); bit by bit to keep the circuit small - a pass is a thousand clocks either way
    wire [15:0] crc_n = c_lfsr ? ({crc[14:0], cbit} ^ (crc[15] ? 16'h1021 : 16'd0))
                               : ({crc[14:0], 1'b0} ^ ((crc[15] ^ cbit) ? 16'h1021 : 16'd0));

    always @(posedge clk) begin
        mon_upd <= 1'b0;
        case (st)
        S_IDLE: if (run && !done) begin st <= taken ? S_RD : S_SRD; sdef <= 1'b0; sk <= 5'd0; k <= 5'd0; crc <= c_init; any <= 1'b0; end
        // a copy of 32 words to BASE: the save (if not blank), or the default image (BASE blank)
        S_SRD:  if (job_ready) st <= S_SWAIT;
        S_SWAIT: if (rd_valid) begin
            w <= rd_data;
            if (sk == 5'd0 && rd_data == 32'hFFFFFFFF) st <= S_RD;     // a blank save: as it is
            else st <= S_SWR;
        end
        S_SWR:  if (job_ready) begin
            if (sk == 5'd31) st <= S_RD;
            else begin sk <= sk + 5'd1; st <= S_SRD; end
        end
        S_RD:   if (job_ready) st <= S_WAIT;
        S_WAIT: if (rd_valid) begin
            w <= rd_data;
            if (k == 5'd0) begin
                if (rd_data != 32'hFFFFFFFF) begin k <= 5'd2; st <= S_RD; end
                else if (c_def && !sdef) begin sdef <= 1'b1; sk <= 5'd0; st <= S_SRD; end   // the default image
                else begin st <= S_DONE; done <= 1'b1; end                                   // blank: the game's
            end else begin
                f <= 3'd0; wchg <= 1'b0; st <= S_FLD;
            end
        end
        // the fields in this word, one a clock: written (apply, MONITOR) or read into the menu's value
        S_FLD, S_SNOOP: begin
            if (f_hit) begin
                if (f_wr) begin
                    w[8*f_off[1:0] +: 8] <= f_new;
                    if (f_new != f_byte) begin wchg <= 1'b1; any <= 1'b1; end
                    // (a change of the core menu's is finished with the checksum - and block 2 - even if its byte
                    // is there already: a pass cut short by another restart had written the word, not the
                    // checksum, and the next pass then found nothing to change. The Pocket's "Reset all to
                    // defaults" writes several entries in a row; found 2026-12-03 in tools/sim_eeset.sh, +cut.)
                    if (f_app[f]) any <= 1'b1;
                    if (f_mon[f]) begin found_wide <= f_byte[0]; mon_val <= f_new[0]; end
                end else begin
                    f_val[f] <= f_got;
                    if (f_mon[f]) begin
                        if (st == S_FLD) found_wide <= f_byte[0];
                        else if (f_byte[0] != mon_val) mon_upd <= 1'b1;
                        mon_val <= f_byte[0];
                    end
                end
            end
            f <= f + 3'd1;
            if (f == 3'(NF - 1)) begin
                if (st == S_SNOOP) st <= S_DONE;
                else begin j <= 2'd0; bi <= 3'd0; st <= S_CRC; end
            end
        end
        S_CRC: begin
            if (!(c_skip && k == 5'd2)) crc <= crc_n;
            bi <= bi + 3'd1;
            if (bi == 3'd7) j <= j + 2'd1;
            if (bi == 3'd7 && ((k == 5'd2 && j == 2'd1) || j == 2'd3)) begin
                if (k == 5'd2) w2 <= w[31:16];
                if (wchg && k != 5'd2) st <= S_WB;
                else if (k == k_last) begin
                    if (any) st <= S_WR;
                    else begin st <= S_DONE; done <= 1'b1; f_app <= '0; end
                end
                else begin k <= k + 5'd1; st <= S_RD; end
            end
        end
        S_WB:   if (job_ready) begin
            if (k == k_last) st <= S_WR;                 // (a word changed: so did the checksum)
            else begin k <= k + 5'd1; st <= S_RD; end
        end
        S_WR:   if (job_ready) begin
            if (c_two) begin k <= 5'd2; st <= S_CPR; end // block 1 to block 2
            else begin st <= S_DONE; done <= 1'b1; f_app <= '0; end
        end
        S_CPR:  if (job_ready) st <= S_CPWAIT;
        S_CPWAIT: if (rd_valid) begin w <= rd_data; st <= S_CPW; end
        S_CPW:  if (job_ready) begin
            if (k == 5'd16) begin st <= S_DONE; done <= 1'b1; f_app <= '0; end
            else begin k <= k + 5'd1; st <= S_CPR; end
        end
        // the game runs: its own writes of the EEPROM, taken as they come (the I/O board writes a word in hundreds of
        // clocks; a look at the fields takes eight)
        S_DONE: if (snoop_we) begin st <= S_SNOOP; k <= snoop_k; w <= snoop_d; wm <= snoop_m; f <= 3'd0; end
        default: st <= S_IDLE;
        endcase
        if (!run) begin st <= S_IDLE; done <= 1'b0; end      // (loading, or the restart: a new pass)

        // the table and the core menu's values
        if (tab_we && tab_k == 4'd1) begin
            c_two <= tab_data[8]; c_ford <= tab_data[9]; c_lfsr <= tab_data[10]; c_le <= tab_data[11];
            c_skip <= tab_data[12]; c_def <= tab_data[13]; c_init <= tab_data[31:16];
        end
        if (tab_we && tab_k >= 4'd2 && tab_k <= 4'd9) begin
            f_tab[3'(tab_k - 4'd2)] <= {tab_data[15:8], tab_data[18], tab_data[6:0]};
            f_ok[3'(tab_k - 4'd2)]  <= tab_data[16];
            f_mon[3'(tab_k - 4'd2)] <= tab_data[17];
        end
        // (the menu's values are the field's bytes already: tools/settings.py)
        if (val_we) begin f_val[val_k] <= val_data; f_app[val_k] <= 1'b1; end
        if (done) taken <= 1'b1;
        if (clear) begin f_ok <= '0; f_app <= '0; c_def <= 1'b0; taken <= 1'b0; end
    end
endmodule

`default_nettype wire
