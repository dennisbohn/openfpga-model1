// SPDX-License-Identifier: GPL-3.0-or-later
//
// m1_sys: the Sega Model 1 main board around v60u, as far as stage 1 goes: the V60 with its
// memory map, the interrupt logic, the display list control register, the dual-port RAM to
// the I/O board and that board's Z80, the coprocessor (TGP) with its registers, the 2D
// layer and the sound board. No 3D.
//
// One clock, the Pocket's 74.25 MHz, for everything but the coprocessor and the sound board,
// which have their own (40 MHz; the MiSTer modules do not make 74.25). The two clocks are not
// related: every signal between them is a level that is held until the other side has
// answered, and goes through two flip-flops. The dot clock is a fifth of it (14.85 MHz instead of
// the board's 16 MHz); the frame keeps its 57.5 Hz by a shorter blanking (632 x 408 dots
// instead of 656 x 424, the picture is 496 x 384 as on the board).
//
// MEMORY. Everything large is in one memory of 32-bit words behind the job port (the
// Pocket's SDRAM), laid out as MAME lays out the V60's ROM region, with the RAMs at their
// addresses in between:
//   000_0000 - 0FF_FFFF   the V60's address space: ROMs (200000 program, FC0000/FE0000 boot)
//                         and RAMs (400000 backup, 500000 work, 600000 display lists,
//                         780000 characters, 910000 colour table)
//   100_0000 - 13F_FFFF   the data ROMs that the bank register maps to 100000
//   140_0000 - 140_3FFF   the I/O board's firmware, 140_4000 its EEPROM (64 words)
//   141_0000 - 141_1FFF   the coprocessor's program (copied into its program RAM at the start)
//   144_0000 - 147_FFFF   the coprocessor's math tables, 160_0000 - 17F_FFFF its data ROM
//   142_0000 - 143_FFFF   the sound board's 68000 program, 148_0000 - 149_FFFF its second ROM
//   180_0000 - 19F_FFFF   the samples of its first MultiPCM, 1A0_0000 - 1BF_FFFF of the second;
//                         a game with 4 MB each: the second halves at 0A0_0000 and 0C0_0000
// Five users take turns: the picture's character fetch first, then the coprocessor, the
// sound board, the V60 and the I/O board. On chip are the dual-port RAM and what the picture reads of the tile RAM and the palette (the V60's copies are in the memory at 700000 and 900000); the coprocessor's RAM is at 141_8000 - 141_FFFF.
//
// DEVICES. v60u's bus moves aligned 32-bit words with byte enables. The board's devices are
// 16 bits wide and some act on a read (the coprocessor's FIFO, its RAM pointer), so a word
// that is not memory is done as its two halves, low address first, and only the halves that
// have a byte enabled.
//
// What a read of nothing returns is MAME's value (zero), because v60u was checked against
// MAME; so is the dual-port RAM's upper byte.
//
// The 2D layer (m1_video), the I/O board (m1_ioz80 with the TV80), the coprocessor (m1_tgp),
// its registers (m1_copro_if), the V60's serial port to the sound board (m1_sound_usart) and
// the sound board (m2_sound_board with fx68k and jt12; here m2_sound_board_pair, whose two MultiPCM are one m1_mpcm_pair) are the MiSTer core's modules (alphanu1/sega-model1-mister, GPL-3.0).
module m1_sys #(
    parameter bit SND_SRAM = 1'b0,      // the sound board's program in the SRAM (m1_sndrom)
    parameter int IO_CEN_NUM = 16,      // the I/O board's Z80 runs at 4 MHz:
    parameter int IO_CEN_DEN = 297,     // 16/297 of 74.25 MHz
    parameter bit SOUND = 1'b1,         // the sound board (0: a test build without it)
    parameter bit DSB   = 1'b1,         // the music board (rtl/dsb/m1_dsb.sv; needs the I/O board with z80u)
    parameter bit G3D   = 1'b1          // the 3D layer
) (
    input  logic        clk,
    input  logic        rst,            // held while the memory is being loaded
    input  logic        rst_vt,         // the picture's timing alone (hsync, vsync, blankings): NOT held while a
                                        // game is loaded - the picture is black then, but it goes on (m1_video)
    input  logic        clk_40,         // the sound board's clock
    input  logic        clk_tgp,        // the coprocessor's clock (the Pocket: clk_40)

    // (Until 2026-11-28 there was a boot mode here, in which the V60 ran the Pocket's loader. A game now comes
    // as its finished memory image, loaded by the Pocket itself.)
    input  logic        vclr,           // a game is being loaded: the picture's memories on the chip are cleared
    input  logic        snd_big,        // the game has two sound program ROMs and 4 MB of samples a chip
    input  logic        io2,            // the game has the second I/O board (Wing War; m1_ioz80_u io2)
    input  logic        g3d_p0free,     // the game's polygon ROM is 12 MB at most: the 3D layer uses PSRAM 0's last
                                        // 4 MB (g3d_mem)
    input  logic        dsb_on,         // the game has the music board (rtl/dsb/m1_dsb.sv: its Z80 program at
                                        // 14A_0000, RAM at 14A_8000, the MPEG stream at 280_0000)

    // memory jobs: a job is taken in the clock where valid and ready are both high; a read
    // answers later with rvalid, the data and the tag of its job
    output logic        mem_valid,
    input  logic        mem_ready,
    output logic        mem_write,
    output logic [25:2] mem_addr,
    output logic [31:0] mem_wdata,
    output logic [3:0]  mem_mask,
    output logic [2:0]  mem_tag,
    input  logic        mem_rvalid,
    input  logic [31:0] mem_rdata,
    input  logic [2:0]  mem_rtag,

    // the picture: one dot per ce_pix
    output logic        ce_pix,
    // lines of 607 dots instead of 632: 59.96 pictures a second instead of 57.59, for a display
    // that only does 60 (the Dock). The game then runs 4 % faster than the board's.
    input  logic        fast60,
    input  logic        vb_hold_off,    // (test builds) the blanking interrupt is not held back for string instructions
    output logic        dbg_vbhold,     // the blanking interrupt is held back from this clock on (a pulse)
    output logic [23:0] vid_rgb,
    output logic        vid_hs,
    output logic        vid_vs,
    output logic        vid_hb,
    output logic        vid_vb,

    // controls, as the I/O board's ports see them (switches are low when pressed)
    input  logic [7:0]  in0,
    input  logic [7:0]  in1,
    input  logic [7:0]  in2,            // (player 2 of a game with sticks: Virtua Fighter)
    input  logic [7:0]  adc_wheel,
    input  logic [7:0]  adc_accel,
    input  logic [7:0]  adc_brake,
    // (the names are Virtua Racing's; they are the I/O board's ADC channels 0-2) channel 3, and
    // channels 4 and 5 of the board's second set (6 and 7 read FF, as MAME's unbound inputs)
    input  logic [7:0]  adc3,
    input  logic [7:0]  adc4,
    input  logic [7:0]  adc5,

    // sound, on clk_40: a new pair whenever the board has one
    output logic signed [15:0] snd_l,
    output logic signed [15:0] snd_r,
    input  logic             au_take,       // the output wants a pair (a pulse on clk_40): snd_l, snd_r follow within 12 clocks

    // the 3D layer's two PSRAMs (rtl/psram/psram_burst.sv on the Pocket's side): 0 the polygon
    // ROM, 1 the 3D work area
    output logic [1:0]       p_valid,
    input  logic [1:0]       p_ready,
    output logic [1:0]       p_write,
    output logic [1:0][21:0] p_addr,
    output logic [1:0][6:0]  p_len,
    output logic [1:0][3:0]  p_bskip,
    input  logic [1:0]       p_take,
    output logic [1:0][31:0] p_wdata,
    input  logic [1:0]       p_rvalid,
    input  logic [1:0][31:0] p_rdata,
    output logic [15:0]      g3d_pictures,  // pictures the 3D layer finished
    output logic [2:0]       g3d_flags,     // {a row was late, the span area ran out, busy}
    output logic [14:0]      g3d_dbg,       // g3d_top's sequencer state (the diagnostic strip)
    output logic [23:0]      g3d_work,      // clocks the last finished picture took (g3d_top)
    output logic             g3d_work_valid,
    output logic [23:0]      g3d_budget,
    // the SRAM (SND_SRAM), on clk_40
    output logic [16:0]      sram_a,
    output logic [15:0]      sram_dq_out,
    output logic             sram_dq_oe,
    input  logic [15:0]      sram_dq_in,
    output logic             sram_oe_n,
    output logic             sram_we_n,
    output logic             snd_rom_ok,    // the copy in the SRAM read back equal
    output logic             g3d_missed,    // a picture missed its vd
    output logic             g3d_taken,     // the display took a new picture
    output logic             g3d_vbrst,     // an early picture was made again at its vb
    output logic             g3d_spec,      // a speculative start
    output logic             tgp_cmd,       // the V60 writes the coprocessor's FIFO (a pulse a half word)
    output logic             io_init,       // the V60 sets up the I/O board: the game starts (a pulse)

`ifdef M1_EXT_BUS
    input  logic        ext_req, ext_we, ext_io,
    input  logic [29:0] ext_addr,
    input  logic [3:0]  ext_be,
    input  logic [31:0] ext_wdata,
    output logic        ext_ack, ext_ready,
    output logic [31:0] ext_rdata,
`endif
    output logic [31:0] dbg_pc,
    output logic        dbg_trap
);
  localparam logic [2:0] T_VID = 3'd0, T_CPU = 3'd1, T_IOB = 3'd2, T_TGP = 3'd3, T_SND = 3'd4, T_3D = 3'd5;
  wire rst_n = ~rst;

  // ------------------------------------------------------------------ the V60
  logic        bus_req, bus_we, bus_io, bus_code, bus_ack;
  logic [29:0] bus_addr;
  logic [3:0]  bus_be;
  logic [31:0] bus_wdata, bus_rdata;
  logic        irq, irq_ack;
  logic [7:0]  irq_vec;

  logic boot_done;               // the coprocessor's program is in its RAM
  logic str_busy;                // the V60 is in a string instruction
