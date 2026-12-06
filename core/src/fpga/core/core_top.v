//
// User core top-level
//
// Instantiated by the real top-level: apf_top
//

`default_nettype none

module core_top (

//
// physical connections
//

///////////////////////////////////////////////////
// clock inputs 74.25mhz. not phase aligned, so treat these domains as asynchronous

input   wire            clk_74a, // mainclk1
input   wire            clk_74b, // mainclk1 

///////////////////////////////////////////////////
// cartridge interface
// switches between 3.3v and 5v mechanically
// output enable for multibit translators controlled by pic32

// GBA AD[15:8]
inout   wire    [7:0]   cart_tran_bank2,
output  wire            cart_tran_bank2_dir,

// GBA AD[7:0]
inout   wire    [7:0]   cart_tran_bank3,
output  wire            cart_tran_bank3_dir,

// GBA A[23:16]
inout   wire    [7:0]   cart_tran_bank1,
output  wire            cart_tran_bank1_dir,

// GBA [7] PHI#
// GBA [6] WR#
// GBA [5] RD#
// GBA [4] CS1#/CS#
//     [3:0] unwired
inout   wire    [7:4]   cart_tran_bank0,
output  wire            cart_tran_bank0_dir,

// GBA CS2#/RES#
inout   wire            cart_tran_pin30,
output  wire            cart_tran_pin30_dir,
// when GBC cart is inserted, this signal when low or weak will pull GBC /RES low with a special circuit
// the goal is that when unconfigured, the FPGA weak pullups won't interfere.
// thus, if GBC cart is inserted, FPGA must drive this high in order to let the level translators
// and general IO drive this pin.
output  wire            cart_pin30_pwroff_reset,

// GBA IRQ/DRQ
inout   wire            cart_tran_pin31,
output  wire            cart_tran_pin31_dir,

// infrared
input   wire            port_ir_rx,
output  wire            port_ir_tx,
output  wire            port_ir_rx_disable, 

// GBA link port
inout   wire            port_tran_si,
output  wire            port_tran_si_dir,
inout   wire            port_tran_so,
output  wire            port_tran_so_dir,
inout   wire            port_tran_sck,
output  wire            port_tran_sck_dir,
inout   wire            port_tran_sd,
output  wire            port_tran_sd_dir,
 
///////////////////////////////////////////////////
// cellular psram 0 and 1, two chips (64mbit x2 dual die per chip)

output  wire    [21:16] cram0_a,
inout   wire    [15:0]  cram0_dq,
input   wire            cram0_wait,
output  wire            cram0_clk,
output  wire            cram0_adv_n,
output  wire            cram0_cre,
output  wire            cram0_ce0_n,
output  wire            cram0_ce1_n,
output  wire            cram0_oe_n,
output  wire            cram0_we_n,
output  wire            cram0_ub_n,
output  wire            cram0_lb_n,

output  wire    [21:16] cram1_a,
inout   wire    [15:0]  cram1_dq,
input   wire            cram1_wait,
output  wire            cram1_clk,
output  wire            cram1_adv_n,
output  wire            cram1_cre,
output  wire            cram1_ce0_n,
output  wire            cram1_ce1_n,
output  wire            cram1_oe_n,
output  wire            cram1_we_n,
output  wire            cram1_ub_n,
output  wire            cram1_lb_n,

///////////////////////////////////////////////////
// sdram, 512mbit 16bit

output  wire    [12:0]  dram_a,
output  wire    [1:0]   dram_ba,
inout   wire    [15:0]  dram_dq,
output  wire    [1:0]   dram_dqm,
output  wire            dram_clk,
output  wire            dram_cke,
output  wire            dram_ras_n,
output  wire            dram_cas_n,
output  wire            dram_we_n,

///////////////////////////////////////////////////
// sram, 1mbit 16bit

output  wire    [16:0]  sram_a,
inout   wire    [15:0]  sram_dq,
output  wire            sram_oe_n,
output  wire            sram_we_n,
output  wire            sram_ub_n,
output  wire            sram_lb_n,

///////////////////////////////////////////////////
// vblank driven by dock for sync in a certain mode

input   wire            vblank,

///////////////////////////////////////////////////
// i/o to 6515D breakout usb uart

output  wire            dbg_tx,
input   wire            dbg_rx,

///////////////////////////////////////////////////
// i/o pads near jtag connector user can solder to

output  wire            user1,
input   wire            user2,

///////////////////////////////////////////////////
// RFU internal i2c bus 

inout   wire            aux_sda,
output  wire            aux_scl,

///////////////////////////////////////////////////
// RFU, do not use
output  wire            vpll_feed,


//
// logical connections
//

///////////////////////////////////////////////////
// video, audio output to scaler
output  wire    [23:0]  video_rgb,
output  wire            video_rgb_clock,
output  wire            video_rgb_clock_90,
output  wire            video_de,
output  wire            video_skip,
output  wire            video_vs,
output  wire            video_hs,
    
output  wire            audio_mclk,
input   wire            audio_adc,
output  wire            audio_dac,
output  wire            audio_lrck,

///////////////////////////////////////////////////
// bridge bus connection
// synchronous to clk_74a
output  wire            bridge_endian_little,
input   wire    [31:0]  bridge_addr,
input   wire            bridge_rd,
output  reg     [31:0]  bridge_rd_data,
input   wire            bridge_wr,
input   wire    [31:0]  bridge_wr_data,

///////////////////////////////////////////////////
// controller data
// 
// key bitmap:
//   [0]    dpad_up
//   [1]    dpad_down
//   [2]    dpad_left
//   [3]    dpad_right
//   [4]    face_a
//   [5]    face_b
//   [6]    face_x
//   [7]    face_y
//   [8]    trig_l1
//   [9]    trig_r1
//   [10]   trig_l2
//   [11]   trig_r2
//   [12]   trig_l3
//   [13]   trig_r3
//   [14]   face_select
//   [15]   face_start
//   [31:28] type
// joy values - unsigned
//   [ 7: 0] lstick_x
//   [15: 8] lstick_y
//   [23:16] rstick_x
//   [31:24] rstick_y
// trigger values - unsigned
//   [ 7: 0] ltrig
//   [15: 8] rtrig
//
input   wire    [31:0]  cont1_key,
input   wire    [31:0]  cont2_key,
input   wire    [31:0]  cont3_key,
input   wire    [31:0]  cont4_key,
input   wire    [31:0]  cont1_joy,
input   wire    [31:0]  cont2_joy,
input   wire    [31:0]  cont3_joy,
input   wire    [31:0]  cont4_joy,
input   wire    [15:0]  cont1_trig,
input   wire    [15:0]  cont2_trig,
input   wire    [15:0]  cont3_trig,
input   wire    [15:0]  cont4_trig
    
);

// not using the IR port, so turn off both the LED, and
// disable the receive circuit to save power
assign port_ir_tx = 0;
assign port_ir_rx_disable = 1;

// bridge endianness
assign bridge_endian_little = 0;

// cart is unused, so set all level translators accordingly
// directions are 0:IN, 1:OUT
assign cart_tran_bank3 = 8'hzz;
assign cart_tran_bank3_dir = 1'b0;
assign cart_tran_bank2 = 8'hzz;
assign cart_tran_bank2_dir = 1'b0;
assign cart_tran_bank1 = 8'hzz;
assign cart_tran_bank1_dir = 1'b0;
assign cart_tran_bank0 = 4'hf;
assign cart_tran_bank0_dir = 1'b1;
assign cart_tran_pin30 = 1'b0;      // reset or cs2, we let the hw control it by itself
assign cart_tran_pin30_dir = 1'bz;
assign cart_pin30_pwroff_reset = 1'b0;  // hardware can control this
assign cart_tran_pin31 = 1'bz;      // input
assign cart_tran_pin31_dir = 1'b0;  // input

// link port is unused, set to input only to be safe
// each bit may be bidirectional in some applications
assign port_tran_so = 1'bz;
assign port_tran_so_dir = 1'b0;     // SO is output only
assign port_tran_si = 1'bz;
assign port_tran_si_dir = 1'b0;     // SI is input only
assign port_tran_sck = 1'bz;
assign port_tran_sck_dir = 1'b0;    // clock direction can change
assign port_tran_sd = 1'bz;
assign port_tran_sd_dir = 1'b0;     // SD is input and not used

// the PSRAMs (cram0, cram1) are driven below, by the Model 1 (3D layer) or the PSRAM test build;
// the SRAM is not used
assign dbg_tx = 1'bZ;
assign user1 = 1'bZ;
assign aux_scl = 1'bZ;
assign vpll_feed = 1'bZ;


// for bridge write data, we just broadcast it to all bus devices
// for bridge read data, we have to mux it
// add your own devices here
wire    [31:0]  m1_bridge_rd_data;      // the Model 1 core's SDRAM words (its saves)
always @(*) begin
    casex(bridge_addr)
    default: begin
        bridge_rd_data <= 0;
    end
    32'h1xxxxxxx: begin
        bridge_rd_data <= m1_bridge_rd_data;
    end
    32'h5xxxxxxx: begin                         // the core menu's values that the Pocket reads back
        bridge_rd_data <= m1_bridge_rd_data;
    end
    32'hF8xxxxxx: begin
        bridge_rd_data <= cmd_bridge_rd_data;
    end
    endcase
end


//
// host/target command handler
//
    wire            reset_n;                // driven by host commands, can be used as core-wide reset
    wire    [31:0]  cmd_bridge_rd_data;
    
// bridge host commands
// synchronous to clk_74a
    wire            status_boot_done = pll_core_locked_s; 
    wire            status_setup_done = pll_core_locked_s; // rising edge triggers a target command
    wire            status_running = reset_n; // we are running as soon as reset_n goes high

    // a slot write waits for the SDRAM to be ready (it may be loaded there), at most 2^21
    // clocks (28 ms), so an SDRAM that never comes up does not stop the core from loading
    wire            sdram_ready;
    reg     [21:0]  slot_wait = 0;
    wire            slot_wait_done = slot_wait[21];

    wire            dataslot_requestread;
    wire    [15:0]  dataslot_requestread_id;
    wire            dataslot_requestread_ack = 1;
    wire            dataslot_requestread_ok = 1;

    wire            dataslot_requestwrite;
    wire    [15:0]  dataslot_requestwrite_id;
    wire    [31:0]  dataslot_requestwrite_size;
    wire            dataslot_requestwrite_ack = sdram_ready || slot_wait_done;
    wire            dataslot_requestwrite_ok = 1;

    wire            dataslot_update;
    wire    [15:0]  dataslot_update_id;
    wire    [31:0]  dataslot_update_size;
    
    wire            dataslot_allcomplete;

always @(posedge clk_74a) begin
    if(!dataslot_requestwrite) slot_wait <= 0;
    else if(!slot_wait_done) slot_wait <= slot_wait + 1'b1;
end

    wire     [31:0] rtc_epoch_seconds;
    wire     [31:0] rtc_date_bcd;

    wire     [31:0] rtc_time_bcd;
    wire            rtc_valid;

    wire            savestate_supported;
    wire    [31:0]  savestate_addr;
    wire    [31:0]  savestate_size;
    wire    [31:0]  savestate_maxloadsize;

    wire            savestate_start;
    wire            savestate_start_ack;
    wire            savestate_start_busy;
    wire            savestate_start_ok;
    wire            savestate_start_err;

    wire            savestate_load;
    wire            savestate_load_ack;
    wire            savestate_load_busy;
    wire            savestate_load_ok;
    wire            savestate_load_err;
    
    wire            osnotify_inmenu;
    wire            osnotify_docked;

// bridge target commands
// synchronous to clk_74a

    wire            target_dataslot_read;       // the Model 1 loader's (rtl/m1/m1_boot.sv)
    reg             target_dataslot_write;
    reg             target_dataslot_getfile;    // require additional param/resp structs to be mapped
    reg             target_dataslot_openfile;   // require additional param/resp structs to be mapped
    
    wire            target_dataslot_ack;        
    wire            target_dataslot_done;
    wire    [2:0]   target_dataslot_err;

    wire    [15:0]  target_dataslot_id;
    wire    [31:0]  target_dataslot_slotoffset;
    wire    [31:0]  target_dataslot_bridgeaddr = 32'h2000_0000;
    wire    [31:0]  target_dataslot_length;
    
    wire    [31:0]  target_buffer_param_struct; // to be mapped/implemented when using some Target commands
    wire    [31:0]  target_buffer_resp_struct;  // to be mapped/implemented when using some Target commands
    
// bridge data slot access
// synchronous to clk_74a

    wire    [5:0]   m1_dt_addr;
    wire    [9:0]   datatable_addr = {4'd0, m1_dt_addr};
    wire            datatable_wren = 0;
    wire    [31:0]  datatable_data = 0;
    wire    [31:0]  datatable_q;

core_bridge_cmd icb (

    .clk                ( clk_74a ),
    .reset_n            ( reset_n ),

    .bridge_endian_little   ( bridge_endian_little ),
    .bridge_addr            ( bridge_addr ),
    .bridge_rd              ( bridge_rd ),
    .bridge_rd_data         ( cmd_bridge_rd_data ),
    .bridge_wr              ( bridge_wr ),
    .bridge_wr_data         ( bridge_wr_data ),
    
    .status_boot_done       ( status_boot_done ),
    .status_setup_done      ( status_setup_done ),
    .status_running         ( status_running ),

    .dataslot_requestread       ( dataslot_requestread ),
    .dataslot_requestread_id    ( dataslot_requestread_id ),
    .dataslot_requestread_ack   ( dataslot_requestread_ack ),
    .dataslot_requestread_ok    ( dataslot_requestread_ok ),

    .dataslot_requestwrite      ( dataslot_requestwrite ),
    .dataslot_requestwrite_id   ( dataslot_requestwrite_id ),
    .dataslot_requestwrite_size ( dataslot_requestwrite_size ),
    .dataslot_requestwrite_ack  ( dataslot_requestwrite_ack ),
    .dataslot_requestwrite_ok   ( dataslot_requestwrite_ok ),

    .dataslot_update            ( dataslot_update ),
    .dataslot_update_id         ( dataslot_update_id ),
    .dataslot_update_size       ( dataslot_update_size ),
    
    .dataslot_allcomplete   ( dataslot_allcomplete ),

    .rtc_epoch_seconds      ( rtc_epoch_seconds ),
    .rtc_date_bcd           ( rtc_date_bcd ),
    .rtc_time_bcd           ( rtc_time_bcd ),
    .rtc_valid              ( rtc_valid ),
    
    .savestate_supported    ( savestate_supported ),
    .savestate_addr         ( savestate_addr ),
    .savestate_size         ( savestate_size ),
    .savestate_maxloadsize  ( savestate_maxloadsize ),

    .savestate_start        ( savestate_start ),
    .savestate_start_ack    ( savestate_start_ack ),
    .savestate_start_busy   ( savestate_start_busy ),
    .savestate_start_ok     ( savestate_start_ok ),
    .savestate_start_err    ( savestate_start_err ),

    .savestate_load         ( savestate_load ),
    .savestate_load_ack     ( savestate_load_ack ),
    .savestate_load_busy    ( savestate_load_busy ),
    .savestate_load_ok      ( savestate_load_ok ),
    .savestate_load_err     ( savestate_load_err ),

    .osnotify_inmenu        ( osnotify_inmenu ),
    .osnotify_docked        ( osnotify_docked ),
    
    .target_dataslot_read       ( target_dataslot_read ),
    .target_dataslot_write      ( target_dataslot_write ),
    .target_dataslot_getfile    ( target_dataslot_getfile ),
    .target_dataslot_openfile   ( target_dataslot_openfile ),
    
    .target_dataslot_ack        ( target_dataslot_ack ),
    .target_dataslot_done       ( target_dataslot_done ),
    .target_dataslot_err        ( target_dataslot_err ),

    .target_dataslot_id         ( target_dataslot_id ),
    .target_dataslot_slotoffset ( target_dataslot_slotoffset ),
    .target_dataslot_bridgeaddr ( target_dataslot_bridgeaddr ),
    .target_dataslot_length     ( target_dataslot_length ),

    .target_buffer_param_struct ( target_buffer_param_struct ),
    .target_buffer_resp_struct  ( target_buffer_resp_struct ),
    
    .datatable_addr         ( datatable_addr ),
    .datatable_wren         ( datatable_wren ),
    .datatable_data         ( datatable_data ),
    .datatable_q            ( datatable_q )

);



////////////////////////////////////////////////////////////////////////////////////////



assign video_rgb_clock = clk_core_vid;
assign video_rgb_clock_90 = clk_core_vid_90deg;
assign video_skip = 0;

`ifdef PSRAM_TEST

