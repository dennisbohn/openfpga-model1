// SPDX-License-Identifier: GPL-3.0-or-later
//
// m1_pocket: m1_sys on the Analogue Pocket. Everything here is the Pocket's side of it: the
// SDRAM behind the system's memory port, the two PSRAMs behind the 3D layer's ports, the
// memory image the APF loads, the picture carried over into the dot clock the APF wants, the
// buttons, and the sound as an I2S stream.
//
// LOADING. The APF holds reset_n low and writes the image (tools/make_image.py, one data
// slot at bridge address 1000_0000) word by word, at least 88 clocks apart; each word is one
// SDRAM write. The bridge's words are big-endian, the memory's little-endian.
//
// PSRAM. Two psram_burst (rtl/psram), one per chip: PSRAM 0 holds the polygon ROM (the 3D
// layer's channel 0; for a game whose polygon ROM is 12 MB at most - the description's configuration
// bit 5 - the 3D layer also writes its last 4 MB, rtl/g3d/g3d_mem.sv), PSRAM 1 the 3D layer's work
// area (channel 1). Their chip clocks are
// outputs 1 and 2 of the SDRAM PLL at 11.11 ns, read capture 2: the middle of the window the
// PSRAM test build measured on the Pocket. While reset_n is low (loading, leaving the core)
// both are parked: BCR back to the power-on value, clock stopped.
// The polygon ROM comes with the image (bytes 1C00000-2BFFFFF) into the SDRAM; when reset_n
// has risen, the SDRAM is ready and PSRAM 0 configured, psram_copy copies those 16 MB to
// PSRAM 0 (about a quarter of a second). The system stays in reset until the copy is done, so
// the 3D layer never reads PSRAM 0 before it holds the ROM.
//
// SOUND. tools/build_pocket.sh writes m1_build.vh next to the Quartus project; with
// M1_NO_SOUND defined there (NOSOUND=1) m1_sys is built without the sound board.
//
// PICTURE. m1_sys makes one dot every five clocks of clk; the APF wants the dots on a clock
// of their own (clk_vid, 14.85 MHz from a PLL on the same 74.25 MHz, so the two rates are
// equal and only the phase is unknown). A small two-clock FIFO carries them over. The APF's
// sync inputs are pulses of one dot at the start of each sync, and the colour is black
// outside the picture. (The diagnostic strip of the first device runs is gone: rtl/m1/m1_log.sv
// records what is needed now.)
`include "m1_build.vh"
module m1_pocket (
    input  wire         clk,                // clk_74a
    input  wire         reset_n,            // low while the APF loads

    input  wire         bridge_wr,
    input  wire         bridge_rd,
    input  wire [31:0]  bridge_addr,
    input  wire [31:0]  bridge_wr_data,
    output reg  [31:0]  bridge_rd_data = 32'd0,  // SDRAM words of 1000_0000.. (the saves)
    input  wire         docked,             // the Pocket sits in the Dock (APF notice 00B2)
    // the APF's target command "data slot read" and its table of slots: not used (the core's own loader, which
    // read the ROM set's files with it, is gone since 2026-11-28)
    output wire         t_read,
    output wire [15:0]  t_id,
    output wire [31:0]  t_off,
    output wire [31:0]  t_len,
    input  wire         t_ack,
    input  wire         t_done,
    input  wire [2:0]   t_err,
    output wire [5:0]   dt_addr,
    input  wire [31:0]  dt_q,

    input  wire [31:0]  cont1_key,
    input  wire [31:0]  cont1_joy,          // analog sticks (a docked controller of type 3)
    input  wire [15:0]  cont1_trig,         // analog triggers
    input  wire [31:0]  cont2_key,          // a second controller (in the Dock): player 2
    input  wire [31:0]  cont2_joy,

    output wire [12:0]  dram_a,
    output wire [1:0]   dram_ba,
    output wire [15:0]  dram_dq_o,
    output wire         dram_dq_oe,
    input  wire [15:0]  dram_dq_i,
    output wire [1:0]   dram_dqm,
    output wire         dram_cke,
    output wire         dram_ras_n,
    output wire         dram_cas_n,
    output wire         dram_we_n,
    input  wire         sdram_pll_locked,   // also the PSRAM clocks' PLL
    output wire         sdram_ready,

    // the PSRAM chips: pins of the IO cells (core_top makes the chip clocks from ck_en and
    // feeds A/DQ back through DDIO input registers on clk)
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

    input  wire         clk_40,             // 40 MHz, not related to clk (41.6 MHz while snd_fast)
    output wire         snd_fast,           // the setting "Refresh rate: 60 Hz", for clk_40's source
    // the SRAM (the sound board's program, rtl/m1/m1_sndrom.sv), on clk_40
    output wire [16:0]  sram_a,
    output wire [15:0]  sram_dq_out,
    output wire         sram_dq_oe,
    input  wire [15:0]  sram_dq_in,
    output wire         sram_oe_n,
    output wire         sram_we_n,
    input  wire         clk_vid,
    output reg  [23:0]  video_rgb,
    output reg          video_de,
    output reg          video_hs,
    output reg          video_vs,

    output wire         audio_mclk,
    output wire         audio_lrck,
    output wire         audio_dac
);
  // ------------------------------------------------------------------ the image
  reg         ld_valid = 1'b0;
  reg  [25:2] ld_addr;
  reg  [31:0] ld_data;
  wire        job_ready;
  wire        ld_hit = bridge_wr && bridge_addr[31:26] == 6'b000100;
  // THE GAME'S IMAGE (data slot 7, <game>.bin: the memory 000_0000 - 2BF_FFFF as the loader would leave it,
  // made on a PC from the MAME set) comes through a window of its own, 1400_0000: the same memory, but what
  // the Pocket loads from files of their own is left alone - the backup RAM (040_0000 - 040_FFFF, the .sav),
  // the settings as loaded (140_5000, the .eep) and the input rules (140_6000). So the order in which the
  // Pocket loads the slots does not matter, and an image can never overwrite a save.
  wire        ld_img  = bridge_wr && bridge_addr[31:26] == 6'b000101;
  wire        ld_keep = bridge_addr[25:16] == 10'h040 || bridge_addr[25:12] == 14'h1405 || bridge_addr[25:12] == 14'h1406
                     || bridge_addr[25:12] == 14'h1407;      // (140_7000: the cheats' rules, data slot 4; 140_7400: the
                                                               //  settings' table, data slot 6)
  always @(posedge clk) begin
    if (ld_hit || (ld_img && !ld_keep)) begin
      ld_valid <= 1'b1;
      ld_addr  <= bridge_addr[25:2];
      ld_data  <= {bridge_wr_data[7:0], bridge_wr_data[15:8], bridge_wr_data[23:16], bridge_wr_data[31:24]};
    end else if (job_ready) ld_valid <= 1'b0;
  end

  // ------------------------------------------------------------------ the game
  // The APF loads everything itself while reset_n is low: the game's image (data slot 7, above), its
  // description (slot 5, to 13FC_0000; tools/gamefile.py), the saves and the input rules. When reset_n has
  // risen the clearing, the ROM copy and the EEPROM fix run, and the system leaves reset into the game.
  // Of the description the core takes one word, the game's configuration (the file's third word, low byte;
  // the Pocket sends a file's first byte in a word's top byte): bit 0 the sound board has two program ROMs and
  // 4 MB of samples for each MultiPCM, bit 1 the controls are a stick and three buttons, bit 2 flight
  // controls, bit 3 the music board, bit 4 the second I/O board with Wing War's controls, bit 5 the polygon ROM
  // is 12 MB at most (PSRAM 0's last 4 MB are the 3D layer's then, rtl/g3d/g3d_mem.sv). It is forgotten
  // when a loading begins (another game chosen from inside the core does not configure the FPGA again).
  // (Until 2026-11-28 the V60 ran a loader of the core's own first, rtl/m1/m1_boot.sv, which fetched the ROM
  // set's files from a ZIP; with the image it had nothing left to do.)
  reg  [7:0]  boot_cfg = 8'd0;
  reg         cfg_rn = 1'b1;
  always @(posedge clk) begin
    cfg_rn <= reset_n;
    if (!reset_n && cfg_rn) boot_cfg <= 8'd0;
    if (ld_hit && bridge_addr[25:2] == 24'hFF0002) boot_cfg <= bridge_wr_data[31:24];
  end
  wire        go  = reset_n;                // the game's phase
  wire        ldv = ld_valid;               // a loading write has the memory
  assign      t_read = 1'b0;
  assign      t_id = 16'd0;
  assign      t_off = 32'd0;
  assign      t_len = 32'd0;
  assign      dt_addr = 6'd0;

  // ------------------------------------------------------------------ the system
`ifdef M1_NO_SOUND
  localparam bit SOUND = 1'b0;