`ifdef M1_EXT_BUS
  // (simulation only: sim/tgp/tb_tgp_replay.sv drives the V60's bus itself, to replay MAME's
  // accesses to the coprocessor)
  assign bus_req = ext_req; assign bus_we = ext_we; assign bus_addr = ext_addr; assign bus_be = ext_be;
  assign bus_io = ext_io; assign bus_code = 1'b0; assign bus_wdata = ext_wdata;
  assign ext_ack = bus_ack; assign ext_rdata = bus_rdata; assign ext_ready = boot_done;
  assign irq_ack = 1'b0; assign dbg_pc = '0; assign dbg_trap = 1'b0;
  assign str_busy = 1'b0;
`else
  v60u cpu (
    .clk, .rst(rst || !boot_done), .bus_req, .bus_we, .bus_addr, .bus_be, .bus_io, .bus_code, .bus_wdata,
    .bus_ack, .bus_rdata, .irq, .irq_vec, .irq_ack, .dbg_pc, .dbg_trap, .str_busy
  );
`endif

  wire [23:0] ca = {bus_addr[21:0], 2'b00};
  wire in_rom = ca[23:20] <= 4'h2 || ca[23:19] == 5'b11111;            // 000000-2FFFFF, F80000-FFFFFF
  wire in_ram = ca[23:16] == 8'h40 || ca[23:18] == 6'b010100 ||        // 400000-40FFFF, 500000-53FFFF
                ca[23:17] == 7'b0110000 || ca[23:19] == 5'b01111 ||    // 600000-61FFFF, 780000-7FFFFF
                (ca[23:16] == 8'h91 && ca[15:14] != 2'b11) ||          // 910000-91BFFF
                ca[23:16] == 8'h70 || ca[23:14] == 10'b1001_0000_00;   // 700000-70FFFF tile RAM, 900000-903FFF
                // palette: the V60's copies (2026-11-22); what the picture reads of them is on the chip as well
  wire in_mem = !bus_io && (in_rom || in_ram);
  logic [2:0] rom_bank;
  wire [25:2] cpu_maddr = (ca[23:20] == 4'h1) ? {2'b01, 1'b0, rom_bank, ca[19:2]} : {2'b00, ca[23:2]};

  // ------------------------------------------------------------------ the bus
  typedef enum logic [2:0] {S_IDLE, S_MEM, S_DEV, S_DEVW, S_COP, S_COPR} st_t;
  st_t         st;
  logic        half;             // which half of the word the device access is at
  logic        c_wait;           // the V60's read is on its way
  wire [23:0]  da     = {ca[23:2], half, 1'b0};
  wire [1:0]   d_be   = half ? bus_be[3:2] : bus_be[1:0];
  wire [15:0]  d_wd   = half ? bus_wdata[31:16] : bus_wdata[15:0];
  wire         d_stb  = st == S_DEV;
  wire         d_wr   = d_stb && bus_we;

  // TILE RAM AND PALETTE: the V60 reads and writes them in the memory (in_ram). Each write is repeated
  // here as its two halves, a clock and two clocks after the memory took it (vw_*: the half's address,
  // byte enables, data), for the parts on the chip: the picture's tile RAM and palette, the 3D layer's
  // palette copy, the recorder.
  logic        vw0, vw1, vw_tile, vw_v;
  logic [15:1] vw_a;
  logic [3:0]  vw_be4;
  logic [31:0] vw_d32;
  logic [1:0]  vw_be;
  logic [15:0] vw_wd;
  // While a game is being loaded (vclr; the system is in reset then) these copies are written with zeros, the
  // tile RAM's 32,768 words and then the palette's 8,192: a game chosen from inside the core starts without
  // the FPGA being configured again, and the image brings only the copies in the memory - what the new game
  // does not write would show the game before (review 2026-11-26).
  logic [15:0] vz;                       // [15] the palette's turn, then the word; all ones: done
  wire         vz_run = vclr && vz != 16'hFFFF;
  always_ff @(posedge clk) begin
    if (!vclr) vz <= 16'd0;
    else if (vz_run) vz <= (vz == 16'h9FFF) ? 16'hFFFF : vz + 16'd1;
  end
  always_ff @(posedge clk) begin
    vw0 <= !rst && take_cpu && bus_we && (ca[23:16] == 8'h70 || ca[23:14] == 10'b1001_0000_00);
    vw1 <= vw0;
    if (take_cpu && bus_we && (ca[23:16] == 8'h70 || ca[23:14] == 10'b1001_0000_00)) begin vw_tile <= ca[23:16] == 8'h70; vw_a[15:2] <= ca[15:2]; vw_be4 <= bus_be; vw_d32 <= bus_wdata; end
    vw_v  <= (vw0 && vw_be4[1:0] != 2'b00) || (vw1 && vw_be4[3:2] != 2'b00);
    vw_a[1] <= vw1;
    vw_be <= vw1 ? vw_be4[3:2] : vw_be4[1:0];
    vw_wd <= vw1 ? vw_d32[31:16] : vw_d32[15:0];
    if (vz_run) begin
      vw_v <= 1'b1; vw_tile <= !vz[15]; vw_a <= vz[14:0]; vw_be <= 2'b11; vw_wd <= 16'd0;
    end
  end
  wire         tw_we = vw_v && vw_tile;
  wire         pw_we = vw_v && !vw_tile;
  wire sel_lctl = !bus_io && da[23:16] == 8'h68;
  wire sel_dp   = !bus_io && da[23:12] == 12'hc00;
  wire sel_glue = !bus_io && da[23:4] == 20'he0000;
  wire sel_uart = !bus_io && da[23:16] == 8'hc4;
  wire sel_cop  = da[23:20] == 4'hd;                 // in the memory and in the I/O space
  wire sel_cadr = sel_cop && da[19:17] == 3'b000;
  wire sel_cram = sel_cop && da[19:17] == 3'b001;
  wire sel_cfif = sel_cop && da[19:17] == 3'b100;
  wire sel_cst  = sel_cop && da[19:17] == 3'b110;
  // (for the pad's keys, rtl/m1/m1_testkey.sv: a game that sends the coprocessor commands draws its pictures - it
  // is not in its test menu, where MAME saw none from any game, 2026-12-04)
  always_ff @(posedge clk) tgp_cmd <= d_wr && sel_cfif;
  // (and for the same keys: a STARTING game sets up the I/O board first - it writes bytes 1A-1D of the board's
  // shared memory, C00034-C0003A, which nothing else writes: no test page to the end of the memory tests, no saved
  // setting, not the running game. MAME, build/research_vr/reg_pages.py, 2026-12-04: Virtua Fighter, Star Wars,
  // Wing War. A game left by its test menu's EXIT starts anew: 4, 130, 304 frames after the press.)
  always_ff @(posedge clk) io_init <= d_wr && sel_dp && d_be[0] && da[11:1] == 11'h01a;
  wire cop_hs   = sel_cadr || sel_cram || sel_cfif;  // these answer with a handshake

  logic [15:0] d_rd;             // what the selected device reads as, valid in S_DEVW
  logic        cop_req, cop_ack_raw;   // a request level to the coprocessor's clock, its answer
  logic [1:0]  cop_ack_s;
  wire         cop_ack = cop_ack_s[1];
  logic [15:0] cop_q;
  wire         want_cpu = st == S_MEM && !c_wait;
  logic        take_cpu;         // the V60's memory job is taken in this clock
  wire         second = !half && bus_be[3:2] != 2'b00 && !bus_code;
  // for a testbench: the V60 takes a half word (cop_q) from the result FIFO in this clock
  wire         dbg_pop = st == S_COP && cop_ack && sel_cfif && !bus_we;

  always_ff @(posedge clk) begin
    if (rst) begin
      st <= S_IDLE; bus_ack <= 1'b0; c_wait <= 1'b0; half <= 1'b0; cop_req <= 1'b0; cop_ack_s <= '0;
    end else begin
      bus_ack <= 1'b0;
      cop_ack_s <= {cop_ack_s[0], cop_ack_raw};
      unique case (st)
        S_IDLE: if (bus_req && !bus_ack) begin
          if (in_mem) begin
            if (bus_we && in_rom) bus_ack <= 1'b1;   // a write to ROM goes nowhere
            else                  st <= S_MEM;
          end else if (bus_code) begin
            bus_rdata <= 32'd0;                      // code is never fetched from a device
            bus_ack   <= 1'b1;
          end else begin
            bus_rdata <= 32'd0;
            half      <= bus_be[1:0] == 2'b00;
            st        <= S_DEV;
          end
        end
        S_MEM: begin
          if (take_cpu) begin
            if (bus_we) begin bus_ack <= 1'b1; st <= S_IDLE; end
            else        c_wait <= 1'b1;
          end
          if (c_wait && mem_rvalid && mem_rtag == T_CPU) begin
            bus_rdata <= mem_rdata;
            c_wait    <= 1'b0;
            bus_ack   <= 1'b1;
            st        <= S_IDLE;
          end
        end
        S_DEV: if (cop_hs) begin cop_req <= 1'b1; st <= S_COP; end else st <= S_DEVW;
        S_DEVW, S_COPR: if (st == S_DEVW || !cop_ack) begin
          if (st == S_DEVW) begin
            if (half) bus_rdata[31:16] <= d_rd;
            else      bus_rdata[15:0]  <= d_rd;
          end
          if (second) begin half <= 1'b1; st <= S_DEV; end
          else        begin bus_ack <= 1'b1; st <= S_IDLE; end
        end
        S_COP: if (cop_ack) begin
          if (half) bus_rdata[31:16] <= cop_q;
          else      bus_rdata[15:0]  <= cop_q;
          cop_req <= 1'b0;
          st <= S_COPR;
        end
        default: st <= S_IDLE;
      endcase
    end
  end

  // ------------------------------------------------------------------ memory users
  logic        char_req, char_ack;
  logic [17:0] char_addr;
  logic        v_wait;
  logic        fw_req, fw_we, fw_ack_w, z_wait;
  logic        dm_req, dm_we, dm_ack_w, z_dsb;
  logic [13:0] fw_word;
  logic [15:0] fw_wdata;
  wire         rv_vid  = mem_rvalid && mem_rtag == T_VID;
  wire         rv_iob  = mem_rvalid && mem_rtag == T_IOB;
  assign char_ack      = v_wait && rv_vid;
  wire         fw_ack  = (z_wait && rv_iob && !z_dsb) || fw_ack_w;
  wire         dm_ack  = (z_wait && rv_iob && z_dsb) || dm_ack_w;
  wire [15:0]  fw_din  = fw_word[0] ? mem_rdata[31:16] : mem_rdata[15:0];
  wire         want_vid = char_req && !v_wait && !char_ack;
  logic        want_tgp, want_snd, tgp_mwrite;
  logic [25:2] tgp_maddr, snd_maddr;
  logic [31:0] tgp_mwdata;
  // (the I/O board's memory user also serves the music board: dm_*; the board's own requests first)
  wire  [31:0] dm_rdata = mem_rdata;            // (with dm_ack)
  logic [25:2] dm_addr;
  logic [31:0] dm_wdata;
  logic [3:0]  dm_mask;
  wire         fw_want  = fw_req && !z_wait && !fw_ack;
  wire         dm_want  = dm_req && !z_wait && !dm_ack && !fw_want;
  wire         want_iob = fw_want || dm_want;
  // the 3D layer's SDRAM jobs: only the polygon RAM since 2026-11-29 (g3d_mem: the display lists and the colour
  // table it reads from its copies in PSRAM 1, which the V60's writes keep up to date - mir_*)
  logic        mir_afull;               // g3d_mem's queue of the V60's writes is nearly full
  wire         mir_hit = cpu_maddr[25:16] == 10'h060 || cpu_maddr[25:16] == 10'h061 || cpu_maddr[25:16] == 10'h091;
  logic        s3_valid, s3_write;
  logic [25:2] s3_addr;
  logic [31:0] s3_wdata;
  logic [3:0]  s3_mask;
  wire         want_3d = s3_valid;
  // the recorder (M1_LOG, rtl/m1/m1_log.sv): a few words a frame, after the sound board's jobs
  logic        want_log;
  logic [25:2] lg_addr;
  logic [31:0] lg_wdata;

  always_comb begin
    mem_valid = want_vid || want_tgp || want_snd || want_log || want_cpu || want_iob || want_3d;
    mem_write = 1'b0;
    mem_wdata = bus_wdata;
    mem_mask  = bus_be;
    if (want_vid) begin
      mem_tag  = T_VID;
      mem_addr = {7'b0001111, char_addr[17:1]};          // 780000 + 2 * char_addr
    end else if (want_tgp) begin
      mem_tag   = T_TGP;
      mem_addr  = tgp_maddr;
      mem_write = tgp_mwrite;
      mem_wdata = tgp_mwdata;
      mem_mask  = 4'hF;
    end else if (want_snd) begin
      mem_tag  = T_SND;
      mem_addr = snd_maddr;
    end else if (want_log) begin
      mem_tag   = T_CPU;                                  // (a write: no answer)
      mem_addr  = lg_addr;
      mem_write = 1'b1;
      mem_wdata = lg_wdata;
      mem_mask  = 4'hF;
    end else if (want_cpu) begin
      mem_tag   = T_CPU;
      mem_addr  = cpu_maddr;
      mem_write = bus_we;
    end else if (want_iob) begin
      mem_tag   = T_IOB;
      mem_addr  = fw_want ? {11'b01010000000, fw_word[13:1]} : dm_addr;      // 1400000 + 2 * fw_word
      mem_write = fw_want ? fw_we : dm_we;
      mem_wdata = fw_want ? {fw_wdata, fw_wdata} : dm_wdata;
      mem_mask  = !fw_want ? dm_mask : fw_word[0] ? 4'b1100 : 4'b0011;
    end else begin
      mem_tag   = T_3D;
      mem_addr  = s3_addr;
      mem_write = s3_write;
      mem_wdata = s3_wdata;
      mem_mask  = s3_mask;
    end
    take_cpu = mem_ready && want_cpu && !want_vid && !want_tgp && !want_snd && !want_log && !(bus_we && mir_afull);
  end
  wire take_log = mem_ready && want_log && !want_vid && !want_tgp && !want_snd;
  wire take_snd = mem_ready && want_snd && !want_vid && !want_tgp;
  wire take_vid = mem_ready && want_vid;
  wire take_tgp = mem_ready && want_tgp && !want_vid;
  wire take_iob = mem_ready && want_iob && !want_vid && !want_tgp && !want_snd && !want_log && !want_cpu;
  wire take_3d  = mem_ready && want_3d && !want_vid && !want_tgp && !want_snd && !want_log && !want_cpu && !want_iob;

  always_ff @(posedge clk) begin
    if (rst) begin
      v_wait <= 1'b0; z_wait <= 1'b0; fw_ack_w <= 1'b0; dm_ack_w <= 1'b0; z_dsb <= 1'b0;
    end else begin
      fw_ack_w <= take_iob && fw_want && fw_we;
      dm_ack_w <= take_iob && dm_want && dm_we;
      if (take_vid) v_wait <= 1'b1;
      if (rv_vid)   v_wait <= 1'b0;
      if (take_iob && !mem_write) begin z_wait <= 1'b1; z_dsb <= dm_want; end
      if (rv_iob)   z_wait <= 1'b0;
    end
  end

  // ------------------------------------------------------------------ tile RAM, palette
  // On the chip only what the picture reads (m1_video): of the tile RAM the name tables (words 0000-3FFF),
  // the line scroll tables (4000-47FF), the scroll registers (5000-5007) and the row masks (6000-6E5F); of the
  // palette the entries 0000-0FFF.
  // The second tile memory holds 6000-6FFF, and 5000-5007 in its last eight words (writes to 6FF8-6FFF,
  // which the picture never reads, do not go there).
  //
  // THE LINE SCROLL TABLES (2026-11-28; Wing War's plane screens): 512 words a map, one per screen line, used
  // when the map's horizontal scroll word has bit 15 set. They are part of a frame's state as the scroll
  // registers are (MAME draws a whole frame from one state, and a game may write the table while the frame
  // is shown), so the picture reads a COPY: the game writes the first memory (tls), and when the video takes
  // the frame's scroll registers (ls_take, with the line it renders then) the 2,048 words are copied into
  // the second (tlq), line by line from that line on, four maps a line - far faster than the lines are
  // rendered, so every line finds its words.
  logic [14:0] tram_addr;
  logic [15:0] tram_data, tn_q, tm_q, tl_q, tl_live;
  logic        ls_take;
  logic [8:0]  ls_line, ls_base;
  logic [11:0] lc;                       // [11] the copy runs, [10:2] the line from ls_base, [1:0] the map
  logic        lc_wr;
  logic [10:0] lc_wa;
  wire  [10:0] lc_ra = {lc[1:0], ls_base + lc[10:2]};
  always_ff @(posedge clk) begin
    lc_wr <= lc[11];                     // the first memory's word for lc_ra is there a clock later
    lc_wa <= lc_ra;
    if (rst) lc <= 12'd0;
    else if (ls_take) begin ls_base <= ls_line; lc <= 12'h800; end
    else if (lc[11]) lc <= (lc[10:0] == 11'h7FF) ? 12'd0 : lc + 12'd1;
  end
  wire         tw_ls = vw_a[15:12] == 4'b1000;                                      // 4000-47FF
  logic        tr_ls;
  m1_ram #(.AW(11), .DW(16)) tlq (
    .clk, .a_we(lc_wr), .a_addr(lc_wa), .a_wdata(tl_live), .a_rdata(),
    .b_we(1'b0), .b_addr(tram_addr[10:0]), .b_wdata(16'd0), .b_rdata(tl_q)
  );
  logic [11:0] pal_addr;
  logic [15:0] pal_data;
  wire         tw_scr = vw_a[15:13] == 3'b101 && vw_a[12:4] == 9'd0;                // 5000-5007
  wire         tw_msk = vw_a[15:13] == 3'b110 && vw_a[12:4] != 9'h1FF;              // 6000-6FF7
  wire [11:0]  tw_ma  = tw_scr ? {9'h1FF, vw_a[3:1]} : vw_a[12:1];
  wire         tr_scr = tram_addr[14:12] == 3'b101;
  logic        tr_hi;
  always_ff @(posedge clk) begin tr_hi <= tram_addr[14]; tr_ls <= tram_addr[14:11] == 4'b1000; end
  assign tram_data = tr_ls ? tl_q : tr_hi ? tm_q : tn_q;
  genvar b;
  generate for (b = 0; b < 2; b++) begin : lane
    m1_ram #(.AW(14)) tile (
      .clk, .a_we(tw_we && !vw_a[15] && vw_be[b]), .a_addr(vw_a[14:1]), .a_wdata(vw_wd[8*b +: 8]), .a_rdata(),
      .b_we(1'b0), .b_addr(tram_addr[13:0]), .b_wdata(8'd0), .b_rdata(tn_q[8*b +: 8])
    );
    m1_ram #(.AW(11)) tls (
      .clk, .a_we(tw_we && tw_ls && vw_be[b]), .a_addr(vw_a[11:1]), .a_wdata(vw_wd[8*b +: 8]), .a_rdata(),
      .b_we(1'b0), .b_addr(lc_ra), .b_wdata(8'd0), .b_rdata(tl_live[8*b +: 8])
    );
    m1_ram #(.AW(12)) tmask (
      .clk, .a_we(tw_we && (tw_scr || tw_msk) && vw_be[b]), .a_addr(tw_ma), .a_wdata(vw_wd[8*b +: 8]), .a_rdata(),
      .b_we(1'b0), .b_addr(tr_scr ? {9'h1FF, tram_addr[2:0]} : tram_addr[11:0]), .b_wdata(8'd0),
      .b_rdata(tm_q[8*b +: 8])
    );
    m1_ram #(.AW(12)) pal (
      .clk, .a_we(pw_we && !vw_a[13] && vw_be[b]), .a_addr(vw_a[12:1]), .a_wdata(vw_wd[8*b +: 8]), .a_rdata(),
      .b_we(1'b0), .b_addr(pal_addr), .b_wdata(8'd0), .b_rdata(pal_data[8*b +: 8])
    );
  end endgenerate

  // ------------------------------------------------------------------ interrupts, bank, timers
  // E00000: 10 clears every pending interrupt, 20 the one taken last. E00002: a set bit keeps
  // its level from being raised. E00004: xxxx_xxx1 with the bank in bits 6..4. E00008/A: the
  // two timers' periods in units of 2048 clocks of 16 MHz, both raise level 0; E0000C/E read
  // what is left. Level 1 is the vertical blanking. The lowest pending level is the one taken,
  // decided when the V60 takes it.
  logic [7:0]  irq_status, irq_mask;
  logic [2:0]  irq_last, irq_low;
  logic        vblank_raw, vblank_d;
  logic        uart_txrdy, uart_ev;     // the serial port to the sound board
  wire         vblank_irq = vblank_raw && !vblank_d;     // once per frame, one clock
  // THE VERTICAL BLANKING INTERRUPT AND THE STRING INSTRUCTIONS (2026-11-30). A game's block moves and fills
  // cost it next to no time in MAME and a known time on the board; ours are far slower than MAME's (every
  // element goes through the memory). Virtua Racing's entry into the test mode clears the tile maps and copies
  // 23,000 words of characters (10 ms here) before it sets the flag that keeps the interrupt's scroller away -
  // with the interrupt in between, the scroller draws a last column into the cleared map or, after the entry's
  // bank switch, runs away on another bank's table. So the time spent in string instructions does not count
  // for the interrupt: with more than 0.44 ms of it since the last blanking (s_debt; less: nothing changes),
  // the interrupt is raised only when the V60 has run that long outside string instructions (vb_cnt); the
  // blankings in between raise none (the entry's copies take 25 ms).
  logic        str_r, vb_hold;
  logic [20:0] s_debt, vb_cnt;
  wire         vb_big  = s_debt[20:15] != 6'd0 && !vb_hold_off;
  assign       dbg_vbhold = vblank_irq && !vb_hold && vb_big;
  wire         vb_rise = (vblank_irq && !vb_hold && !vb_big) || (vb_hold && !str_r && vb_cnt == 21'd0);
  always_ff @(posedge clk) begin
    str_r <= str_busy;
    if (rst) begin vb_hold <= 1'b0; s_debt <= '0; end
    else begin
      if (vblank_irq)                 s_debt <= '0;
      else if (str_r && !(&s_debt))   s_debt <= s_debt + 21'd1;
      if (vblank_irq && !vb_hold)     begin vb_hold <= vb_big; vb_cnt <= s_debt; end
      else if (vb_hold && !str_r)     begin
        if (vb_cnt == 21'd0) vb_hold <= 1'b0;
        else                 vb_cnt  <= vb_cnt - 21'd1;
      end
    end
  end
  logic [15:0] tm_period [2], tm_count [2];
  logic [10:0] tm_presc [2];
  logic [8:0]  t16_acc;
  wire         t16 = t16_acc >= 9'd233;                  // 64 of 297 clocks: 16 MHz
  always_comb begin
    irq_low = 3'd0;
    for (int i = 7; i >= 0; i--) if (irq_status[i]) irq_low = 3'(i);
  end
  assign irq     = |irq_status;
  assign irq_vec = {5'b01000, irq_last};

  always_ff @(posedge clk) begin
    if (rst) begin
      irq_status <= '0; irq_mask <= 8'hff; irq_last <= '0; rom_bank <= '0; t16_acc <= '0;
      vblank_d <= 1'b0;
      for (int t = 0; t < 2; t++) begin tm_period[t] <= '0; tm_count[t] <= '0; tm_presc[t] <= '0; end
    end else begin
      t16_acc <= t16 ? t16_acc - 9'd233 : t16_acc + 9'd64;
      vblank_d <= vblank_raw;
      if (irq_ack) irq_last <= irq_low;
      if (vb_rise && !irq_mask[1]) irq_status[1] <= 1'b1;
      if (uart_ev && uart_txrdy && !irq_mask[3]) irq_status[3] <= 1'b1;
      for (int t = 0; t < 2; t++) if (t16 && tm_period[t] != 16'd0) begin
        tm_presc[t] <= tm_presc[t] + 11'd1;
        if (tm_presc[t] == 11'h7ff) begin
          if (tm_count[t] <= 16'd1) begin
            tm_count[t] <= tm_period[t];
            if (!irq_mask[0]) irq_status[0] <= 1'b1;
          end else tm_count[t] <= tm_count[t] - 16'd1;
        end
      end
      if (d_wr && sel_glue) begin
        unique case (da[3:1])
          3'd0: if (d_be[0]) begin
            if (d_wd[7:0] == 8'h10)      irq_status <= '0;
            else if (d_wd[7:0] == 8'h20) irq_status[irq_last] <= 1'b0;
          end
          3'd1: if (d_be[0]) begin
            irq_mask <= d_wd[7:0];
            if (uart_txrdy && !d_wd[3]) irq_status[3] <= 1'b1;
          end
          3'd2: if (d_be[0] && d_wd[3:0] == 4'h1) rom_bank <= d_wd[6:4];
          3'd4, 3'd5: begin
            tm_period[da[1]] <= d_wd; tm_count[da[1]] <= d_wd; tm_presc[da[1]] <= '0;
          end
          default: ;
        endcase
      end
    end
  end
  logic [15:0] glue_q;
  always_comb begin
    unique case (da[3:1])
      3'd1:    glue_q = {8'd0, irq_mask};
      3'd6:    glue_q = (tm_presc[0] == 11'd0) ? tm_count[0] : tm_count[0] - 16'd1;
      3'd7:    glue_q = (tm_presc[1] == 11'd0) ? tm_count[1] : tm_count[1] - 16'd1;
      default: glue_q = 16'd0;
    endcase
  end

  // ------------------------------------------------------------------ display list control
  // 680000: bit 6 says which display list is shown. With bit 2 clear it follows bit 3, with
  // bit 2 set it turns over at every second vertical blanking. Bits 5 and 4 read as ones.
  logic [15:0] lc0, lc1;
  logic        frame_odd;
  always_ff @(posedge clk) begin
    if (rst) begin
      lc0 <= '0; lc1 <= '0; frame_odd <= 1'b0;
    end else begin
      if (!lc0[2]) lc0[6] <= lc0[3];
      if (vblank_irq) begin
        frame_odd <= ~frame_odd;
        if (lc0[2] && frame_odd) lc0[6] <= ~lc0[6];
      end
      if (d_wr && sel_lctl) begin
        if (da[1]) begin
          if (d_be[0]) lc1[7:0] <= d_wd[7:0];
          if (d_be[1]) lc1[15:8] <= d_wd[15:8];
        end else begin
          if (d_be[0]) lc0[7:0] <= d_wd[7:0];
          if (d_be[1]) lc0[15:8] <= d_wd[15:8];
        end
      end
    end
  end
  wire [15:0] lctl_q = da[1] ? lc1 : {lc0[15:7], lc0[2] ? lc0[6] : lc0[3], 2'b11, lc0[3:0]};

  // ------------------------------------------------------------------ the I/O board
  // The dual-port RAM's byte n is the low byte of C00000 + 2n.
  logic [7:0]  dp_q, z_rdata, z_wdata;
  logic        z_we;
  logic [10:0] z_addr;
  m1_ram #(.AW(11)) dpram (
    .clk, .a_we(d_wr && sel_dp && d_be[0]), .a_addr(da[11:1]), .a_wdata(d_wd[7:0]), .a_rdata(dp_q),
    .b_we(z_we), .b_addr(z_addr), .b_wdata(z_wdata), .b_rdata(z_rdata)
  );
`ifdef M1_IO_Z80U
  // the board with z80u (rtl/z80u, a small Z80 that equals tv80s at the pins) in place of the TV80:
  // rtl/m1/m1_ioz80_u.sv, made by tools/z80u_board.py from the MiSTer core's m1_ioz80.sv
  m1_ioz80_u #(.CEN_NUM(IO_CEN_NUM), .CEN_DEN(IO_CEN_DEN), .DUAL(DSB)) ioboard (
    .x_on(DSB && dsb_on), .x_cen(xz_cen), .x_int_n(xz_int_n), .x_di(xz_di), .x_ctx(xz_ctx), .x_a(xz_a),
    .x_dout(xz_dout), .x_m1_n(xz_m1_n), .x_mreq_n(xz_mreq_n), .x_iorq_n(xz_iorq_n), .x_rd_n(xz_rd_n),
    .x_wr_n(xz_wr_n),