// The PSRAM test build (rtl/psram/psram_test.sv, tools/build_psramtest.sh): both PSRAM chips
// tested and the result on the screen; no Model 1, the SDRAM idle. The chip clocks are outputs
// 1 and 2 of the clk_74a PLL (pll_cram: pll_sdram with two more outputs whose phase the test
// moves at run time), each forwarded through a DDIO register whose high half is the
// controller's clock enable. A/DQ come in through DDIO input registers on clk_74a.

    wire            sdram_pll_locked, clk_sdram, clk_cram0, clk_cram1;
    wire    [4:0]   cram_cntsel;
    wire            cram_updn, cram_phase_en, cram_phase_done;
    wire            cr0_ck_en, cr1_ck_en, cr0_dq_oe, cr1_dq_oe;
    wire    [15:0]  cr0_dq_out, cr1_dq_out, cr0_dq_h, cr0_dq_l, cr1_dq_h, cr1_dq_l;

    assign sdram_ready = 1'b1;
    assign dram_a = 0;
    assign dram_ba = 0;
    assign dram_dq = {16{1'bZ}};
    assign dram_dqm = 2'b11;
    assign dram_cke = 0;
    assign dram_ras_n = 1;
    assign dram_cas_n = 1;
    assign dram_we_n = 1;

    assign sram_a = 0;
    assign sram_dq = {16{1'bZ}};
    assign sram_oe_n = 1;
    assign sram_we_n = 1;
    assign sram_ub_n = 1;
    assign sram_lb_n = 1;

// named pll_sd like the normal build's PLL, so that core_constraints.sdc finds its output 0
pll_cram pll_sd (
    .refclk         ( clk_74a ),
    .rst            ( 1'b0 ),
    .outclk_0       ( clk_sdram ),
    .outclk_1       ( clk_cram0 ),
    .outclk_2       ( clk_cram1 ),
    .locked         ( sdram_pll_locked ),
    .phase_en       ( cram_phase_en ),
    .scanclk        ( clk_74a ),
    .updn           ( cram_updn ),
    .cntsel         ( cram_cntsel ),
    .phase_done     ( cram_phase_done )
);

pin_ddio_clk dram_clk_ddio (
    .datain_h       ( 1'b1 ),
    .datain_l       ( 1'b0 ),
    .outclock       ( clk_sdram ),
    .dataout        ( dram_clk )
);
pin_ddio_clk cram0_clk_ddio (
    .datain_h       ( cr0_ck_en ),
    .datain_l       ( 1'b0 ),
    .outclock       ( clk_cram0 ),
    .dataout        ( cram0_clk )
);
pin_ddio_clk cram1_clk_ddio (
    .datain_h       ( cr1_ck_en ),
    .datain_l       ( 1'b0 ),
    .outclock       ( clk_cram1 ),
    .dataout        ( cram1_clk )
);

    assign cram0_dq = cr0_dq_oe ? cr0_dq_out : {16{1'bZ}};
    assign cram1_dq = cr1_dq_oe ? cr1_dq_out : {16{1'bZ}};

altddio_in #(
    .intended_device_family ( "Cyclone V" ),
    .invert_input_clocks    ( "OFF" ),
    .lpm_hint               ( "UNUSED" ),
    .lpm_type               ( "altddio_in" ),
    .power_up_high          ( "OFF" ),
    .width                  ( 16 )
) cram0_dq_ddio (
    .datain         ( cram0_dq ),
    .inclock        ( clk_74a ),
    .dataout_h      ( cr0_dq_h ),
    .dataout_l      ( cr0_dq_l ),
    .aclr           ( 1'b0 ),
    .aset           ( 1'b0 ),
    .inclocken      ( 1'b1 ),
    .sclr           ( 1'b0 ),
    .sset           ( 1'b0 )
);
altddio_in #(
    .intended_device_family ( "Cyclone V" ),
    .invert_input_clocks    ( "OFF" ),
    .lpm_hint               ( "UNUSED" ),
    .lpm_type               ( "altddio_in" ),
    .power_up_high          ( "OFF" ),
    .width                  ( 16 )
) cram1_dq_ddio (
    .datain         ( cram1_dq ),
    .inclock        ( clk_74a ),
    .dataout_h      ( cr1_dq_h ),
    .dataout_l      ( cr1_dq_l ),
    .aclr           ( 1'b0 ),
    .aset           ( 1'b0 ),
    .inclocken      ( 1'b1 ),
    .sclr           ( 1'b0 ),
    .sset           ( 1'b0 )
);

assign m1_bridge_rd_data = 32'd0;

psram_test pt (
    .clk            ( clk_74a ),
    .reset_n        ( reset_n ),
    .pll_locked     ( sdram_pll_locked ),
    .cont1_key      ( cont1_key ),
    .pll_cntsel     ( cram_cntsel ),
    .pll_updn       ( cram_updn ),
    .pll_phase_en   ( cram_phase_en ),
    .pll_phase_done ( cram_phase_done ),
    .cr0_ck_en      ( cr0_ck_en ),
    .cr0_a          ( cram0_a ),
    .cr0_dq_out     ( cr0_dq_out ),
    .cr0_dq_oe      ( cr0_dq_oe ),
    .cr0_dq_h       ( cr0_dq_h ),
    .cr0_dq_l       ( cr0_dq_l ),
    .cr0_adv_n      ( cram0_adv_n ),
    .cr0_cre        ( cram0_cre ),
    .cr0_ce0_n      ( cram0_ce0_n ),
    .cr0_ce1_n      ( cram0_ce1_n ),
    .cr0_oe_n       ( cram0_oe_n ),
    .cr0_we_n       ( cram0_we_n ),
    .cr0_ub_n       ( cram0_ub_n ),
    .cr0_lb_n       ( cram0_lb_n ),
    .cr1_ck_en      ( cr1_ck_en ),
    .cr1_a          ( cram1_a ),
    .cr1_dq_out     ( cr1_dq_out ),
    .cr1_dq_oe      ( cr1_dq_oe ),
    .cr1_dq_h       ( cr1_dq_h ),
    .cr1_dq_l       ( cr1_dq_l ),
    .cr1_adv_n      ( cram1_adv_n ),
    .cr1_cre        ( cram1_cre ),
    .cr1_ce0_n      ( cram1_ce0_n ),
    .cr1_ce1_n      ( cram1_ce1_n ),
    .cr1_oe_n       ( cram1_oe_n ),
    .cr1_we_n       ( cram1_we_n ),
    .cr1_ub_n       ( cram1_ub_n ),
    .cr1_lb_n       ( cram1_lb_n ),
    .clk_vid        ( clk_core_vid ),
    .video_rgb      ( video_rgb ),
    .video_de       ( video_de ),
    .video_hs       ( video_hs ),
    .video_vs       ( video_vs ),
    .audio_mclk     ( audio_mclk ),
    .audio_lrck     ( audio_lrck ),
    .audio_dac      ( audio_dac )
);

`else

// The Sega Model 1 (rtl/m1/m1_pocket.sv): the system, the SDRAM and the two PSRAMs behind it,
// the image the APF loads, the picture and the buttons. Everything but the last stage of the
// picture runs on clk_74a; the dots go out on 14.85 MHz, 632 x 408 in all, 57.6 Hz.

    wire    [15:0]  dram_dq_o;
    wire            dram_dq_oe;
    wire            sdram_pll_locked, clk_sdram, clk_cram0, clk_cram1;
    wire            cr0_ck_en, cr1_ck_en, cr0_dq_oe, cr1_dq_oe;
    wire    [15:0]  cr0_dq_out, cr1_dq_out, cr0_dq_h, cr0_dq_l, cr1_dq_h, cr1_dq_l;

    // the data bus's tristate driver; everything else comes from IO registers
    assign dram_dq = dram_dq_oe ? dram_dq_o : {16{1'bZ}};

    // the SRAM: the sound board's program (rtl/m1/m1_sndrom.sv), whole words
    wire    [15:0]  sram_dq_out;
    wire            sram_dq_oe;
    assign sram_dq = sram_dq_oe ? sram_dq_out : {16{1'bZ}};
    assign sram_ub_n = 0;
    assign sram_lb_n = 0;

// dram_clk: the SDRAM PLL's 74.25 MHz, phase shifted by 9.9 ns and not moved at run time,
// forwarded through a DDIO register like the command and data outputs. Its outputs 1 and 2
// are the PSRAM chip clocks (11.11 ns, measured on the Pocket by the PSRAM test build), each
// forwarded through a DDIO register whose high half is the controller's clock enable; A/DQ
// come back through DDIO input registers on clk_74a (rtl/psram/psram_burst.sv).
pll_sdram pll_sd (
    .refclk         ( clk_74a ),
    .rst            ( 1'b0 ),
    .outclk_0       ( clk_sdram ),
    .outclk_1       ( clk_cram0 ),
    .outclk_2       ( clk_cram1 ),
    .locked         ( sdram_pll_locked ),
    .phase_en       ( 1'b0 ),
    .scanclk        ( clk_74a ),
    .updn           ( 1'b0 ),
    .cntsel         ( 5'd0 ),
    .phase_done     ( )
);

pin_ddio_clk dram_clk_ddio (
    .datain_h       ( 1'b1 ),
    .datain_l       ( 1'b0 ),
    .outclock       ( clk_sdram ),
    .dataout        ( dram_clk )
);
pin_ddio_clk cram0_clk_ddio (
    .datain_h       ( cr0_ck_en ),
    .datain_l       ( 1'b0 ),
    .outclock       ( clk_cram0 ),
    .dataout        ( cram0_clk )
);
pin_ddio_clk cram1_clk_ddio (
    .datain_h       ( cr1_ck_en ),
    .datain_l       ( 1'b0 ),
    .outclock       ( clk_cram1 ),
    .dataout        ( cram1_clk )
);

    assign cram0_dq = cr0_dq_oe ? cr0_dq_out : {16{1'bZ}};
    assign cram1_dq = cr1_dq_oe ? cr1_dq_out : {16{1'bZ}};

altddio_in #(
    .intended_device_family ( "Cyclone V" ),
    .invert_input_clocks    ( "OFF" ),
    .lpm_hint               ( "UNUSED" ),
    .lpm_type               ( "altddio_in" ),
    .power_up_high          ( "OFF" ),
    .width                  ( 16 )
) cram0_dq_ddio (
    .datain         ( cram0_dq ),
    .inclock        ( clk_74a ),
    .dataout_h      ( cr0_dq_h ),
    .dataout_l      ( cr0_dq_l ),
    .aclr           ( 1'b0 ),
    .aset           ( 1'b0 ),
    .inclocken      ( 1'b1 ),
    .sclr           ( 1'b0 ),
    .sset           ( 1'b0 )
);
altddio_in #(
    .intended_device_family ( "Cyclone V" ),
    .invert_input_clocks    ( "OFF" ),
    .lpm_hint               ( "UNUSED" ),
    .lpm_type               ( "altddio_in" ),
    .power_up_high          ( "OFF" ),
    .width                  ( 16 )
) cram1_dq_ddio (
    .datain         ( cram1_dq ),
    .inclock        ( clk_74a ),
    .dataout_h      ( cr1_dq_h ),
    .dataout_l      ( cr1_dq_l ),
    .aclr           ( 1'b0 ),
    .aset           ( 1'b0 ),
    .inclocken      ( 1'b1 ),
    .sclr           ( 1'b0 ),
    .sset           ( 1'b0 )
);

m1_pocket m1 (
    .clk                ( clk_74a ),
    .reset_n            ( reset_n ),
    .bridge_wr          ( bridge_wr ),
    .bridge_rd          ( bridge_rd ),
    .bridge_addr        ( bridge_addr ),
    .bridge_wr_data     ( bridge_wr_data ),
    .bridge_rd_data     ( m1_bridge_rd_data ),
    .docked             ( osnotify_docked ),
    .t_read             ( target_dataslot_read ),
    .t_id               ( target_dataslot_id ),
    .t_off              ( target_dataslot_slotoffset ),
    .t_len              ( target_dataslot_length ),
    .t_ack              ( target_dataslot_ack ),
    .t_done             ( target_dataslot_done ),
    .t_err              ( target_dataslot_err ),
    .dt_addr            ( m1_dt_addr ),
    .dt_q               ( datatable_q ),
    .cont1_key          ( cont1_key ),
    .cont1_joy          ( cont1_joy ),
    .cont1_trig         ( cont1_trig ),
    .cont2_key          ( cont2_key ),
    .cont2_joy          ( cont2_joy ),
    .dram_a             ( dram_a ),
    .dram_ba            ( dram_ba ),
    .dram_dq_o          ( dram_dq_o ),
    .dram_dq_oe         ( dram_dq_oe ),
    .dram_dq_i          ( dram_dq ),
    .dram_dqm           ( dram_dqm ),
    .dram_cke           ( dram_cke ),
    .dram_ras_n         ( dram_ras_n ),
    .dram_cas_n         ( dram_cas_n ),
    .dram_we_n          ( dram_we_n ),
    .sdram_pll_locked   ( sdram_pll_locked ),
    .sdram_ready        ( sdram_ready ),
    .cr0_ck_en          ( cr0_ck_en ),
    .cr0_a              ( cram0_a ),
    .cr0_dq_out         ( cr0_dq_out ),
    .cr0_dq_oe          ( cr0_dq_oe ),
    .cr0_dq_h           ( cr0_dq_h ),
    .cr0_dq_l           ( cr0_dq_l ),
    .cr0_adv_n          ( cram0_adv_n ),
    .cr0_cre            ( cram0_cre ),
    .cr0_ce0_n          ( cram0_ce0_n ),
    .cr0_ce1_n          ( cram0_ce1_n ),
    .cr0_oe_n           ( cram0_oe_n ),
    .cr0_we_n           ( cram0_we_n ),
    .cr0_ub_n           ( cram0_ub_n ),
    .cr0_lb_n           ( cram0_lb_n ),
    .cr1_ck_en          ( cr1_ck_en ),
    .cr1_a              ( cram1_a ),
    .cr1_dq_out         ( cr1_dq_out ),
    .cr1_dq_oe          ( cr1_dq_oe ),
    .cr1_dq_h           ( cr1_dq_h ),
    .cr1_dq_l           ( cr1_dq_l ),
    .cr1_adv_n          ( cram1_adv_n ),
    .cr1_cre            ( cram1_cre ),
    .cr1_ce0_n          ( cram1_ce0_n ),
    .cr1_ce1_n          ( cram1_ce1_n ),
    .cr1_oe_n           ( cram1_oe_n ),
    .cr1_we_n           ( cram1_we_n ),
    .cr1_ub_n           ( cram1_ub_n ),
    .cr1_lb_n           ( cram1_lb_n ),
    .clk_40             ( clk_core_40 ),
    .snd_fast           ( snd_fast ),
    .sram_a             ( sram_a ),
    .sram_dq_out        ( sram_dq_out ),
    .sram_dq_oe         ( sram_dq_oe ),
    .sram_dq_in         ( sram_dq ),
    .sram_oe_n          ( sram_oe_n ),
    .sram_we_n          ( sram_we_n ),
    .clk_vid            ( clk_core_vid ),
    .video_rgb          ( video_rgb ),
    .video_de           ( video_de ),
    .video_hs           ( video_hs ),
    .video_vs           ( video_vs ),
    .audio_mclk         ( audio_mclk ),
    .audio_lrck         ( audio_lrck ),
    .audio_dac          ( audio_dac )
);

`endif

///////////////////////////////////////////////


    wire    clk_core_vid;
    wire    clk_core_vid_90deg;
    wire    clk_core_40;            // 40 MHz: the coprocessor and the sound board
    
    wire    pll_core_locked;
    wire    pll_core_locked_s;
synch_3 s01(pll_core_locked, pll_core_locked_s, clk_74a);

mf_pllbase mp1 (
    .refclk         ( clk_74a ),
    .rst            ( 0 ),
    
    .outclk_0       ( clk_core_vid ),
    .outclk_1       ( clk_core_vid_90deg ),
    
    .locked         ( pll_core_locked )
);


    
// The coprocessor's and the sound board's clock: 40 MHz. (Until 2026-11-27 it could be switched to 41.67 MHz,
// the setting "Refresh rate: 60 Hz"; the setting is gone.)
    wire        clk_p40, snd_fast;
    assign      clk_core_40 = clk_p40;

// fed from the second 74.25 MHz pin: the two PLLs that clk_74a reaches are taken
pll_40 p40 (
    .refclk         ( clk_74b ),
    .rst            ( 1'b0 ),
    .outclk_0       ( clk_p40 ),
    .outclk_1       ( ),
    .outclk_2       ( ),
    .outclk_3       ( ),
    .outclk_4       ( ),
    .locked         ( )
);

endmodule