`else
  localparam bit SOUND = 1'b1;
`endif
  wire        rom_done;                 // the polygon ROM is in PSRAM 0
  reg         sys_rst = 1'b1;
  wire        t1_fin;                   // the PSRAM 1 self-test is over (diagnostic)
  wire        clr_done;                 // the memory behind the image is cleared
  wire        clr_job;                  // ... and a clearing write waits
  wire        ee_done;                  // the settings EEPROM's MONITOR value is set
  wire        ee_job, br_job;           // the EEPROM fix's and the bridge reads' SDRAM jobs
  wire        ch_job, ch_hold;          // the cheats' writes (rtl/m1/m1_cheat.sv), and their pass: the memory is theirs
  wire [21:0] ch_addr;
  wire [31:0] ch_wdata;
  wire [3:0]  ch_mask;
  wire        soft_rst;                 // the game restarts (the core menu's Display changed)
  always @(posedge clk) sys_rst <= !reset_n || !sdram_ready || ld_valid || !t1_fin || soft_rst
                                   || !rom_done || !clr_done || !ee_done;

  wire        mem_valid, mem_write, mem_rvalid;
  wire [25:2] mem_addr;
  wire [31:0] mem_wdata, mem_rdata;
  wire [3:0]  mem_mask;
  wire [2:0]  mem_tag;
  wire signed [15:0] snd_l, snd_r;      // on clk_40
  wire        au_take;                  // the sound output asks for a pair (clk_40)
  wire [2:0]  rd_tag;
  wire        rd_valid;
  wire        cp_job;                   // the ROM copy's SDRAM job
  wire [25:2] cp_addr;
  wire        cp_tag = rd_tag == 3'd7;  // a word for the copy
  wire        ce_pix, hs, vs, hb, vb;
  // the 3D layer's PSRAM ports, channel 0 the polygon ROM, 1 the work area
  wire [1:0]        p_valid, p_write;
  wire [1:0][21:0]  p_addr;
  wire [1:0][6:0]   p_len;
  wire [1:0][3:0]   p_bskip;
  wire [1:0][31:0]  p_wdata;
  wire [1:0]        p_ready, p_take, p_rvalid;
  wire [1:0][31:0]  p_rdata;
  wire [15:0] g3d_pictures;
  wire [2:0]  g3d_flags;
  wire [23:0] g3d_work, g3d_budget;
  wire        g3d_work_valid, g3d_missed, g3d_taken, g3d_vbrst, g3d_spec;
  wire [23:0] rgb;

  // Select: coin, Start: start, B: accelerator, Y: brake (as in Mario Kart), left/right: the
  // wheel, R/L: shift up/down, A: VR1 red, X: VR4 green, up: VR3 yellow, down: VR2 blue (the
  // test menu's red and green on labelled keys, core/input.json). The test switch: L and R held
  // together for half a second - or L alone where the game leaves both free (Virtua Fighter).
  // In a game's test menu X is SERVICE and A the test switch. Below, THE TEST SWITCH.
  wire k_up = cont1_key[0], k_down = cont1_key[1], k_left = cont1_key[2], k_right = cont1_key[3];
  wire k_a = cont1_key[4], k_b = cont1_key[5], k_x = cont1_key[6], k_y = cont1_key[7];
  // in a game's test menu A and B are the menu's "enter" and "select" (m1_testkey, tm_in) and nothing else; every
  // other key stays the game's (the user, 2026-12-05: the music test wants Start and the shift)
  wire g_a, g_b;
  wire k_l = cont1_key[8], k_r = cont1_key[9], k_select = cont1_key[14], k_start = cont1_key[15];

  // A docked controller with analog parts (type 3 in cont1_key[31:28]): the left stick's X is
  // the wheel (0 left .. 255 right, the middle 128, a small dead zone), the right trigger the
  // accelerator and the left one the brake, as far as they are pressed further than the buttons B
  // and Y would give. A pedal at rest reads 30, as in MAME (its default for both pedals).
  // THE STICK WINS while it is out of its dead zone, and the d-pad's wheel (or flight stick) waits in the
  // middle meanwhile (2026-12-06). Until then the d-pad won whenever it was pressed; the user found the steering
  // odd with an analog controller unless "Smooth Steering" (gone since) was 0 - as it is if the Pocket reports
  // a docked controller's stick on the d-pad bits as well: pushed far, the wheel jumped from the stick's place
  // to the d-pad's slow way out. (Analogue's docs do not say whether it does.)
  wire        k_analog = cont1_key[31:28] == 4'h3;
  wire [7:0]  stick_x  = cont1_joy[7:0];
  wire        stick_in = stick_x > 8'h70 && stick_x < 8'h90;
  wire [7:0]  ltrig    = cont1_trig[7:0], rtrig = cont1_trig[15:8];
  // THE INPUT HELPER (m1_inlayer; its table is the file vr_input.bin, loaded to 140_6000, tools/inlayer.py):
  // while it is on, the game's switches come from it, and in the modes with a wheel list (course
  // select, name entry) the wheel too; there the stick counts as left/right once it is more
  // than half way out. Off (the core's setting, or an image without a table): the keys as
  // wired here, A, X, up, down the four view buttons.
  reg         il_on = 1'b1;       // the core's setting "Selection Helper" (5000_000C bit 0): the menus' wheel help
  // (the setting "Refresh rate: 60 Hz" is gone, 2026-11-27, the user's decision: the music board did not
  // follow it, and it was one more thing to keep working)
  wire        fast60 = 1'b0;
  wire        vb_held;                    // the blanking interrupt was held back (m1_sys dbg_vbhold)
  assign      snd_fast = 1'b0;
  // THE TEST MENU'S KEYS (rtl/m1/m1_testkey.sv, the instance is at THE CORE MENU below). Into the menu: the core
  // menu's "Test button" only. While a game is in its test menu (the module sees that: the game sends the
  // coprocessor no commands then, and when it starts anew it sets up the I/O board) B is "select" and A "enter"
  // in every game and nothing else (g_a, g_b: the game's A and B); every other key stays the game's, but for
  // Wing War's view key X (its menu takes View 1 and 2) - the user, 2026-12-05. tm_layer: the game's menu wants
  // SERVICE and the test switch (all but the racing games, which take their view buttons).
  wire        tm_layer = boot_cfg[1] || boot_cfg[2];
  wire        test_sw, k_svc, tgp_cmd, io_init;
  wire        tm_in;                      // the game is in its test menu
  assign      g_a = k_a && !tm_in;
  assign      g_b = k_b && !tm_in;

  wire        il_active, il_take;
  wire [15:0] il_g;
  wire [7:0]  il_wheel;
  wire [1:0]  il_pass;
  wire        il_left  = k_left  || (k_analog && stick_x < 8'h40);
  wire        il_right = k_right || (k_analog && stick_x > 8'hC0);
  reg         il_vb = 1'b0;
  // (the system's write a clock later: off the memory port's path)
  reg         il_wr = 1'b0;
  reg  [25:2] il_wa;
  reg  [31:0] il_wd;
  reg  [3:0]  il_wm;
  always @(posedge clk) begin
    il_vb <= vb;
    il_wr <= mem_valid && mem_write && job_ready && !ldv && !br_job && !cp_job && !clr_job && !ee_job && !ch_hold;
    il_wa <= mem_addr; il_wd <= mem_wdata; il_wm <= mem_mask;
  end
  // (another game chosen from inside the core restarts it without the FPGA being configured again - data slot
  // 0's parameter bit 7 - so the table of the game before is still here: it counts only if the Pocket has
  // written one since the reset began; a game without rules gets none)
  reg         il_have = 1'b0, il_rn = 1'b1;
  reg         rp_set = 1'b0;
  reg  [7:0]  lv_rate = 8'd0, lv_rest = 8'd0;                   // the thrust lever's (m1_lever, below)
  always @(posedge clk) begin
    il_rn <= reset_n;
    if (!reset_n && il_rn) il_have <= 1'b0;
    if (ld_hit && bridge_addr[25:2] == 24'h501800) il_have <= 1'b1;      // the table's first word (1140_6000)
    // the table's word 32 (1140_6080; not the helper's): two of its bytes are the thrust lever's of a game with
    // flight controls - counts a frame (0: 4) and where it goes back to without a key (0: it stays where it is
    // put); the other two are unused (they were the steering's rates, at last the game's own number for "Smooth
    // Steering", which is gone since 2026-12-06)
    if (!reset_n && il_rn) begin rp_set <= 1'b0; lv_rate <= 8'd0; lv_rest <= 8'd0; end
    if (ld_hit && bridge_addr[25:2] == 24'h501820) begin
      rp_set <= 1'b1;
      lv_rate <= bridge_wr_data[15:8]; lv_rest <= bridge_wr_data[7:0];
    end
  end
  m1_inlayer inlayer (
    .clk(clk), .rst(sys_rst), .enable(il_have), .nowheel(!il_on),
    .cfg_we(ld_hit && bridge_addr[25:8] == 18'h14060), .cfg_addr(bridge_addr[7:2]),
    .cfg_data({bridge_wr_data[7:0], bridge_wr_data[15:8], bridge_wr_data[23:16], bridge_wr_data[31:24]}),
    .wr(il_wr), .wr_addr(il_wa), .wr_data(il_wd), .wr_mask(il_wm),
    .frame(vb && !il_vb), .keys({cont1_key[15:6], g_b, g_a, il_right, il_left, cont1_key[1:0]}),
    .active(il_active), .g(il_g), .wheel_take(il_take), .wheel(il_wheel), .pass_lr(il_pass));
  // THE D-PAD'S WHEEL: left and right put the wheel to 20 / E0 at once, and it is back in the middle at once when
  // they are let go. (From 2026-11-28 to 2026-12-06 it turned there over a number of frames, the core menu's
  // "Smooth Steering", rtl/m1/m1_wheel.sv; the user had it taken out: with an analog controller it had to be
  // switched off, and the room is wanted.)
  wire        a_use = k_analog && !stick_in && il_pass == 2'b11;     // the stick steers (see above)
  wire [7:0]  wd    = (k_left && il_pass[0]) ? 8'h20 : (k_right && il_pass[1]) ? 8'he0 : 8'h80;
  wire [7:0]  wheel = il_take ? il_wheel : a_use ? stick_x : wd;
  // FLIGHT CONTROLS (the description's configuration bit 2; Star Wars, player 1 only): the stick
  // on the d-pad, or on a docked controller's left stick (a small dead zone; the stick wins while it is out).
  // The d-pad puts it to 27/227 at once and back to the middle 127 when let go (over the core menu's number
  // of frames from 2026-12-04 to 2026-12-06, m1_ramp), X reversed as MAME's port: left is 227.
  // The throttle: R opens it and L
  // closes it, between 200 (closed, MAME's rest) and 28 (open) - 4 a frame, and it stays where it
  // is put, unless the game's input rules say how fast it moves and where it rests (m1_lever:
  // Star Wars Arcade wants its lever thrown, not moved); a docked controller's triggers move it
  // as far as they are pulled (m1_lever). A, B, X: buttons 1-3.
  // Player 2's stick (the board's channels 4 and 5): below, PLAYER 2.
  wire        fly = boot_cfg[2];
  wire [7:0]  fly_t;                    // the lever as the board gets it
  m1_lever lever (.clk, .tick(vb && !il_vb), .open(k_r), .shut(k_l),
                  .step((rp_set && lv_rate != 8'd0) ? lv_rate : 8'd4), .spring(rp_set && lv_rest != 8'd0),
                  .rest(lv_rest), .analog(k_analog), .t_open(rtrig), .t_shut(ltrig), .pos(), .out(fly_t));
  // WING WAR (configuration bit 4, with the second I/O board; MAME's wingwar ports): the stick over the whole
  // range around 128 (X reversed too), the throttle 1 (closed) to 255, not reversed. B the machine gun, A the
  // missile, Y the smoke; X steps through the four view buttons (each press the next one's button, held as long
  // as X is).
  wire        ww = boot_cfg[4];
  reg  [1:0]  ww_view = 2'd3;
  reg         ww_xd = 1'b0;
  always @(posedge clk) begin ww_xd <= k_x; if (k_x && !ww_xd && !tm_in) ww_view <= ww_view + 2'd1; end
  // (silent in the test menu: Wing War's menu takes View 1 as enter and View 2 as select)
  wire [3:0]  ww_v = {4{ww && k_x && !tm_in}} & (4'b0001 << ww_view);
  wire [7:0]  stick_y  = cont1_joy[15:8];
  wire        ax_out = k_analog && !stick_in;                             // the stick's axis is out of its dead zone
  wire        ay_out = k_analog && !(stick_y > 8'h70 && stick_y < 8'h90);
  wire [7:0]  fx = k_left ? (ww ? 8'd255 : 8'd227) : k_right ? (ww ? 8'd0 : 8'd27) : (ww ? 8'd128 : 8'd127);
  wire [7:0]  fy = k_up ? (ww ? 8'd0 : 8'd27) : k_down ? (ww ? 8'd255 : 8'd227) : (ww ? 8'd128 : 8'd127);
  // (the four scalings - both players' sticks - in the FPGA's multiplier blocks, of which two thirds were
  // unused, not in logic cells: 2026-12-03)
  (* multstyle = "dsp" *) wire [12:0] ax25 = {5'd0, stick_x} * 13'd25;       // * 200 / 256
  (* multstyle = "dsp" *) wire [12:0] ay25 = {5'd0, stick_y} * 13'd25;
  wire [7:0]  fly_x  = !ax_out ? fx : ww ? ~stick_x : 8'd227 - ax25[12:5];
  wire [7:0]  fly_y  = !ay_out ? fy : ww ? stick_y : 8'd27 + ay25[12:5];
  // (Registers on this way - in m1_lever - and at the ADC's inputs below: they are values of a hand, a clock
  // later is nothing, and the way from the pad through the scalings into the I/O board's ADC was the one path
  // that missed timing when Wing War's throttle came, 2026-11-28.)
  // (200 closed .. 28 open -> 1 .. 255: one and a half times the way)
  wire [7:0]  ww_o   = 8'd200 - fly_t;
  wire [8:0]  ww_s   = {1'b0, ww_o} + {2'b00, ww_o[7:1]} + 9'd1;
  wire [7:0]  ww_t   = ww_s[8] ? 8'd255 : ww_s[7:0];

  wire [7:0]  accel_b  = g_b ? 8'hff : 8'h30;
  wire [7:0]  brake_b  = k_y ? 8'hff : 8'h30;
  wire [7:0]  accel    = (k_analog && rtrig > accel_b) ? rtrig : accel_b;
  wire [7:0]  brake    = (k_analog && ltrig > brake_b) ? ltrig : brake_b;

  // PLAYER 2 (2026-12-03): a second controller - there is one only in the Dock; without it cont2_* are zero and
  // nothing is pressed.
  //   A game with a stick and three buttons (Virtua Fighter): the board's IN2 as IN1 is for player 1 - the stick
  //   and Y, B, A as buttons 1, 2, 3; Start is START 2 and Select COIN 2 (IN0's bits 5 and 1).
  //   Flight controls without the second I/O board (Star Wars Arcade: the gunner beside the pilot): the stick on
  //   the board's channels 4 and 5 as player 1's on 0 and 1, A and B the buttons 1 and 2 (IN1's bits 2 and 3),
  //   Start is START 2, Select COIN 2. The d-pad puts the stick to its end at once and an analog stick gives
  //   what lies between (the user's rule for this game's controls, 2026-12-02: one to one, values between only
  //   from analog parts).
  wire        k2_up = cont2_key[0], k2_down = cont2_key[1], k2_left = cont2_key[2], k2_right = cont2_key[3];
  wire        k2_a = cont2_key[4], k2_b = cont2_key[5], k2_y = cont2_key[7];
  wire        k2_select = cont2_key[14], k2_start = cont2_key[15];
  wire        k2_analog = cont2_key[31:28] == 4'h3;
  wire [7:0]  s2_x = cont2_joy[7:0], s2_y = cont2_joy[15:8];
  wire        a2x_out = k2_analog && !(s2_x > 8'h70 && s2_x < 8'h90);     // (the stick wins while it is out)
  wire        a2y_out = k2_analog && !(s2_y > 8'h70 && s2_y < 8'h90);
  (* multstyle = "dsp" *) wire [12:0] a2x25 = {5'd0, s2_x} * 13'd25;
  (* multstyle = "dsp" *) wire [12:0] a2y25 = {5'd0, s2_y} * 13'd25;
  wire [7:0]  fly2_x = a2x_out ? 8'd227 - a2x25[12:5] : k2_left ? 8'd227 : k2_right ? 8'd27  : 8'd127;
  wire [7:0]  fly2_y = a2y_out ? 8'd27  + a2y25[12:5] : k2_up   ? 8'd27  : k2_down  ? 8'd227 : 8'd127;
  wire        p2_stick = boot_cfg[1] && !fly;     // player 2 has IN2
  wire        p2_gun   = fly && !ww;              // player 2 is the gunner

  reg  [7:0]  adc_w = 8'h80, adc_a = 8'h30, adc_b = 8'h30, adc_x2 = 8'd127, adc_y2 = 8'd127;
  always @(posedge clk) begin
    adc_w <= fly ? fly_x : wheel;
    adc_a <= fly ? fly_y : accel;
    adc_b <= ww ? ww_t : fly ? fly_t : brake;
    adc_x2 <= p2_gun ? fly2_x : 8'd127;
    adc_y2 <= p2_gun ? fly2_y : 8'd127;
  end

  // The picture's timing runs while the system is in reset: while the Pocket loads a game - the first, or another
  // chosen with "Load Game" - the picture is black, but the Pocket still gets its frames. (Until 2026-11-28 the
  // timing stood still with the system, and the Pocket showed the last frame of the game before under its
  // loading bar.) But the system must START with the timing at its beginning, as it always did: with the timing
  // at any other place Virtua Racing came up in its TEST MODE screen and stayed there (system simulation with
  // +rstlate +vtfree; the game's start depends on when its first vertical blanking comes). So the timing is
  // restarted for one clock just as the system leaves reset: sys_rst falls, a clock later vt_rst is high, and in
  // the clock after that both vt_rst and the system's reset (rst_sys, sys_rst two clocks longer) are low.
  reg         vt_live = 1'b0, vt_rst = 1'b1, sr_d1 = 1'b1, sr_d2 = 1'b1;
  always @(posedge clk) begin
    if (sdram_ready) vt_live <= 1'b1;
    sr_d1  <= sys_rst;
    sr_d2  <= sr_d1;
    vt_rst <= !vt_live || (sr_d1 && !sys_rst);
  end
  wire        rst_sys = sys_rst || sr_d1 || sr_d2;

  wire snd_rom_ok;
  m1_sys #(.SOUND(SOUND), .G3D(1'b1), .SND_SRAM(1'b1)) sys (
    .sram_a, .sram_dq_out, .sram_dq_oe, .sram_dq_in, .sram_oe_n, .sram_we_n, .snd_rom_ok,
    .clk        ( clk ),
    .rst        ( rst_sys ),
    .rst_vt     ( vt_rst ),
    .vclr       ( reset_n && !clr_done ),
    .snd_big    ( boot_cfg[0] ),
    .dsb_on     ( boot_cfg[3] ),
    .io2        ( boot_cfg[4] ),
    .g3d_p0free ( boot_cfg[5] ),
    .clk_40    ( clk_40 ),
    .clk_tgp   ( clk_40 ),
    .mem_valid  ( mem_valid ),
    .mem_ready  ( job_ready && !ldv && !br_job && !cp_job && !clr_job && !ee_job && !ch_hold ),
    .mem_write  ( mem_write ),
    .mem_addr   ( mem_addr ),
    .mem_wdata  ( mem_wdata ),
    .mem_mask   ( mem_mask ),
    .mem_tag    ( mem_tag ),
    .mem_rvalid ( rd_valid && !cp_tag && rd_tag != 3'd6 ),
    .mem_rdata  ( mem_rdata ),
    .mem_rtag   ( rd_tag ),
    .ce_pix     ( ce_pix ),
    .fast60     ( fast60 ),
    .vb_hold_off ( ovl_sel[2] ),
    .dbg_vbhold ( vb_held ),
    .vid_rgb    ( rgb ),
    .vid_hs     ( hs ),
    .vid_vs     ( vs ),
    .vid_hb     ( hb ),
    .vid_vb     ( vb ),
    // a game with a stick and three buttons (the description's configuration bit 1; Virtua
    // Fighter): IN0 coin (Select), test, start; IN1 the stick and Y, B, A as buttons 1, 2, 3
    // in the test menu (tm_in) A and B are SERVICE and the test switch (k_svc, test_sw from m1_testkey), in the
    // racing games VR1 red (IN0 bit 5, selects) on B and VR4 green (IN1 bit 0, enters) on A, there also VR2 blue
    // (bit 6) on left and VR3 yellow (bit 7) on right; all other keys stay the game's (the music test plays
    // with Start, the input test shows every key)
    .in0        ( (boot_cfg[1] || fly) ? ~{ww_v[2:1], ww ? ww_v[0] : k2_start, k_start, k_svc, test_sw,
                                           !ww && k2_select, k_select} :
                  ~((il_active ? il_g[7:0] : {k_up, k_down, g_a, k_start, 3'd0, k_select})
                    | {{3{tm_in}} & {k_right, k_left, k_b}, 2'd0, test_sw, 2'd0}) ),
    .in1        ( ww  ? ~{1'b0, k_y, g_a, g_b, 3'b000, ww_v[3]} :
                  fly ? ~{3'd0, k_x, k2_b, k2_a, g_b, g_a} :
                  boot_cfg[1] ? ~{k_left, k_right, k_up, k_down, 1'b0, g_a, g_b, k_y} :
                  ~((il_active ? il_g[15:8] : {2'b00, k_r, k_l, 3'b000, k_x}) | {7'd0, tm_in && k_a}) ),
    .in2        ( p2_stick ? ~{k2_left, k2_right, k2_up, k2_down, 1'b0, k2_a, k2_b, k2_y} : 8'hff ),
    .adc_wheel  ( adc_w ),
    .adc_accel  ( adc_a ),
    .adc_brake  ( adc_b ),
    .adc3       ( fly ? 8'hff : 8'h00 ),
    .adc4       ( fly ? adc_x2 : 8'hff ),
    .adc5       ( fly ? adc_y2 : 8'hff ),
    .snd_l      ( snd_l ),
    .au_take    ( au_take ),
    .snd_r      ( snd_r ),
    .p_valid    ( p_valid ),
    .p_ready    ( p_ready ),
    .p_write    ( p_write ),
    .p_addr     ( p_addr ),
    .p_len      ( p_len ),
    .p_bskip    ( p_bskip ),
    .p_take     ( p_take ),
    .p_wdata    ( p_wdata ),
    .p_rvalid   ( p_rvalid ),
    .p_rdata    ( p_rdata ),
    .g3d_pictures ( g3d_pictures ),
    .g3d_flags  ( g3d_flags ),
    .g3d_work   ( g3d_work ),
    .g3d_budget ( g3d_budget ),
    .g3d_work_valid ( g3d_work_valid ),
    .g3d_missed ( g3d_missed ),
    .g3d_taken  ( g3d_taken ),
    .g3d_vbrst  ( g3d_vbrst ),
    .g3d_spec   ( g3d_spec ),
    .tgp_cmd    ( tgp_cmd ),
    .io_init    ( io_init ),
    .dbg_pc     ( dbg_pc ),
    .dbg_trap   ( dbg_trap )
  );

  // CLEARING. The memory behind the image (bytes 2C00000-3FFFFFF: the colour RAM, the light
  // parameters, the polygon RAM, ...) is zero when MAME starts, but the Pocket's SDRAM holds
  // whatever was there (power-up, the core before), and the game reads parts of it before it
  // has written them (the first 3D scenes came out as stripes). It is written with zeros once
  // the image is loaded, before the system leaves reset (about a third of a second, beside the
  // ROM copy); again after every reset_n low. NOT the last 256 KB (3FC0000-3FFFFFF): the game's
  // description (data slot 5) lies there.
  reg  [25:2] clr_addr = 24'hB00000;
  reg         clr_end = 1'b0;
  assign      clr_job  = go && sdram_ready && !ld_valid && !clr_end;
  wire        clr_take = clr_job && job_ready && !cp_job && !br_job;
  assign clr_done = clr_end;
  always @(posedge clk) begin
    if (!go) begin clr_end <= 1'b0; clr_addr <= 24'hB00000; end
    else if (clr_take) begin
      clr_addr <= clr_addr + 24'd1;
      if (clr_addr == 24'hFEFFFF) clr_end <= 1'b1;
    end
  end

  // THE CORE MENU (core/interact.json, and a game's own: tools/package.sh): a write to 5000_0000 ("Test button")
  // holds the test switch (IN0 bit 2, MAME's "Service Mode") down for a fifth of a second; 5000_0004 ("Aspect
  // Ratio", Virtua Racing only) is 0 auto, 1 4:3, 2 16:9: the picture the game makes follows its MONITOR setting,
  // which m1_eeset sets before the start - 16:9 when asked for, or with auto when the Pocket sits in the Dock (APF
  // notice 00B2) at the start, else 4:3 - and the scaler mode follows; a MONITOR change in the game's test menu
  // makes the entry follow it. 5000_0200 + 4k: the game's test-menu settings (m1_eeset, below). A change of these
  // while the game runs restarts the game (not the core: the image stays), as a cabinet restarts after its
  // settings changed: the system is held in reset a few clocks and the EEPROM is written again. 5000_0008
  // ("Overlay", test builds): 0 off, 1 the frame times, 2 the diagnostic strip, 3 both. 5000_000C ("Selection
  // Helper": bit 0 the menus' wheel help): above, THE INPUT HELPER. (5000_0010 was "Smooth Steering" until
  // 2026-12-06.) (The entry called "Aspect Ratio" here is "Monitor" in the menu.)
  // 5000_0014 ("Reset Game", 2026-12-04; the user was caught in a test page): the game is started again as after
  // a change of its settings - the system held in reset a few clocks, the image stays.
  reg  [1:0]  disp_sel = 2'd0;
  reg  [2:0]  ovl_sel = 3'd3;             // ([2]: the blanking interrupt is not held back, to compare)
  reg  [23:0] test_cnt = 24'd0;
  // (or the keys: L and R held together for half a second, as long as they stay held - m1_testkey)
  m1_testkey testkey (.clk(clk), .rst(sys_rst), .tick(vb && !il_vb), .busy(tgp_cmd), .boot(io_init), .layer(tm_layer),
                      .k_a(k_a), .k_b(k_b),
                      .start(k_start || cont2_key[15]), .menu(test_cnt != 24'd0),
                      .test_sw(test_sw), .inmenu(tm_in), .service(k_svc));
  reg         rn_d = 1'b0;
  reg         game_wide = 1'b0;                 // the game runs with MONITOR 16:9
  reg  [7:0]  soft_cnt = 8'd0;
  reg         mon_user = 1'b0;          // the test switch was used since the start: an EEPROM change is the user's
  wire        ee_mon_upd, ee_mon_val;   // m1_eeset: the game changed its MONITOR setting
  wire [7:0]  ee_rd_val;                // m1_eeset: a setting's value as the EEPROM holds it
  wire        set_wr  = bridge_wr && bridge_addr[31:5] == 27'h2800010;          // 5000_0200 - 5000_021F
  wire [7:0]  set_new = bridge_wr_data[7:0] | bridge_wr_data[31:24];
  assign      soft_rst = soft_cnt != 8'd0;
  wire [1:0]  disp_new = bridge_wr_data[1:0] | bridge_wr_data[25:24];
  always @(posedge clk) begin
    if (test_cnt != 24'd0) test_cnt <= test_cnt - 24'd1;
    if (bridge_wr && bridge_addr == 32'h5000_0000) test_cnt <= 24'd14_850_000;
    // (the value in the low or the high byte: the bridge's byte order for menu values is
    // not documented, the image's words come big-endian)
    // (3 was "Original (EEPROM)" until 2026-11-28: a value the Pocket may still have kept counts as Auto)
    if (bridge_wr && bridge_addr == 32'h5000_0004) begin
      disp_sel <= (disp_new == 2'd3) ? 2'd0 : disp_new;
      // (not while the loader runs: the restarted loader and a read of the Pocket still under way wrote over
      // the loader itself - review 2026-11-26; the game takes the setting when it starts)
      if (reset_n && rn_d && ((disp_new == 2'd3) ? 2'd0 : disp_new) != disp_sel) soft_cnt <= 8'd255;
    end
    // THE GAME'S TEST MENU CHANGES ITS MONITOR SETTING (2026-11-28, the user's design: the EEPROM is what counts,
    // the core menu follows it): the I/O board writes the EEPROM's word with byte 0A (memory word 501002, its
    // upper half) - after the test switch was used since the start, so that the settings a game makes for itself
    // at its first start are not taken for the user's. The core's value becomes that setting (Auto is left: it
    // would write its own choice over the user's at the next start), and the scaler mode follows at once.
    if (sys_rst) mon_user <= 1'b0;
    else if (test_sw) mon_user <= 1'b1;
    // (2026-11-29: the game's MONITOR field as m1_eeset sees the game write it - Virtua Racing's; Virtua Formula's
    // byte 0A is ADVERTISE SOUND, and it was taken for MONITOR until then)
    if (ee_mon_upd && mon_user && ee_mon_val != game_wide) begin
      disp_sel  <= ee_mon_val ? 2'd2 : 2'd1;
      game_wide <= ee_mon_val;
    end
    // THE CORE MENU'S GAME SETTINGS (5000_0200 + 4k, the game's settings table, tools/settings.py): a change while
    // the game runs restarts it, and m1_eeset writes the new value into the EEPROM before the game starts again
    if (set_wr && reset_n && rn_d && set_new != ee_rd_val) soft_cnt <= 8'd255;
    if (bridge_wr && bridge_addr == 32'h5000_0008) ovl_sel <= bridge_wr_data[2:0] | bridge_wr_data[26:24];
    if (bridge_wr && bridge_addr == 32'h5000_000C) begin
      il_on <= bridge_wr_data[0] | bridge_wr_data[24];
    end
    // "Reset Game"
    if (bridge_wr && bridge_addr == 32'h5000_0014 && reset_n && rn_d) soft_cnt <= 8'd255;
    rn_d <= reset_n;
    if (soft_cnt != 8'd0) soft_cnt <= soft_cnt - 8'd1;
    if ((reset_n && !rn_d) || soft_cnt == 8'd1) game_wide <= disp_sel == 2'd2 || (disp_sel == 2'd0 && docked);
  end

  // SAVES: the Pocket reads the nonvolatile slots (the settings EEPROM at 1140_5000, the backup
  // RAM at 1040_0000, core/data.json) word by word through the bridge when the core quits. The
  // EEPROM's slot is a staging area (m1_eeset takes a valid save over from there at the start):
  // its reads are answered from the live EEPROM at 1140_4000, 1000 bytes below. A
  // read is answered in the next read transaction (the APF reads one word ahead and drops the
  // first answer), so its SDRAM word only has to be there by then. Not while the EEPROM fix runs.
  reg         br_pend = 1'b0, br_wait = 1'b0;
  reg  [25:2] br_addr;
  // (not beside the EEPROM fix, whose read has the same tag: its answers and the bridge's were swapped if
  // both waited - review 2026-11-26)
  wire        ee_runs = go && sdram_ready && !ld_valid && !soft_rst && !ee_done;
  assign br_job = br_pend && !ee_runs;
  // The live EEPROM holds the game's settings only once the fix has copied the save there: until then (the
  // loader runs, or it failed) a read of the settings slot is answered from the slot's own place, the save
  // as it was loaded - or leaving the core while LOADING wrote FF or another game's settings into the
  // save file (review 2026-11-26). ee_live stays through the reset in which the Pocket reads the saves.
  reg         ee_live = 1'b0, ee_rn = 1'b0;
  always @(posedge clk) begin
    ee_rn <= reset_n;
    if (reset_n && !ee_rn) ee_live <= 1'b0;          // a new loading begins
    else if (go && ee_done) ee_live <= 1'b1;
  end
  always @(posedge clk) begin
    // the core menu's Aspect Ratio as the Pocket reads it back (it may have followed the game's test menu)
    if (bridge_rd && bridge_addr == 32'h5000_0004) bridge_rd_data <= {30'd0, disp_sel};
    // ... and the game's settings, as its EEPROM holds them
    if (bridge_rd && bridge_addr[31:5] == 27'h2800010) bridge_rd_data <= {24'd0, ee_rd_val};
    if (bridge_rd && bridge_addr[31:26] == 6'b000100) begin
      br_pend <= 1'b1;
      br_addr <= (bridge_addr[25:7] == 19'h280A0 && ee_live) ? bridge_addr[25:2] - 24'h400 : bridge_addr[25:2];
    end
    else if (br_job && job_ready && !ldv) begin br_pend <= 1'b0; br_wait <= 1'b1; end
    if (br_wait && rd_valid && rd_tag == 3'd6) begin
      br_wait <= 1'b0;
      bridge_rd_data <= {mem_rdata[7:0], mem_rdata[15:8], mem_rdata[23:16], mem_rdata[31:24]};
    end
  end

  // jobs: the loader first, then the bridge's reads (tag 6), the ROM copy's line reads (tag 7),
  // the clearing, the EEPROM fix (tag 6), the system
  wire sel_br  = !ldv && br_job;
  wire sel_cp  = !ldv && !br_job && cp_job;
  wire sel_clr = !ldv && !br_job && !cp_job && clr_job;
  wire sel_ee  = !ldv && !br_job && !cp_job && !clr_job && ee_job;
  wire sel_ch  = !ldv && !br_job && !cp_job && !clr_job && !ee_job && ch_job;     // a cheat's write
  // THE GAME'S SETTINGS IN ITS EEPROM (rtl/m1/m1_eeset.sv, 2026-11-29; it took over m1_eefix's MONITOR): before the
  // system starts (after the image and a saved EEPROM are loaded, and at every restart) the core menu's changes
  // are written into the EEPROM, Virtua Racing's MONITOR gets the Aspect Ratio's choice, and the rest is read back
  // for the menu. Which byte is which setting comes with the game (<game>_settings.bin, data slot 6, 1140_7400:
  // "M1ST", the number of fields and the format, the fields in words 2-9). While the game runs, its own EEPROM
  // writes are followed.
  wire        ee_write;
  wire [25:2] ee_addr;
  wire [31:0] ee_wdata;
  wire        ee_found_wide, ee_has_mon;
  reg         es_rn = 1'b1;
  always @(posedge clk) es_rn <= reset_n;
  wire        show_wide = ee_has_mon && game_wide;   // the scaler mode (a game without MONITOR is shown 4:3)
  m1_eeset eeset (
    .clk(clk), .run(go && sdram_ready && !ld_valid && !soft_rst), .done(ee_done), .clear(!reset_n && es_rn),
    .tab_we(ld_hit && bridge_addr[25:6] == 20'h501D0), .tab_k(bridge_addr[5:2]),
    .tab_data({bridge_wr_data[7:0], bridge_wr_data[15:8], bridge_wr_data[23:16], bridge_wr_data[31:24]}),
    .val_we(set_wr && reset_n && rn_d && set_new != ee_rd_val), .val_k(bridge_addr[4:2]), .val_data(set_new),
    .rd_k(bridge_addr[4:2]), .rd_val(ee_rd_val),
    .monitor(game_wide), .keep(1'b0), .has_monitor(ee_has_mon), .found_wide(ee_found_wide),
    .mon_upd(ee_mon_upd), .mon_val(ee_mon_val),
    .snoop_we(il_wr && il_wa[25:7] == 19'h28080), .snoop_k(il_wa[6:2]), .snoop_d(il_wd), .snoop_m(il_wm),
    .job_valid(ee_job), .job_ready(job_ready && sel_ee), .job_write(ee_write), .job_addr(ee_addr),
    .job_wdata(ee_wdata), .rd_valid(rd_valid && rd_tag == 3'd6 && !br_wait), .rd_data(mem_rdata));

  sdram ram (
    .clk           ( clk ),
    .pll_locked    ( sdram_pll_locked ),
    .reinit        ( 1'b0 ),
    .job_valid     ( ldv || br_job || cp_job || clr_job || ee_job || ch_job || (mem_valid && !ch_hold) ),
    .job_ready     ( job_ready ),
    .job_write     ( ldv || sel_clr || (sel_ee && ee_write) || sel_ch || (!sel_br && !sel_cp && !sel_ee && mem_write) ),
    .job_line      ( sel_cp ),
    .job_addr      ( ld_valid ? ld_addr : sel_br ? br_addr : sel_cp ? cp_addr : sel_clr ? clr_addr :
                     sel_ee ? ee_addr : sel_ch ? {2'b00, ch_addr} : mem_addr ),
    .job_wdata     ( ld_valid ? ld_data : sel_clr ? 32'd0 : sel_ee ? ee_wdata : sel_ch ? ch_wdata : mem_wdata ),
    .job_mask      ( ld_valid ? 4'b1111 : (sel_clr || sel_ee) ? 4'b1111 : sel_ch ? ch_mask : mem_mask ),
    .job_tag       ( ldv ? 3'd0 : sel_br ? 3'd6 : sel_cp ? 3'd7 : sel_clr ? 3'd0 : sel_ee ? 3'd6 : sel_ch ? 3'd0 : mem_tag ),
    .rd_valid      ( rd_valid ),
    .rd_data       ( mem_rdata ),
    .rd_tag        ( rd_tag ),
    .rd_last       ( ),
    .rd_error      ( ),
    .ready         ( sdram_ready ),
    .locked        ( ),
    .writing       ( ),
    .refresh_count ( ),
    .dram_a        ( dram_a ),
    .dram_ba       ( dram_ba ),
    .dram_dq_o     ( dram_dq_o ),
    .dram_dq_oe    ( dram_dq_oe ),
    .dram_dq_i     ( dram_dq_i ),
    .dram_dqm      ( dram_dqm ),
    .dram_cke      ( dram_cke ),
    .dram_ras_n    ( dram_ras_n ),
    .dram_cas_n    ( dram_cas_n ),
    .dram_we_n     ( dram_we_n )
  );

  // ------------------------------------------------------------------ the PSRAMs
  reg  [2:0]  lk_s = 3'd0;
  always @(posedge clk) lk_s <= {lk_s[1:0], sdram_pll_locked};
  wire        ps_rst  = !lk_s[2];               // the chip clocks need the PLL
  wire        ps_park = !reset_n;
  wire        c0_init, c1_init, c0_ready, c0_take, c0_rv;
  wire [31:0] c0_rd;
  wire        cp_req, cp_wtake;
  wire [21:0] cp_paddr;
  wire [6:0]  cp_plen;
  wire [31:0] cp_wdata;
  wire [15:0] cp_blocks;
  wire        cp_write;
  wire [31:0] cp_sum_src, cp_sum_back;

  // PSRAM 0: the copy until the ROM is there, then the 3D layer's channel 0
  psram_burst psram0 (
    .clk(clk), .rst(ps_rst), .park(ps_park), .init_done(c0_init), .parked(), .cap(3'd2), .wr_adj(2'd0),
    .req_valid(rom_done ? p_valid[0] : cp_req), .req_ready(c0_ready),
    .req_write(rom_done ? p_write[0] : cp_write), .req_addr(rom_done ? p_addr[0] : cp_paddr),
    .req_len(rom_done ? p_len[0] : cp_plen), .req_bskip(4'b0000), .wd_take(c0_take), .wdata(rom_done ? p_wdata[0] : cp_wdata),
    .rd_valid(c0_rv), .rd_data(c0_rd),
    .ck_en(cr0_ck_en), .cram_a(cr0_a), .cram_dq_out(cr0_dq_out), .cram_dq_oe(cr0_dq_oe),
    .cram_dq_h(cr0_dq_h), .cram_dq_l(cr0_dq_l), .cram_adv_n(cr0_adv_n), .cram_cre(cr0_cre),
    .cram_ce0_n(cr0_ce0_n), .cram_ce1_n(cr0_ce1_n), .cram_oe_n(cr0_oe_n), .cram_we_n(cr0_we_n),
    .cram_ub_n(cr0_ub_n), .cram_lb_n(cr0_lb_n));
  assign p_ready[0]  = rom_done && c0_ready;
  assign p_take[0]   = rom_done && c0_take;
  assign p_rvalid[0] = rom_done && c0_rv;
  assign p_rdata[0]  = c0_rd;
  assign cp_wtake    = !rom_done && c0_take;

  // DIAGNOSTIC: before the system starts, one whole-chip pass of the PSRAM test build's tester
  // (rtl/psram/psram_tester.sv: bursts, random lengths, single words; about a second) on
  // PSRAM 1, the 3D layer's work area; then the chip is the 3D layer's. Again after reset_n low.
  // Before the system starts, PSRAM 1's words 100000-19FFFF (the 3D layer's colour RAM and light
  // parameters, g3d_mem) are written with zeros, as MAME starts with them: 10,240 bursts of 64
  // words, about 18 ms. Again after reset_n low.
  reg         t1_end = 1'b0;
  wire        t1_ok = 1'b1;
  reg         zc_req = 1'b0, zc_busy = 1'b0;      // a burst is asked for; ... under way
  reg  [13:0] zc_blk = 14'd0;
  reg  [5:0]  zc_w = 6'd0;
  wire        t1_valid = zc_req, t1_write = 1'b1;
  wire [21:0] t1_addr = 22'h100000 + {2'd0, zc_blk, 6'd0};
  wire [6:0]  t1_len = 7'd64;
  wire [31:0] t1_wdata = 32'd0;
  always @(posedge clk) begin
    if (!reset_n) begin t1_end <= 1'b0; zc_req <= 1'b0; zc_busy <= 1'b0; zc_blk <= 14'd0; zc_w <= 6'd0; end
    else if (!t1_end) begin
      if (!zc_busy && c1_init) begin zc_req <= 1'b1; zc_busy <= 1'b1; end
      if (zc_req && c1_ready) zc_req <= 1'b0;
      if (c1_take) begin
        zc_w <= zc_w + 6'd1;
        if (zc_w == 6'd63) begin
          zc_busy <= 1'b0;
          if (zc_blk == 14'd10239) t1_end <= 1'b1;
          else zc_blk <= zc_blk + 14'd1;
        end
      end
    end
  end
  wire        c1_ready, c1_take, c1_rv;
  wire [31:0] c1_rd;
  assign t1_fin = t1_end;
  assign p_ready[1]  = t1_end && c1_ready;
  assign p_take[1]   = t1_end && c1_take;
  assign p_rvalid[1] = t1_end && c1_rv;
  assign p_rdata[1]  = c1_rd;

  psram_burst psram1 (
    .clk(clk), .rst(ps_rst), .park(ps_park), .init_done(c1_init), .parked(), .cap(3'd2), .wr_adj(2'd0),
    .req_valid(t1_end ? p_valid[1] : t1_valid), .req_ready(c1_ready),
    .req_write(t1_end ? p_write[1] : t1_write), .req_addr(t1_end ? p_addr[1] : t1_addr),
    .req_len(t1_end ? p_len[1] : t1_len), .req_bskip(t1_end ? p_bskip[1] : 4'b0000), .wd_take(c1_take), .wdata(t1_end ? p_wdata[1] : t1_wdata),
    .rd_valid(c1_rv), .rd_data(c1_rd),
    .ck_en(cr1_ck_en), .cram_a(cr1_a), .cram_dq_out(cr1_dq_out), .cram_dq_oe(cr1_dq_oe),
    .cram_dq_h(cr1_dq_h), .cram_dq_l(cr1_dq_l), .cram_adv_n(cr1_adv_n), .cram_cre(cr1_cre),
    .cram_ce0_n(cr1_ce0_n), .cram_ce1_n(cr1_ce1_n), .cram_oe_n(cr1_oe_n), .cram_we_n(cr1_we_n),
    .cram_ub_n(cr1_ub_n), .cram_lb_n(cr1_lb_n));

  // the polygon ROM: image bytes 1C00000-2BFFFFF from the SDRAM into PSRAM 0, once the image
  // is loaded; again after every reset_n low
  psram_copy rom_copy (
    .clk(clk), .run(go && sdram_ready && !ld_valid), .done(rom_done), .blocks(cp_blocks),
    .job_valid(cp_job), .job_ready(job_ready && !ldv && !br_job), .job_addr(cp_addr),
    .rd_mine(rd_valid && cp_tag), .rd_data(mem_rdata),
    .req_valid(cp_req), .req_ready(!rom_done && c0_ready), .req_addr(cp_paddr), .req_len(cp_plen),
    .wd_take(cp_wtake), .wdata(cp_wdata),
    .req_write(cp_write), .ps_rvalid(!rom_done && c0_rv), .ps_rdata(c0_rd),
    .sum_src(cp_sum_src), .sum_back(cp_sum_back));
  // the sum of Virtua Racing's polygon ROM (image bytes 1C00000-2BFFFFF as 32-bit words, mod
  // 2^32; a diagnostic of the test builds, other games have other sums)
  localparam [31:0] ROM_SUM = 32'hDA591680;

  // ------------------------------------------------------------------ the picture
  reg         hs_d = 1'b0, vs_d = 1'b0;
  wire        de = !hb && !vb;
  always @(posedge clk) if (ce_pix) begin hs_d <= hs; vs_d <= vs; end

  // the dot counters (the overlay's text is placed with them)
  wire [31:0] dbg_pc;
  wire        dbg_trap;
  reg  [9:0]  dx = 10'd0, dy = 10'd0;
  always @(posedge clk) if (ce_pix) begin
    if (vb) dy <= 10'd0;
    else if (hb && dx != 10'd0) dy <= dy + 10'd1;
    dx <= de ? dx + 10'd1 : 10'd0;
  end
  // the end of each visible line carries the scaler mode (core/video.json: 0 the 4:3 one, 1 the
  // 16:9 one): the APF's end-of-line word, [23:13] the slot, [2:0] 0 "set scaler slot"
  reg         de_d = 1'b0;
  always @(posedge clk) if (ce_pix) de_d <= de;
  wire [23:0] endline = {10'd0, show_wide, 13'd0};
  // the frame times line (rtl/m1/m1_stats.sv) under the diagnostic strip
  wire        txt_on;
  wire [23:0] txt_rgb;
  reg         vb_d1 = 1'b0;
  always @(posedge clk) vb_d1 <= vb;
`ifndef M1_STATS
  // The normal core has neither the frame times line nor the recorder (2026-11-22, for room; test builds:
  // VERILOG_MACRO M1_STATS=1 for the line with core/interact_stats.json's menu entry, M1_LOG=1 for the
  // recorder). (The word LOADING... that stood here while the core's own loader ran went with the loader,
  // 2026-11-28: the Pocket shows its own progress while it loads the image.)
  assign txt_on  = 1'b0;
  assign txt_rgb = 24'd0;
`else
  m1_stats stats (
    .clk(clk), .vb(vb && !vb_d1), .missed(g3d_missed), .taken(g3d_taken), .hold(vb_held), .dx(dx), .dy(dy), .txt_on(txt_on), .txt_rgb(txt_rgb));
`endif
  wire        show_txt   = txt_on && ovl_sel[0];

  // ------------------------------------------------------------------ the cheats
  // The core menu's CHEATS (a game's own menu, Presets/.../Interact; added by tools/cheats.py for a game that has
  // a MAME cheat file): a check box for every cheat of the file, which writes 1 or 0 to 5000_0100 + 4 * cheat.
  // Off when a game is loaded, and the Pocket does not keep them. The rules come with the game
  // (<game>_cheats.bin, data slot 4, 1140_7000); a game without the file has no rules and no entries. Once a
  // frame, as the vertical blanking begins, m1_cheat writes what the cheats that are on ask for.
  // (VERILOG_MACRO M1_NO_CHEATS=1: a build without them, for room - 2026-12-01; package it with CHEATS=0, so
  // that the menus have no entries that do nothing.)
`ifdef M1_NO_CHEATS
  assign ch_job   = 1'b0;
  assign ch_hold  = 1'b0;
  assign ch_addr  = 22'd0;
  assign ch_wdata = 32'd0;
  assign ch_mask  = 4'd0;
`else
  reg  [15:0] ch_en = 16'd0;
  reg         ch_rn = 1'b1;
  always @(posedge clk) begin
    ch_rn <= reset_n;
    if (!reset_n) ch_en <= 16'd0;
    // (the value in either byte order, as the other entries take theirs)
    else if (bridge_wr && bridge_addr[31:6] == 26'h140_0004) ch_en[bridge_addr[5:2]] <= bridge_wr_data[0] | bridge_wr_data[24];
  end
  m1_cheat cheat (
    .clk(clk), .rst(sys_rst), .clear(!reset_n && ch_rn),
    .cfg_we(ld_hit && bridge_addr[25:9] == 17'h0A038), .cfg_addr(bridge_addr[8:2]),
    .cfg_data({bridge_wr_data[7:0], bridge_wr_data[15:8], bridge_wr_data[23:16], bridge_wr_data[31:24]}),
    .enable(ch_en), .tick(vb && !vb_d1), .hold(ch_hold),
    .job_valid(ch_job), .job_ready(job_ready && sel_ch), .job_addr(ch_addr), .job_wdata(ch_wdata), .job_mask(ch_mask));
`endif
  wire [26:0] dot = {vs && !vs_d, hs && !hs_d, de, !de ? (de_d ? endline : 24'd0) :
                     show_txt ? txt_rgb : rgb};

  wire [26:0] dot_q;
  wire        dot_empty;
  wire [3:0]  dot_used;
  reg         dot_run = 1'b0;
  dcfifo #(
    .intended_device_family ( "Cyclone V" ),
    .lpm_type               ( "dcfifo" ),
    .lpm_width              ( 27 ),
    .lpm_numwords           ( 16 ),
    .lpm_widthu             ( 4 ),
    .lpm_showahead          ( "ON" ),
    .overflow_checking      ( "ON" ),
    .underflow_checking     ( "ON" ),
    .rdsync_delaypipe       ( 4 ),
    .wrsync_delaypipe       ( 4 ),
    .use_eab                ( "ON" )
  ) dots (
    .aclr    ( 1'b0 ),
    .wrclk   ( clk ),
    .wrreq   ( ce_pix ),
    .data    ( dot ),
    .wrfull  ( ),
    .rdclk   ( clk_vid ),
    .rdreq   ( dot_run && !dot_empty ),
    .q       ( dot_q ),
    .rdempty ( dot_empty ),
    .rdusedw ( dot_used )
  );
  always @(posedge clk_vid) begin
    if (dot_empty)           dot_run <= 1'b0;       // start again with a few dots in hand
    else if (dot_used >= 4'd4) dot_run <= 1'b1;
    if (dot_run && !dot_empty) begin
      {video_vs, video_hs, video_de, video_rgb} <= dot_q;
    end
    else                       {video_vs, video_hs, video_de, video_rgb} <= 27'd0;
  end

  // ------------------------------------------------------------------ the sound
  // The template's I2S timing on clk: MCLK 12.288 MHz, the bit clock a quarter of it, LRCK
  // 48 kHz, 16 bits, the highest one bit clock after LRCK turns, left while LRCK is low.
  // Once per frame the sound board's pair is asked for (a toggle into its clock, where the
  // pair is held) and taken half a frame later.
  reg [13:0] m_acc = 14'd0;
  reg        mclk = 1'b0;
  reg [7:0]  m_div = 8'd0;
  reg        s_take = 1'b0;
  reg [2:0]  s_take_s;
  reg [31:0] s_hold;
  reg [15:0] cur_l, cur_r, nxt_l, nxt_r;
  // (the pair is computed for the moment it is asked for: m1_sys's au_take, rtl/m1/m1_resamp.sv; it stands
  // 12 clocks later and is taken half a sample period after the request)
  always @(posedge clk_40) s_take_s <= {s_take_s[1:0], s_take};
  assign au_take = s_take_s[2] != s_take_s[1];
  always @(*) s_hold = {snd_l, snd_r};
  always @(posedge clk) begin
    if (m_acc >= 14'd8279) begin                    // 4096 of 12375 clocks: 24.576 MHz
      m_acc <= m_acc - 14'd8279;
      mclk  <= ~mclk;
      if (mclk) begin
        m_div <= m_div + 8'd1;
        if (m_div == 8'hff) begin cur_l <= nxt_l; cur_r <= nxt_r; s_take <= ~s_take; end
        if (m_div == 8'h7f) begin nxt_l <= s_hold[31:16]; nxt_r <= s_hold[15:0]; end
      end
    end else m_acc <= m_acc + 14'd4096;
  end
  wire [4:0]  slot = m_div[6:2];
  wire [15:0] cur  = m_div[7] ? cur_r : cur_l;
  wire [4:0]  bitn = 5'd16 - slot;
  assign audio_mclk = mclk;
  assign audio_lrck = m_div[7];
  assign audio_dac  = (slot >= 5'd1 && slot <= 5'd16) ? cur[bitn[3:0]] : 1'b0;
endmodule