`else
  m1_ioz80 #(.CEN_NUM(IO_CEN_NUM), .CEN_DEN(IO_CEN_DEN)) ioboard (
`endif
    .clk, .rst_n(rst_n), .io2(io2),
    .fw_req, .fw_word, .fw_we, .fw_wdata, .fw_ack, .fw_din, .ee_img(1'b1),
    .in0, .in1, .in2, .dsw1(8'hff), .dsw2(8'hff), .dsw3(8'hff),
    .dp_busy(1'b0),
    .adc0(adc_wheel), .adc1(adc_accel), .adc2(adc_brake), .adc3(adc3),
    .adc4(adc4), .adc5(adc5), .adc6(8'hff), .adc7(8'hff),
    .z_we, .z_addr, .z_wdata, .z_rdata,
    .dbg_ee(), .dbg_wrcnt(), .dbg_wr_stb(), .dbg_dout(), .dbg_di(), .dbg_rd_end(), .dbg_ra(),
    .dbg_rdat(), .dbg_m1_n(), .dbg_a(), .dbg_last_wr(), .dbg_pf(), .dbg_pa(), .dbg_seccnt()
  );

  // ------------------------------------------------------------------ the music board
  // (rtl/dsb/m1_dsb.sv: its Z80 program runs on the I/O board's Z80, z80u DUAL; the sound board's serial
  // output brings its commands: db_stb/db_data below, where the sound board is)
  logic        xz_cen, xz_int_n, xz_ctx, xz_m1_n, xz_mreq_n, xz_iorq_n, xz_rd_n, xz_wr_n;
  logic [7:0]  xz_di, xz_dout;
  logic [15:0] xz_a;
  logic        db_stb;
  logic [7:0]  db_data;
  logic signed [15:0] au_l, au_r;
  generate if (DSB) begin : music
`ifdef ALTERA_RESERVED_QIS
    m1_dsb dsb (
`else
    m1_dsb #(.TAB_FILE("rtl/dsb/mpeg_tab.mem")) dsb (
`endif
      .clk, .rst(rst || !dsb_on),
      .ctx(xz_ctx), .a(xz_a), .dout(xz_dout), .m1_n(xz_m1_n), .mreq_n(xz_mreq_n), .iorq_n(xz_iorq_n),
      .rd_n(xz_rd_n), .wr_n(xz_wr_n), .cen1(xz_cen), .int_n1(xz_int_n), .di1(xz_di),
      .rx_stb(db_stb), .rx_data(db_data),
      .m_req(dm_req), .m_we(dm_we), .m_addr(dm_addr), .m_wdata(dm_wdata), .m_mask(dm_mask),
      .m_ack(dm_ack), .m_rdata(dm_rdata),
      .au_l, .au_r
    );
  end else begin : nomusic
    assign xz_cen = 1'b0;
    assign xz_int_n = 1'b1;
    assign xz_di = 8'hFF;
    assign dm_req = 1'b0;
    assign dm_we = 1'b0;
    assign dm_addr = '0;
    assign dm_wdata = '0;
    assign dm_mask = '0;
    assign au_l = '0;
    assign au_r = '0;
  end endgenerate

  // ------------------------------------------------------------------ the coprocessor
  // D00000 the RAM pointer, D20000 the RAM's data, D80000 the two FIFOs, DC0000 reads FFFF
  // (m1_copro_if, on the coprocessor's clock). A read of the empty result FIFO is not answered
  // until the coprocessor has pushed: the V60 waits in its bus cycle.
  //
  // At the start the program is copied from the memory into the coprocessor's program RAM,
  // 2048 words; the V60 and the coprocessor are held until that is done. Afterwards the same
  // memory user serves the coprocessor's table and data ROM reads.
  logic [2:0]  trst;
  wire         rst40_n = trst[2];
  always_ff @(posedge clk_40) trst <= {trst[1:0], !rst && boot_done};
  // the coprocessor's own clock and reset (2026-11-29: a clock of its own, so that its rate can be chosen)
  logic [2:0]  ttrst;
  wire         rstt_n = ttrst[2];
  always_ff @(posedge clk_tgp) ttrst <= {ttrst[1:0], !rst && boot_done};

  logic        tg_req, tg_we, tg_ack, fin_valid, fin_pop, fout_push, fout_full;
  logic [12:0] tg_addr;
  logic [31:0] tg_wdata, tg_rdata, fin_data, fout_data;
  // (m1_copro_ifx: its RAM, 8192 words, is in the memory at 141_8000 - 32 M10K less on the chip, 2026-11-22)
  logic        cr_req, cr_we, cr_ack;
  logic [12:0] cr_addr;
  logic [31:0] cr_wdata, cr_rdata;
  m1_copro_ifx copro (
    .clk(clk_tgp), .rst_n(rstt_n),
    .sel_adr(sel_cadr), .sel_ram(sel_cram), .sel_fifo(sel_cfif),
    .req(cop_req), .we(bus_we), .a1(da[1]), .be(d_be), .wdata(d_wd),
    .q(cop_q), .ack(cop_ack_raw),
    .tgp_req(tg_req), .tgp_we(tg_we), .tgp_addr(tg_addr), .tgp_wdata(tg_wdata),
    .tgp_rdata(tg_rdata), .tgp_ack(tg_ack),
    .xr_req(cr_req), .xr_we(cr_we), .xr_addr(cr_addr), .xr_wdata(cr_wdata), .xr_ack(cr_ack), .xr_rdata(cr_rdata),
    .fifo_in_data(fin_data), .fifo_in_valid(fin_valid), .fifo_in_pop(fin_pop),
    .fifo_out_data(fout_data), .fifo_out_push(fout_push), .fifo_out_full(fout_full), .v60_stall(),
    .dbg_tgp_ram_writes(), .dbg_sync_word(), .dbg_fifo_state(), .dbg_ram_writes(),
    .dbg_fifo_pushes(), .dbg_fifo_returns(), .dbg_fifo_pops(), .dbg_fifo_drains()
  );

  // the coprocessor's reads of its tables and its data ROM, one at a time: x_req goes over
  // to clk, the word comes back in x_data with x_ack, and the coprocessor is answered for
  // exactly one of its clocks
  typedef enum logic [1:0] {X_IDLE, X_WAIT, X_DROP} xst_t;
  xst_t        xst;
  logic        tbl_req, dat_req, x_req, x_ack;
  logic [15:0] tbl_addr;
  logic [18:0] dat_addr;
  logic [1:0]  x_ack_s, x_req_s;
  logic [31:0] x_data;
  wire         x_now = xst == X_WAIT && x_ack_s[1];
  always_ff @(posedge clk_tgp) begin
    x_ack_s <= {x_ack_s[0], x_ack};
    if (!rstt_n) begin
      xst <= X_IDLE; x_req <= 1'b0;
    end else begin
      unique case (xst)
        X_IDLE:  if ((tbl_req || dat_req) && !x_ack_s[1]) begin x_req <= 1'b1; xst <= X_WAIT; end
        X_WAIT:  if (x_ack_s[1]) begin x_req <= 1'b0; xst <= X_DROP; end
        default: if (!x_ack_s[1]) xst <= X_IDLE;
      endcase
    end
  end

  logic        uc_we, t_wait;
  logic [11:0] bt_n;
  logic [10:0] uc_addr;
  logic [31:0] uc_data;
  assign boot_done = bt_n[11];
  // the coprocessor's RAM accesses (cr_*, m1_copro_ifx) go first; a write is done when it is taken
  logic [1:0]  cr_req_s;
  logic        t_cr;                                                     // the read under way is the RAM's
  wire         cr_want = cr_req_s[1] && !cr_ack;
  assign want_tgp  = !t_wait && (boot_done ? (cr_want || (x_req_s[1] && !x_ack)) : 1'b1);
  assign tgp_mwrite = boot_done && cr_want && cr_we;
  assign tgp_mwdata = cr_wdata;
  assign tgp_maddr = !boot_done ? {13'b0101000001000, bt_n[10:0]} :      // 1410000
                     cr_want    ? {11'b01010000011, cr_addr} :           // 1418000
                     dat_req    ? {5'b01011, dat_addr} :                 // 1600000
                                  {8'b01010001, tbl_addr};               // 1440000
  wire rv_tgp = mem_rvalid && mem_rtag == T_TGP;
  always_ff @(posedge clk) begin
    if (rst) begin
      bt_n <= '0; t_wait <= 1'b0; uc_we <= 1'b0; x_ack <= 1'b0; x_req_s <= '0; cr_req_s <= '0; cr_ack <= 1'b0;
    end else begin
      x_req_s <= {x_req_s[0], x_req};
      uc_we   <= 1'b0;
      cr_req_s <= {cr_req_s[0], cr_req};
      if (take_tgp) begin
        if (tgp_mwrite) cr_ack <= 1'b1;
        else begin t_wait <= 1'b1; t_cr <= boot_done && cr_want; end
      end
      if (!cr_req_s[1]) cr_ack <= 1'b0;
      if (rv_tgp) begin
        t_wait <= 1'b0;
        if (t_cr) begin
          cr_rdata <= mem_rdata;
          cr_ack   <= 1'b1;
        end else if (!boot_done) begin
          uc_we <= 1'b1; uc_addr <= bt_n[10:0]; uc_data <= mem_rdata;
          bt_n  <= bt_n + 12'd1;
        end else begin
          x_data <= mem_rdata;
          x_ack  <= 1'b1;
        end
      end
      if (!x_req_s[1]) x_ack <= 1'b0;
    end
  end

  m1_tgp tgp (
    .clk(clk_tgp), .rst_n(rstt_n),
    .dbg_ucode_ram_csum(), .dbg_ucode_ram_ok(),
    .ucode_clk(clk), .ucode_we(uc_we), .ucode_addr(uc_addr), .ucode_data(uc_data),
    .ram_req(tg_req), .ram_we(tg_we), .ram_addr(tg_addr), .ram_wdata(tg_wdata),
    .ram_rdata(tg_rdata), .ram_ack(tg_ack),
    .fifo_in_data(fin_data), .fifo_in_valid(fin_valid), .fifo_in_pop(fin_pop),
    .fifo_out_data(fout_data), .fifo_out_push(fout_push), .fifo_out_full(fout_full),
    .tbl_req, .tbl_addr, .tbl_rdata(x_data), .tbl_ack(x_now && tbl_req),
    .dat_req, .dat_addr, .dat_rdata(x_data), .dat_ack(x_now && dat_req),
    .dbg_retires(), .dbg_pc(), .dbg_unimplemented(), .dbg_io_addr(), .dbg_io_rd(), .dbg_io_wr(),
    .dbg_io_ack(), .dbg_fifo_rd(), .dbg_fifo_wr()
  );

  // ------------------------------------------------------------------ the sound board
  // The V60 sends it bytes through a serial port (C40000 data, C40002 command and status;
  // one character takes 320 us). The board itself (68000, YM3438, two MultiPCM) runs on
  // clk_40. A byte goes over as a toggle with the byte held; the board's reads of its program
  // and of its samples come to the memory like the coprocessor's, one at a time, a sample
  // read being a line of eight bytes (two words).
  logic [15:0] uart_q;
  logic [7:0]  utx_data, sb_data;
  logic        utx_stb, sb_tog;
  m1_sound_usart #(.CHAR_CLKS(5120)) usart (
    .clk, .ce(t16), .rst_n,
    .sel(sel_uart), .we(d_wr), .a(da[1]), .be(d_be), .wdata(d_wd), .rdata(uart_q),
    .txrdy(uart_txrdy), .ready_ev(uart_ev), .tx_data(utx_data), .tx_stb(utx_stb)
  );
  always_ff @(posedge clk) begin
    if (rst) sb_tog <= 1'b0;
    else if (utx_stb) begin sb_data <= utx_data; sb_tog <= ~sb_tog; end
  end

  logic [2:0]  sb_tog_s;
  logic [7:0]  sb_fifo [8];
  logic [3:0]  sb_wr, sb_rd;
  logic        srx_ack;
  wire         srx_valid = sb_wr != sb_rd;
  always_ff @(posedge clk_40) begin
    sb_tog_s <= {sb_tog_s[1:0], sb_tog};
    if (!rst40_n) begin
      sb_wr <= '0; sb_rd <= '0;
    end else begin
      if (sb_tog_s[2] != sb_tog_s[1]) begin sb_fifo[sb_wr[2:0]] <= sb_data; sb_wr <= sb_wr + 4'd1; end
      if (srx_ack && srx_valid) sb_rd <= sb_rd + 4'd1;
    end
  end

  logic        sr_req, p1_req, p2_req;      // the board's requests
  logic [17:1] sr_addr;
  // the program's reads of the system's memory: the board's, or with SND_SRAM the copy's
  logic        yr_req, sx_req, sx_ack, sx_ready, ld_req;
  logic [17:1] yr_addr;
  logic [17:1] ld_addr;
  logic [15:0] sx_data;
  assign yr_req  = SND_SRAM ? ld_req : sr_req;
  assign yr_addr = SND_SRAM ? ld_addr : sr_addr;
  logic [21:3] p1_addr, p2_addr;
  typedef enum logic [1:0] {Y_IDLE, Y_WAIT, Y_DROP} yst_t;
  yst_t        yst;
  logic [1:0]  y_sel;                       // 0 program, 1 and 2 the samples
  logic        y_req, y_ack, y_half;
  logic [25:2] y_addr;
  logic [1:0]  y_ack_s, y_req_s;
  logic [31:0] y_d0, y_d1;
  wire         y_now = yst == Y_WAIT && y_ack_s[1];
  always_ff @(posedge clk_40) begin
    y_ack_s <= {y_ack_s[0], y_ack};
    if (!rst40_n) begin
      yst <= Y_IDLE; y_req <= 1'b0;
    end else begin
      unique case (yst)
        Y_IDLE: if (!y_ack_s[1]) begin
          if (yr_req) begin
            y_sel <= 2'd0; y_half <= yr_addr[1];
            // the first program ROM at 1420000, the second (Virtua Fighter) at 1480000
            y_addr <= {yr_addr[17] && snd_big ? 9'b010100100 : 9'b010100001, yr_addr[16:2]};
            y_req <= 1'b1; yst <= Y_WAIT;
          end else if (p1_req) begin
            // each MultiPCM's first 2 MB at 1800000 / 1A00000, its second (games with 4 MB) in
            // holes of the V60's space: 0A00000 / 0C00000
            y_sel <= 2'd1; y_addr <= {p1_addr[21] && snd_big ? 5'b00101 : 5'b01100, p1_addr[20:3], 1'b0};
            y_req <= 1'b1; yst <= Y_WAIT;
          end else if (p2_req) begin
            y_sel <= 2'd2; y_addr <= {p2_addr[21] && snd_big ? 5'b00110 : 5'b01101, p2_addr[20:3], 1'b0};
            y_req <= 1'b1; yst <= Y_WAIT;
          end
        end
        Y_WAIT:  if (y_ack_s[1]) begin y_req <= 1'b0; yst <= Y_DROP; end
        default: if (!y_ack_s[1]) yst <= Y_IDLE;
      endcase
    end
  end

  logic y_wait, y_second;
  assign want_snd  = y_req_s[1] && !y_ack && !y_wait;
  assign snd_maddr = y_second ? y_addr + 24'd1 : y_addr;
  wire rv_snd = mem_rvalid && mem_rtag == T_SND;
  always_ff @(posedge clk) begin
    if (rst) begin
      y_wait <= 1'b0; y_second <= 1'b0; y_ack <= 1'b0; y_req_s <= '0;
    end else begin
      y_req_s <= {y_req_s[0], y_req};
      if (take_snd) y_wait <= 1'b1;
      if (rv_snd) begin
        y_wait <= 1'b0;
        if (y_second || y_sel == 2'd0) begin
          if (y_second) y_d1 <= mem_rdata; else y_d0 <= mem_rdata;
          y_second <= 1'b0;
          y_ack    <= 1'b1;
        end else begin
          y_d0     <= mem_rdata;
          y_second <= 1'b1;
        end
      end
      if (!y_req_s[1]) y_ack <= 1'b0;
    end
  end

  generate if (SOUND && SND_SRAM) begin : sndrom
    m1_sndrom rom (
      .clk(clk_40), .rst_n(rst40_n), .big(snd_big), .ready(sx_ready), .ok(snd_rom_ok),
      .rom_req(sr_req), .rom_addr({sr_addr[17] && snd_big, sr_addr[16:1]}), .rom_ack(sx_ack), .rom_data(sx_data),
      .ld_req, .ld_addr, .ld_ack(y_now && y_sel == 2'd0), .ld_data(y_half ? y_d0[31:16] : y_d0[15:0]),
      .sram_a, .sram_dq_out, .sram_dq_oe, .sram_dq_in, .sram_oe_n, .sram_we_n);
  end else begin : nosndrom
    assign sx_ready = 1'b1;
    assign sx_ack = 1'b0;
    assign sx_data = '0;
    assign ld_req = 1'b0;
    assign ld_addr = '0;
    assign snd_rom_ok = 1'b0;
    assign sram_a = '0;
    assign sram_dq_out = '0;
    assign sram_dq_oe = 1'b0;
    assign sram_oe_n = 1'b1;
    assign sram_we_n = 1'b1;
  end endgenerate

  logic signed [15:0] sb_l, sb_r;         // (the board's own mix: not used, rtl/m1/m1_resamp.sv makes the output)
  logic signed [15:0] xs_ym_l, xs_ym_r;
  logic signed [16:0] xs_pcm_l, xs_pcm_r;
  logic        xs_ym_stb, xs_pcm_stb;
  logic [7:0]  stx_data;
  logic        stx_valid, stx_ack;
  generate if (SOUND) begin : snd
`ifdef M1_SOUND_M68U
  // the board with m68u (rtl/m68u, a microprogrammed 68000) in place of fx68k
  m2_sound_board_m68u #(.TICK_NUM(20), .TICK_DEN(40), .PCM_CACHE(1'b1)) sound (
`else
  m2_sound_board_pair #(.TICK_NUM(20), .TICK_DEN(40), .PCM_CACHE(1'b1)) sound (
`endif
    .clk(clk_40), .rst_n(rst40_n && sx_ready),
    .rx_data(sb_fifo[sb_rd[2:0]]), .rx_valid(srx_valid), .rx_ack(srx_ack),
    .tx_data(stx_data), .tx_valid(stx_valid), .tx_ack(stx_ack),
    .rom_req(sr_req), .rom_addr(sr_addr), .rom_ack(SND_SRAM ? sx_ack : y_now && y_sel == 2'd0),
    .rom_data(SND_SRAM ? sx_data : y_half ? y_d0[31:16] : y_d0[15:0]),
    .ram_req(), .ram_addr(), .ram_we(), .ram_be(), .ram_wdata(), .ram_ack(1'b0), .ram_data(16'd0),
    .pcm1_rom_req(p1_req), .pcm1_rom_addr(p1_addr), .pcm1_rom_data({y_d1, y_d0}),
    .pcm1_rom_ack(y_now && y_sel == 2'd1),
    .pcm2_rom_req(p2_req), .pcm2_rom_addr(p2_addr), .pcm2_rom_data({y_d1, y_d0}),
    .pcm2_rom_ack(y_now && y_sel == 2'd2),
    .snd_l(sb_l), .snd_r(sb_r),
    .x_ym_l(xs_ym_l), .x_ym_r(xs_ym_r), .x_ym_stb(xs_ym_stb), .x_pcm_l(xs_pcm_l), .x_pcm_r(xs_pcm_r), .x_pcm_stb(xs_pcm_stb),
    .dbg_pc(), .dbg_insns(), .dbg_ym_writes(), .dbg_pcm_writes(), .dbg_pcm_samples(),
    .dbg_pcm_lat(), .dbg_pcm_miss(), .dbg_pcm_under(), .dbg_pcm_level()
  );
  end else begin : nosnd
    // without the board: the bytes from the V60 are taken and nothing is asked of the memory
    assign srx_ack = srx_valid;
    assign sr_req = 1'b0;
    assign p1_req = 1'b0;
    assign p2_req = 1'b0;
    assign sb_l = '0;
    assign sb_r = '0;
    assign xs_ym_l = '0;
    assign xs_ym_r = '0;
    assign xs_ym_stb = 1'b0;
    assign xs_pcm_l = '0;
    assign xs_pcm_r = '0;
    assign xs_pcm_stb = 1'b0;
    assign stx_data = '0;
    assign stx_valid = 1'b0;
  end endgenerate

  // The sound board's serial output: with a music board a byte takes the line's 320 us (12,800 clocks of
  // clk_40; the board's transmitter is busy that long, as with the real line) and is then handed to the music
  // board on clk; without one it is taken at once, as before.
  logic [13:0] stx_cnt;
  logic        stx_run, stx_tog;
  logic [7:0]  stx_byte;
  logic [2:0]  stx_tog_s;
  always_ff @(posedge clk_40) begin
    stx_ack <= 1'b0;
    if (!rst40_n) begin stx_run <= 1'b0; stx_tog <= 1'b0; end
    else if (!(DSB && dsb_on)) stx_ack <= stx_valid && !stx_ack;
    else if (!stx_run) begin
      if (stx_valid && !stx_ack) begin stx_run <= 1'b1; stx_cnt <= 14'd12799; stx_byte <= stx_data; end
    end else if (stx_cnt != 14'd0) stx_cnt <= stx_cnt - 14'd1;
    else begin stx_run <= 1'b0; stx_ack <= 1'b1; stx_tog <= !stx_tog; end
  end
  always_ff @(posedge clk) begin
    stx_tog_s <= {stx_tog_s[1:0], stx_tog};
    db_stb    <= stx_tog_s[2] != stx_tog_s[1];
    db_data   <= stx_byte;
  end

  // the music is added to the sound board's output (au_l/au_r change 32,000 times a second on clk; taken over
  // by two flip-flops twice: a value that changed between the two is not used)
  logic signed [15:0] au_l1, au_r1, au_l2, au_r2, au_l40, au_r40;
  always_ff @(posedge clk_40) begin
    au_l1 <= au_l; au_r1 <= au_r; au_l2 <= au_l1; au_r2 <= au_r1;
    if (au_l1 == au_l2 && au_r1 == au_r2) begin au_l40 <= au_l2; au_r40 <= au_r2; end
  end
  // the board's sources at the output's rate, with the values between computed, and the mix (the board's
  // sum halved: MAME's level, see rtl/m1/m1_resamp.sv)
  m1_resamp resamp (
    .clk(clk_40), .rst(!rst40_n), .take(au_take),
    .pcm_stb(xs_pcm_stb), .pcm_l(xs_pcm_l), .pcm_r(xs_pcm_r),
    .ym_stb(xs_ym_stb), .ym_l(xs_ym_l), .ym_r(xs_ym_r),
    .mus_l(au_l40), .mus_r(au_r40),
    .out_l(snd_l), .out_r(snd_r)
  );

  always_comb begin
    if (sel_lctl)      d_rd = lctl_q;
    else if (sel_dp)   d_rd = {8'd0, dp_q};
    else if (sel_glue) d_rd = glue_q;
    else if (sel_uart) d_rd = uart_q;
    else if (sel_cst)  d_rd = 16'hffff;
    else               d_rd = 16'd0;
  end

  // ------------------------------------------------------------------ the 2D layer
  logic [2:0] pix_div;
  always_ff @(posedge clk) begin
    if (rst_vt) begin pix_div <= '0; ce_pix <= 1'b0; end      // (the dot clock belongs to the timing: it goes on while a game is loaded)
    else begin
      pix_div <= (pix_div == 3'd4) ? 3'd0 : pix_div + 3'd1;
      ce_pix  <= pix_div == 3'd4;
    end
  end
  // ------------------------------------------------------------------ the 3D layer
  // It starts when MAME renders (the end of the vertical blanking), on the list 680000 selects
  // then; its picture comes two frames later (rtl/g3d/g3d_top.sv). The dot for the column the
  // 2D layer mixes comes a clock after the column.
  logic [9:0]  hpos, vpos, hpos_d;
  logic [17:0] g3d_q;                  // {above, hit, half, colour15}
  logic [23:0] poly_rgb;
  logic        poly_hit;
  generate if (G3D) begin : g3d
    logic        a_valid, a_ready, a_write, a_rvalid, a_line, a_ltake;
    logic [31:0] a_ldata;
    logic [23:0] a_addr;
    logic [31:0] a_wdata, a_rdata;
    logic [3:0]  a_mask;
    logic              a_p1;
    logic [23:0]       a_wadr;
    logic [1:0]        e_valid, e_ready, e_write, e_line, e_rvalid, e_ltake;
    logic [1:0][23:0]  e_addr;
    logic [1:0][31:0]  e_ldata, e_rdata;
    logic [2:0]        m_valid, m_ready, m_write, m_line, m_rvalid;
    logic [1:0]        m_p0;
    logic              m_ltake;
    logic [31:0]       m_ldata;
    logic [2:0][25:2]  m_addr;
    logic [2:0][31:0]  m_wdata, m_rdata;
    logic [1:0][5:0]   m_len;
    logic [5:0]        c_ready, c_rvalid;
    logic [5:0][31:0]  c_rdata;
    logic              late, overflow, busy, s3_rvalid, g3d_restart_a, g3d_restart_bc, g3d_m_hi, g3d_urgent;
    logic [1:0]        g3d_e_hi;
    logic              g3d_a_hi;

    logic              lc6_d;
    always_ff @(posedge clk) begin hpos_d <= hpos; lc6_d <= lc0[6]; end
    // the delay of the 3D pictures in frames after MAME's render (g3d_top DUE; M1_G3D_DUE: a test build)
`ifdef M1_G3D_DUE
    localparam int G3D_DUE = `M1_G3D_DUE;
`else
    localparam int G3D_DUE = 3;
`endif
    // the highest word of a display list the V60 has written since the reset: so far the walker copies
    // a list before it walks it (g3d_walker)
    logic [13:0] lw_top, lw_a;
    logic        lw_v;
    always_ff @(posedge clk) begin
      lw_v <= take_cpu && bus_we && cpu_maddr[25:17] == 9'h030;
      lw_a <= cpu_maddr[15:2];
      if (rst) lw_top <= '0;
      else if (lw_v && lw_a > lw_top) lw_top <= lw_a;
    end
    g3d_top #(.DUE(G3D_DUE)) chain (
      .clk, .rst, .vb(hpos == 10'd0 && hpos_d != 10'd0 && vpos == 10'd0), .vd(vblank_irq),
      .list1(lc0[6]), .list_top(lw_top), .enabled(lc1[4:0] == 5'h1f), .odd(frame_odd), .auto_flip(lc0[2]),
      .p0_free(g3d_p0free),
      // the game flips to another list; the V60 writes into list 0 (600000) or 1 (610000)
      .flip(lc0[6] != lc6_d),
      .lw0(take_cpu && bus_we && cpu_maddr[25:16] == 10'h060),
      .lw1(take_cpu && bus_we && cpu_maddr[25:16] == 10'h061),
      .pal_we(pw_we), .pal_be(vw_be), .pal_idx(vw_a[13:1]), .pal_wd(vw_wd),
      .ln_go(hpos == 10'd0 && hpos_d != 10'd0 && vpos < 10'd384), .ln_row(vpos[8:0]),
      .rd_x(hpos[8:0]), .rd_q(g3d_q), .late, .d_urgent(g3d_urgent), .overflow, .busy, .pictures(g3d_pictures),
      .restart_a(g3d_restart_a), .restart_bc(g3d_restart_bc), .e_hi(g3d_e_hi), .m_hi(g3d_m_hi), .a_hi(g3d_a_hi),
      .work_clocks(g3d_work), .budget_clocks(g3d_budget), .work_valid(g3d_work_valid), .missed(g3d_missed), .taken(g3d_taken),
      .vb_restart(g3d_vbrst), .spec_go(g3d_spec), .dbg(g3d_dbg),
      .a_valid, .a_ready, .a_write, .a_line, .a_ldata, .a_ltake, .a_addr, .a_p1, .a_wadr, .a_wdata, .a_mask, .a_rvalid, .a_rdata,
      .e_valid, .e_ready, .e_write, .e_line, .e_addr, .e_ldata, .e_ltake, .e_rvalid, .e_rdata,
      .m_valid, .m_ready, .m_write, .m_line, .m_p0, .m_ldata, .m_ltake, .m_addr, .m_wdata, .m_len, .m_rvalid, .m_rdata
    );
    g3d_mem arb (
      .clk, .rst, .p0_free(g3d_p0free), .drop({1'b0, g3d_restart_bc, {3{g3d_restart_a}}}), .d_urgent(g3d_urgent),
      .c_hi({1'b0, g3d_m_hi, g3d_e_hi, g3d_a_hi}),
      .c_valid({m_valid[2], m_valid[1], m_valid[0], e_valid[1], e_valid[0], a_valid}),
      .c_ready,
      .c_write({m_write[2], m_write[1], m_write[0], e_write[1], e_write[0], a_write}),
      .c_line({m_line[2], m_line[1], m_line[0], e_line[1], e_line[0], a_line}), .l_data({m_ldata, e_ldata[1], e_ldata[0], a_ldata}), .l_take({m_ltake, e_ltake[1], e_ltake[0], a_ltake}), .s_p0(m_p0),
      .c_addr({m_addr[2], m_addr[1], m_addr[0], e_addr[1], e_addr[0], a_addr}),
      .c_wdata({m_wdata[2], m_wdata[1], m_wdata[0], 32'd0, 32'd0, a_wdata}), .r_len(m_len),
      .w_mask(a_mask), .w_p1(a_p1), .w_adr(a_wadr), .c_rvalid, .c_rdata,
      .s_valid(s3_valid), .s_ready(take_3d), .s_write(s3_write), .s_addr(s3_addr),
      .s_wdata(s3_wdata), .s_mask(s3_mask), .s_rvalid(s3_rvalid), .s_rdata(mem_rdata),
      .p_valid, .p_ready, .p_write, .p_addr, .p_len, .p_bskip, .p_take, .p_wdata, .p_rvalid, .p_rdata,
      // every write of the V60 into a display list (600000-61FFFF) or the colour table (910000-91FFFF)
      .mw_valid(take_cpu && bus_we && mir_hit), .mw_addr(cpu_maddr), .mw_data(bus_wdata), .mw_mask(bus_be),
      .mw_afull(mir_afull)
    );
    assign s3_rvalid = mem_rvalid && mem_rtag == T_3D;
    assign {m_ready[2], m_ready[1], m_ready[0], e_ready[1], e_ready[0], a_ready} = c_ready;
    assign {m_rvalid[2], m_rvalid[1], m_rvalid[0], e_rvalid[1], e_rvalid[0], a_rvalid} = c_rvalid;
    assign a_rdata    = c_rdata[0];
    assign e_rdata[0] = c_rdata[1];
    assign e_rdata[1] = c_rdata[2];
    assign m_rdata[0] = c_rdata[3];
    assign m_rdata[1] = c_rdata[4];
    assign m_rdata[2] = c_rdata[5];
    assign g3d_flags  = {late, overflow, busy};
  end else begin : no3d
    assign g3d_q = '0;
    assign s3_valid = 1'b0;
    assign p_valid = '0;
    assign p_bskip = '0;
    assign mir_afull = 1'b0;
    assign g3d_pictures = '0;
    assign g3d_flags = '0;
    assign g3d_dbg = '0;
    assign g3d_work = '0;
    assign g3d_budget = '0;
    assign g3d_work_valid = 1'b0;
    assign g3d_missed = 1'b0;
    assign g3d_taken = 1'b0;
    assign g3d_vbrst = 1'b0;
    assign g3d_spec = 1'b0;
  end endgenerate
  // ------------------------------------------------------------------ the recorder
`ifdef M1_LOG
  logic        lg_valid, lg_lc6;
  always_ff @(posedge clk) lg_lc6 <= lc0[6];
  wire  [12:0] lg_pidx = vw_a[13:1];
  m1_log logger (
    .clk, .rst, .vd(vblank_irq), .vb(hpos == 10'd0 && hpos_d != 10'd0 && vpos == 10'd0), .flip(lc0[6] != lg_lc6),
    .list1(lc0[6]), .odd(frame_odd), .auto_flip(lc0[2]), .enabled(lc1[4:0] == 5'h1f),
    .lw0(take_cpu && bus_we && cpu_maddr[25:16] == 10'h060), .lw1(take_cpu && bus_we && cpu_maddr[25:16] == 10'h061),
    .pal_w(pw_we && (lg_pidx == 13'd0 || lg_pidx[12:10] == 3'b100)),
    .qa(g3d_dbg[10:8]), .qb(g3d_dbg[14:11]), .spec(g3d_dbg[3]),
    .work_valid(g3d_work_valid), .work_clocks(g3d_work), .budget_clocks(g3d_budget),
    .taken(g3d_taken), .missed(g3d_missed), .vb_restart(g3d_vbrst), .late_row(g3d_flags[2]),
    .sd_busy(!mem_ready), .w3d(want_3d), .t3d(take_3d), .tcpu(take_cpu), .tvid(take_vid), .tsnd(take_snd),
    .ttgp(take_tgp), .tiob(take_iob), .p0_wait(p_valid[0] && !p_ready[0]), .p1_wait(p_valid[1] && !p_ready[1]),
    .m_valid(lg_valid), .m_addr(lg_addr), .m_wdata(lg_wdata), .m_ready(take_log)
  );
  assign want_log = lg_valid;
`else
  assign want_log = 1'b0;
  assign lg_addr  = '0;
  assign lg_wdata = '0;
`endif

  // five bits a channel to eight (pal5bit), halved when the colour says so
  function automatic logic [7:0] c8(input logic [4:0] v, input logic half);
    c8 = half ? {1'b0, v, v[4:3]} : {v, v[4:2]};
  endfunction
  assign poly_hit = g3d_q[16];
  wire   poly_above = g3d_q[17];         // a dot of the 0x41 pass: over the tile layers
  assign poly_rgb = {c8(g3d_q[14:10], g3d_q[15]), c8(g3d_q[9:5], g3d_q[15]), c8(g3d_q[4:0], g3d_q[15])};

  m1_video video (
    .clk, .ce_pix, .rst_n, .tim_rst_n(!rst_vt), .h_short(fast60),
    .tile_mask(14'h3fff),
    .tram_addr, .tram_data,
    .char_req, .char_addr, .char_data(mem_rdata), .char_ack,
    .pal_addr, .pal_data,
    .poly_rgb, .poly_hit, .poly_above,
    .vid_hpos(hpos), .vid_vpos(vpos),
    .vid_r(vid_rgb[23:16]), .vid_g(vid_rgb[15:8]), .vid_b(vid_rgb[7:0]),
    .vid_hs, .vid_vs, .vid_hb, .vid_vb,
    .vblank_irq(vblank_raw),
    .ls_take, .ls_line,
    .dbg_fetches(), .dbg_overruns(), .dbg_layer_px(), .dbg_ctrl(), .dbg_layer_have()
  );
  // the scroll registers as the interrupt routine of this frame wrote them (see m1_video)
  defparam video.CFG_LATE = 1'b1;
  defparam video.timing.H_TOTAL = 632;
  defparam video.timing.V_TOTAL = 408;
  defparam video.V_LINES = 408;

endmodule
