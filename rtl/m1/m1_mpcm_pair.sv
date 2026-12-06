// SPDX-License-Identifier: GPL-3.0-or-later
//
// The two MultiPCM chips (Sega 315-5560) of the Model 1 sound board in one module with one
// arithmetic datapath. Derived from m2_multipcm.sv of the MiSTer core (alphanu1/sega-model1-mister,
// GPL-3.0), whose behaviour it reproduces clock for clock at both chips' ports; the two ROMs of
// the envelope (m2_mpcm_egstep, m2_mpcm_lin2exp) are that file's modules, used here once.
//
// What a chip does, in the original's terms: every enabled clock (ce) is one "tick"; a voice
// (slot) takes eight ticks, of which tick 0 advances the position and asks for the sample
// byte, tick 2 advances the envelope and tick 4 mixes the sample; 28 slots make one stereo
// pair. Register writes and the sample ROM's answers are taken on every clock.
//
// How the two chips share:
//   * The arithmetic of a tick (position step and loop, sample address, envelope update,
//     interpolation, gain, level, pan, the sum, the descriptor's address) exists once. The
//     first chip uses it in the clocks its ce is high. The second chip is the same machine
//     one clock late: its inputs pass a register and its outputs are taken in front of its
//     output registers, so at its ports it is exactly on time (a retiming), while its ticks
//     fall on the clock after its ce. The board enables both chips from the same divider
//     (m2_pcm_rate, at most every second clock), so the clock after an enable is free.
//     REQUIREMENT: ce1 is never high in the clock after one in which ce2 was high. With two
//     m2_pcm_rate of the same parameters and reset this holds by construction; dbg_overlap
//     rises and stays if it is ever violated (the first chip then loses that tick).
//   * Position, previous sample and envelope of all 56 voices are in three block RAMs
//     addressed {chip, slot}; they and the two ROMs are read for the chip whose tick comes
//     next. The mix is two clocks instead of one (the sum is not read before tick 7).
//   * Per voice and chip, the fields that were flip-flops with a 28:1 multiplexer are block
//     RAM with a registered read and a forward for the write of the previous clock: the
//     release rate, the key-rate scaling taken at key-on, register 3 as the key-on reads it,
//     and the 12-bit flag (now a bit of the descriptor word). The one-clock copy of the
//     descriptor word is recomputed from the fetched bytes instead of being stored.
//   * The LFO (gew.cpp's vibrato and tremolo): a voice's settings and the flags of a sample
//     number whose descriptor is still on its way are a word of LUT RAM per chip; both phases
//     of all 56 voices are a block RAM, and the two scale tables are ROMs used by the chip
//     whose tick it is. With it the position's step is no longer taken at tick 0 but at tick
//     3 (the step times the vibrato's scale is made at tick 2), and the sample is interpolated
//     at tick 3 and scaled by the tremolo at tick 4.
// Not shared, because two chips can need them in the same clock: the register interface, the
// descriptor fetch and its RAM, the pan, level and pitch RAMs (written by the CPU at any
// time), and the bits that several sources set and clear (voice active, pending work).

module m1_mpcm_pair (
    input  logic        clk,
    input  logic        rst,

    // the first chip
    input  logic        ce1,
    input  logic        cs1,
    input  logic        we1,
    input  logic  [1:0] addr1,
    input  logic  [7:0] wdata1,
    output logic  [7:0] rdata1,
    output logic        rom_req1,
    output logic  [4:0] rom_slot1,
    output logic [21:0] rom_addr1,
    input  logic  [7:0] rom_data1,
    input  logic        rom_ack1,
    input  logic  [1:0] bank_sel1,
    output logic        sample_stb1,
    output logic signed [15:0] out_l1,
    output logic signed [15:0] out_r1,

    // the second chip
    input  logic        ce2,
    input  logic        cs2,
    input  logic        we2,
    input  logic  [1:0] addr2,
    input  logic  [7:0] wdata2,
    output logic  [7:0] rdata2,
    output logic        rom_req2,
    output logic  [4:0] rom_slot2,
    output logic [21:0] rom_addr2,
    input  logic  [7:0] rom_data2,
    input  logic        rom_ack2,
    input  logic  [1:0] bank_sel2,
    output logic        sample_stb2,
    output logic signed [15:0] out_l2,
    output logic signed [15:0] out_r2,

    output logic        dbg_overlap     // the requirement on ce1/ce2 was violated
);

  assign rdata1 = 8'h00;
  assign rdata2 = 8'h00;

  localparam logic [1:0] EG_ATTACK = 2'd0, EG_DECAY1 = 2'd1, EG_DECAY2 = 2'd2, EG_RELEASE = 2'd3;

  // ------------------------------------------------------------------ the inputs of each chip
  // Index 0 is the first chip, as it comes; index 1 the second, one clock late. `sel` is the
  // second chip's delayed ce and at the same time the owner of the datapath in this clock.
  logic       sel;
  logic       d_rst, d_wr, d_ack;
  logic [1:0] d_addr, d_bank;
  logic [7:0] d_wd, d_dat;
  always_ff @(posedge clk) begin
    sel    <= ce2;
    d_rst  <= rst;
    d_wr   <= cs2 && we2;
    d_addr <= addr2;
    d_wd   <= wdata2;
    d_ack  <= rom_ack2;
    d_dat  <= rom_data2;
    d_bank <= bank_sel2;
    if (rst) dbg_overlap <= 1'b0;
    else if (ce1 && sel) dbg_overlap <= 1'b1;
  end

  logic       i_rst [2], i_wr [2], i_ack [2];
  logic [1:0] i_addr [2], i_bank [2];
  logic [7:0] i_wd [2], i_dat [2];
  always_comb begin
    i_rst[0] = rst;    i_wr[0] = cs1 && we1; i_addr[0] = addr1;  i_wd[0] = wdata1;
    i_ack[0] = rom_ack1; i_dat[0] = rom_data1; i_bank[0] = bank_sel1;
    i_rst[1] = d_rst;  i_wr[1] = d_wr;       i_addr[1] = d_addr; i_wd[1] = d_wd;
    i_ack[1] = d_ack;  i_dat[1] = d_dat;     i_bank[1] = d_bank;
  end
  wire step_ce = sel || ce1;            // the chip `sel` has a tick in this clock

  // ------------------------------------------------------------------ the state of each chip
  logic [4:0]  cur_slot [2];            // the register interface
  logic        cur_slot_valid [2];
  logic [2:0]  cur_reg [2];
  logic [7:0]  w_d [2];                 // the data of the previous clock's write, for the forwards
  logic [27:0] sreg2b0 [2];             // register 2 bit 0: the sample number's bit 8
  logic [27:0] s_active [2];
  logic [27:0] pos_zero [2];            // retriggered: position and previous sample read as 0
  logic [27:0] eg_zero [2];             // retriggered: the envelope reads as ATTACK from 0
  logic [27:0] rel_pend [2];            // keyed off: RELEASE at the next update
  logic [27:0] desc_pending [2];        // a descriptor fetch is owed
  logic [27:0] key_wait [2];            // ... and its completion starts the voice
  logic [4:0]  df_slot [2];             // the descriptor fetch
  logic [8:0]  df_sample [2];
  logic [3:0]  df_idx [2];
  logic        df_busy [2];
  logic [7:0]  df_buf [2][0:10];        // byte 7 is not stored (it only went to a register nothing reads)
  logic        desc_fwd [2];            // the descriptor RAM was written in the previous clock at the read address
  logic [4:0]  kon_used [2];            // ... with this key-rate scaling
  logic [2:0]  tick [2];
  logic [4:0]  slot [2];
  logic [4:0]  play_slot [2];
  logic        rom_is_desc [2];
  logic        rom_req [2];
  logic [21:0] rom_addr [2];
  logic        stb [2];
  logic signed [15:0] out_l [2], out_r [2];
  logic signed [21:0] acc_l [2], acc_r [2];
  logic        eg_p_valid [2];          // the envelope, tick 0 -> tick 2
  logic [4:0]  eg_p_slot [2];
  logic [1:0]  eg_p_state [2];
  logic [25:0] eg_p_vol [2];
  logic [3:0]  eg_p_dl [2];
  logic        eg_p_zero [2], eg_p_rel [2];
  logic [6:0]  egs_addr [2];
  logic [9:0]  gain_addr [2];
  logic        mac_pend [2];            // the sample, tick 0 -> tick 4
  logic [7:0]  smp_hi [2], smp_lo [2];
  logic        f_ph [2], f2_pend [2], f2_valid [2];
  logic [21:0] f2_addr [2];
  logic        m_fmt12 [2], m_odd [2], m_chg [2];
  logic [11:0] m_fpart [2];
  logic [15:0] m_prev [2];
  logic        pan_fwd [2], lvl_fwd [2], pit_fwd [2], oct_fwd [2], o5_fwd [2], rel_fwd [2], kon_fwd [2];
  logic [4:0]  kon_fwd_d [2];
  logic        smp1_bw_v [2];
  logic [4:0]  smp1_bw_a [2];

  // ------------------------------------------------------------------ the RAMs of each chip
  logic [83:0] desc_rd [2];             // {12-bit, eg rates[27:0], end[16:0], loop[15:0], start[21:0]}
  logic [3:0]  pan_rd [2];
  logic [6:0]  lvl_rd [2];              // register 5 bits 7:1, the level a voice moves to
  logic [6:0]  dst_q [2];               // ... the same, read at the register interface's slot
  logic [18:0] tl_q [2];                // the level a voice has, 7.12 bits (MAME's total level)
  logic        tl_cpu_we [2];           // the register interface sets it
  logic [18:0] tl_cpu_wd [2];
  logic        tl_pend [2];             // the tick's new value, written in the next free clock
  logic [4:0]  tl_pend_a [2];
  logic [18:0] tl_pend_d [2];
  // The LFO word of a voice: {take, c6, c7, eset, ed6, lf[2:0], ef[2:0], vib[2:0], trem[2:0]}.
  // lf is register 6's frequency as written, ef the one both LFOs run at (gew.cpp computes
  // their step only on a write of a value other than 0), vib and trem the two depths. take: a
  // sample number was written and its descriptor, whose bytes 7 and 11 MAME writes to registers
  // 6 and 7 at once, has not arrived; c6, c7: the CPU has written register 6, 7 since, so the
  // descriptor's byte comes too late for it; eset: the CPU has set ef since; ed6: ... to the
  // frequency of the descriptor's byte 7.
  logic [16:0] lfo_r [2];               // read where it is written
  logic [16:0] lfo_t [2];               // read at the tick's slot
  logic [4:0]  lfo_ra [2];
  logic        lfo_we [2], lfo_cpu [2];
  logic [16:0] lfo_wd [2];
  logic        lp_pend [2];             // a descriptor's bytes that had to wait for a CPU write
  logic [4:0]  lp_a [2];
  logic [7:0]  lp_d6 [2];
  logic [3:0]  lp_d7 [2];
  logic [7:0]  l_atri [2];              // the tick's LFO values, tick 0 -> ticks 1 to 4
  logic [2:0]  l_trem [2];
  logic        l_vibon [2];
  logic [4:0]  l_pscale [2];
  logic [8:0]  l_ascale [2];
  logic [19:0] vstep [2];               // the position's step of this sample, tick 2 -> tick 3
  logic signed [15:0] m_lerp [2];       // the interpolated sample, tick 3 -> tick 4
  logic        m_pzero [2], pos_pend [2];
  logic [5:0]  pit_rd [2];
  logic [7:0]  oct_rd [2];
  logic [4:0]  o5_rd [2], kon_rd [2];
  logic [3:0]  rel_rd [2];
  logic [7:0]  smp1_rd [2];
  logic [83:0] desc_word [2];
  logic [4:0]  cur_slot_n [2];          // cur_slot in the next clock
  logic [4:0]  st_rd_addr [2];
  logic        sreg_we [2], kon_we [2], df_done [2];
  logic [4:0]  o5_cur [2];
  logic [4:0]  pick [2];

  // gew.cpp's get_rate() index, fixed at retrigger
  function automatic [5:0] eg_idx(input [3:0] val, input signed [7:0] r);
    logic signed [7:0] t;
    t = $signed({2'b00, val, 2'b00}) + r;
    if (val == 4'h0)       eg_idx = 6'd0;
    else if (val == 4'hf)  eg_idx = 6'd63;
    else if (t < 0)        eg_idx = 6'd0;
    else if (t > 63)       eg_idx = 6'd63;
    else                   eg_idx = t[5:0];
  endfunction
  // {ar, d1r, d2r, rr, decay level} from the descriptor's bytes 8-10 and register 3's
  // {octave, pitch bit 9} at the key-on
  function automatic [27:0] eg_rates(input [7:0] b8, input [7:0] b9, input [7:0] b10, input [4:0] op);
    logic signed [7:0] oct, r;
    oct = {{4{op[4]}}, op[4:1]};
    r = (b10[7:4] != 4'hf) ? ((oct + $signed({4'b0, b10[7:4]})) <<< 1) + $signed({7'b0, op[0]}) : 8'sd0;
    eg_rates = {eg_idx(b8[7:4], r), eg_idx(b8[3:0], r), eg_idx(b9[3:0], r),
                eg_idx(b10[3:0], r), 4'hf - b9[7:4]};
  endfunction
  // gew.cpp's writes to registers 6 and 7 on an LFO word. kind 0: register 1 (the descriptor is
  // owed), 1: register 6, 2: register 7, 3: the descriptor's bytes 7 (d) and 11 (d7) arrive.
  function automatic [16:0] lfo_upd(input [16:0] w, input [1:0] kind, input [7:0] d, input [3:0] d7);
    logic       take, c6, c7, eset, ed6;
    logic [2:0] lf, ef, vib, trem;
    {take, c6, c7, eset, ed6, lf, ef, vib, trem} = w;
    case (kind)
      2'd0: begin take = 1'b1; c6 = 1'b0; c7 = 1'b0; eset = 1'b0; ed6 = 1'b0; end
      2'd1: begin
        lf = d[5:3]; vib = d[2:0];
        if (d != 8'd0) ef = d[5:3];
        if (take) begin c6 = 1'b1; if (d != 8'd0) begin eset = 1'b1; ed6 = 1'b0; end end
      end
      2'd2: begin
        trem = d[2:0];
        if (d != 8'd0) ef = lf;
        if (take) begin if (d != 8'd0) begin eset = 1'b1; ed6 = !c6; end c7 = 1'b1; end
      end
      default: begin
        if (eset)                             begin if (ed6) ef = d[5:3]; end
        else if (d != 8'd0 || d7 != 4'd0)     ef = d[5:3];
        if (!c6) begin lf = d[5:3]; vib = d[2:0]; end
        if (!c7) trem = d7[2:0];
        take = 1'b0; c6 = 1'b0; c7 = 1'b0; eset = 1'b0; ed6 = 1'b0;
      end
    endcase
    lfo_upd = {take, c6, c7, eset, ed6, lf, ef, vib, trem};
  endfunction
  // the lowest pending slot
  function automatic [4:0] pick_low(input [27:0] p);
    pick_low = 5'd0;
    for (int k = 27; k >= 0; k--) if (p[k]) pick_low = k[4:0];
  endfunction

  genvar c;
  generate for (c = 0; c < 2; c++) begin : chip
    wire [4:0] slot_next = (slot[c] == 5'd27) ? 5'd0 : slot[c] + 5'd1;
    assign st_rd_addr[c] = (!rom_req[c] && tick[c] == 3'd7) ? slot_next : slot[c];
    assign sreg_we[c]    = i_wr[c] && i_addr[c] == 2'd0 && cur_slot_valid[c];
    assign kon_we[c]     = sreg_we[c] && !i_rst[c] &&
                           (cur_reg[c] == 3'd1 || (cur_reg[c] == 3'd4 && i_wd[c][7]));
    assign df_done[c]    = !i_rst[c] && rom_req[c] && i_ack[c] && rom_is_desc[c] && df_idx[c] == 4'd11;
    assign cur_slot_n[c] = (!i_rst[c] && i_wr[c] && i_addr[c] == 2'd1 && i_wd[c][2:0] != 3'd7)
                           ? i_wd[c][4:0] - {3'b000, i_wd[c][4:3]} : cur_slot[c];
    // register 3's upper five bits as a key-on at cur_slot reads them (the RAMs of registers 1
    // and 3 start as 0 and keep their contents over a reset, as MAME's chip does)
    assign o5_cur[c]     = o5_fwd[c] ? w_d[c][7:3] : o5_rd[c];
    // The descriptor word. In the clock after its write (desc_fwd) the same expression is the
    // forwarded word: the bytes still stand, and the scaling it was written with is kon_used.
    wire [4:0] kon_cur = desc_fwd[c] ? kon_used[c] : kon_fwd[c] ? kon_fwd_d[c] : kon_rd[c];
    assign desc_word[c]  = {df_buf[c][0][6],
                            eg_rates(df_buf[c][8], df_buf[c][9], df_buf[c][10], kon_cur),
                            17'h10000 - {1'b0, df_buf[c][5], df_buf[c][6]},
                            {df_buf[c][3], df_buf[c][4]},
                            {df_buf[c][0][5:0], df_buf[c][1], df_buf[c][2]}};
    assign pick[c]       = pick_low(desc_pending[c]);

    m1_mpcm_ram #(.W(84)) u_desc (.clk, .we(df_done[c]), .wa(df_slot[c]), .wd(desc_word[c]),
                                  .ra(st_rd_addr[c]), .q(desc_rd[c]));
    m1_mpcm_mlab #(.W(4))  u_rel  (.clk, .we(df_done[c]), .wa(df_slot[c]), .wd(df_buf[c][10][3:0]),
                                  .ra(cur_slot_n[c]), .q(rel_rd[c]));
    // pan and level, read at the mix: one block RAM of two bytes
    wire [7:0] panlvl_q0, panlvl_q1;
    m1_mpcm_ram2 u_panlvl (.clk, .we0(sreg_we[c] && cur_reg[c] == 3'd0), .we1(sreg_we[c] && cur_reg[c] == 3'd5),
                           .wa(cur_slot[c]), .wd0({4'd0, i_wd[c][7:4]}), .wd1({1'b0, i_wd[c][7:1]}),
                           .ra(play_slot[c]), .q0(panlvl_q0), .q1(panlvl_q1));
    assign pan_rd[c] = panlvl_q0[3:0];
    assign lvl_rd[c] = panlvl_q1[6:0];
    // gew.cpp's total level: register 5 with bit 0 sets it at once, without bit 0 the voice
    // moves to it in steps (the tick, below); a retrigger (key-on, or a new sample number for
    // a playing voice) sets it to the level last written. The tick's write waits a clock for
    // the register interface's.
    m1_mpcm_lutram #(.W(7))  u_dst (.clk, .we(sreg_we[c] && cur_reg[c] == 3'd5), .wa(cur_slot[c]),
                                    .wd(i_wd[c][7:1]), .ra(cur_slot[c]), .q(dst_q[c]));
    assign tl_cpu_we[c] = sreg_we[c] && !i_rst[c] &&
                          ((cur_reg[c] == 3'd5 && i_wd[c][0]) || (cur_reg[c] == 3'd4 && i_wd[c][7]) ||
                           (cur_reg[c] == 3'd1 && (s_active[c][cur_slot[c]] || key_wait[c][cur_slot[c]])));
    assign tl_cpu_wd[c] = {cur_reg[c] == 3'd5 ? i_wd[c][7:1] : dst_q[c], 12'd0};
    m1_mpcm_lutram #(.W(19)) u_tl (.clk, .we(tl_cpu_we[c] || tl_pend[c]),
                                   .wa(tl_cpu_we[c] ? cur_slot[c] : tl_pend_a[c]),
                                   .wd(tl_cpu_we[c] ? tl_cpu_wd[c] : tl_pend_d[c]),
                                   .ra(play_slot[c]), .q(tl_q[c]));
    // registers 2 and 3, read at the tick: one block RAM of two bytes
    wire [7:0] pitoct_q0;
    m1_mpcm_ram2 u_pitoct (.clk, .we0(sreg_we[c] && cur_reg[c] == 3'd2), .we1(sreg_we[c] && cur_reg[c] == 3'd3),
                           .wa(cur_slot[c]), .wd0({2'd0, i_wd[c][7:2]}), .wd1(i_wd[c]),
                           .ra(st_rd_addr[c]), .q0(pitoct_q0), .q1(oct_rd[c]));
    assign pit_rd[c] = pitoct_q0[5:0];
    // The LFO word. The register interface changes it where it stands; the descriptor's two
    // bytes do when they arrive, a clock later while the register interface has the RAM.
    assign lfo_cpu[c] = sreg_we[c] && !i_rst[c] && (cur_reg[c] == 3'd1 || cur_reg[c] >= 3'd6);
    wire       lfo_arr = !lfo_cpu[c] && (lp_pend[c] || df_done[c]);
    wire [7:0] lfo_d6  = lp_pend[c] ? lp_d6[c] : df_buf[c][7];
    wire [3:0] lfo_d7  = lp_pend[c] ? lp_d7[c] : i_dat[c][3:0];
    assign lfo_ra[c] = lfo_cpu[c] ? cur_slot[c] : lp_pend[c] ? lp_a[c] : df_slot[c];
    assign lfo_wd[c] = lfo_cpu[c] ? lfo_upd(lfo_r[c], cur_reg[c] == 3'd1 ? 2'd0 : cur_reg[c] == 3'd6 ? 2'd1 : 2'd2,
                                            i_wd[c], 4'd0)
                                  : lfo_upd(lfo_r[c], 2'd3, lfo_d6, lfo_d7);
    assign lfo_we[c] = lfo_cpu[c] || (lfo_arr && lfo_r[c][16]);
    m1_mpcm_lutram #(.W(17)) u_lfor (.clk, .we(lfo_we[c]), .wa(lfo_ra[c]), .wd(lfo_wd[c]),
                                     .ra(lfo_ra[c]), .q(lfo_r[c]));
    m1_mpcm_lutram #(.W(17)) u_lfot (.clk, .we(lfo_we[c]), .wa(lfo_ra[c]), .wd(lfo_wd[c]),
                                     .ra(st_rd_addr[c]), .q(lfo_t[c]));
    m1_mpcm_mlab #(.W(5))  u_o5   (.clk, .we(sreg_we[c] && cur_reg[c] == 3'd3), .wa(cur_slot[c]),
                                  .wd(i_wd[c][7:3]), .ra(cur_slot_n[c]), .q(o5_rd[c]));
    m1_mpcm_mlab #(.W(5))  u_kon  (.clk, .we(kon_we[c]), .wa(cur_slot[c]), .wd(o5_cur[c]),
                                  .ra(df_slot[c]), .q(kon_rd[c]));

    // Register 1, the sample number, read at the pick: as the original has it, a LUT RAM
    // with the write of the previous clock bypassed.
    wire smp1_we = !i_rst[c] && sreg_we[c] && cur_reg[c] == 3'd1;
    m1_mpcm_lutram u_smp1 (.clk, .we(smp1_we), .wa(cur_slot[c]), .wd(i_wd[c]), .ra(pick[c]), .q(smp1_rd[c]));
    always_ff @(posedge clk) begin
      smp1_bw_v[c] <= smp1_we;
      smp1_bw_a[c] <= cur_slot[c];
    end
  end endgenerate

  // ------------------------------------------------------------------ the shared RAMs and ROMs
  // Read for the chip whose tick can come next: the second if its ce is high now, else the first.
  wire         sel_n = ce2;
  logic        pos_we, prev_we, eg_we;
  logic [31:0] pos_wd, pos_rd;
  logic [15:0] prev_wd, prev_rd;
  logic [27:0] eg_wd, eg_rd;            // {state[1:0], volume[25:0]}
  wire  [26:0] egs_q;
  wire  [12:0] gain_q;
  wire  [5:0]  vs_ra = {sel_n, st_rd_addr[sel_n]};
  m1_mpcm_ram #(.W(32), .A(6)) u_pos  (.clk, .we(pos_we), .wa({sel, slot[sel]}), .wd(pos_wd),
                                       .ra(vs_ra), .q(pos_rd));
  m1_mpcm_ram #(.W(16), .A(6)) u_prev (.clk, .we(prev_we), .wa({sel, play_slot[sel]}), .wd(prev_wd),
                                       .ra(vs_ra), .q(prev_rd));
  m1_mpcm_ram #(.W(28), .A(6)) u_eg   (.clk, .we(eg_we), .wa({sel, eg_p_slot[sel]}), .wd(eg_wd),
                                       .ra(vs_ra), .q(eg_rd));
  m2_mpcm_egstep  u_egstep  (.clk(clk), .a(egs_addr[sel_n]),  .q(egs_q));
  m2_mpcm_lin2exp u_lin2exp (.clk(clk), .a(gain_addr[sel_n]), .q(gain_q));
  // both LFO phases of a voice, {tremolo's, vibrato's}, and gew.cpp's two scale tables
  logic        lph_we;
  logic [31:0] lph_wd, lph_rd;
  logic [10:0] prom_a, arom_a;
  wire  [4:0]  prom_q;
  wire  [7:0]  arom_q;
  m1_mpcm_ram #(.W(32), .A(6)) u_lph (.clk, .we(lph_we), .wa({sel, slot[sel]}), .wd(lph_wd),
                                      .ra(vs_ra), .q(lph_rd));
  m1_mpcm_lfop u_lfop (.clk, .a(prom_a), .q(prom_q));
  m1_mpcm_lfoa u_lfoa (.clk, .a(arom_a), .q(arom_q));
  logic [9:0]  panl_a, panr_a;
  wire  [10:0] panl_q, panr_q;
  m1_mpcm_panrom u_panl (.clk, .a(panl_a), .q(panl_q));
  m1_mpcm_panrom u_panr (.clk, .a(panr_a), .q(panr_q));

  // ------------------------------------------------------------------ the datapath, for chip `sel`
  // segam1audio.cpp: a 2 MB space, the upper megabyte a window onto one of four 1 MB pages;
  // nothing above 2 MB. {valid, address}: invalid reads as 0 and is not fetched.
  function automatic [22:0] mpcm_map(input [21:0] a, input [1:0] bank);
    if (a < 22'h100000)      mpcm_map = {1'b1, a};
    else if (a < 22'h200000) mpcm_map = {1'b1, bank, a[19:0]};
    else                     mpcm_map = 23'd0;
  endfunction
  // gew.cpp update_step: (1 + pitch/1024) << (octave - 1), 12 fractional bits
  function automatic [31:0] pitch_step(input [3:0] octave, input [9:0] pitch);
    logic [3:0] oct;
    logic [31:0] base;
    oct  = octave - 4'd1;
    base = {19'd0, 1'b1, pitch, 2'b00};
    if (oct[3]) pitch_step = base >> (5'd16 - {1'b0, oct});
    else        pitch_step = base << oct;
  endfunction
  // the pan ROM's row for one side: 0 the full level, 1..6 3 dB each, 7 silent (gew.cpp's pan
  // tables; pan 8, both sides silent, is taken apart)
  function automatic [2:0] pan_row(input [3:0] pan, input is_left);
    if (pan[3] == is_left) pan_row = 3'd0;
    else if (is_left)      pan_row = pan[2:0];
    else                   pan_row = 3'd0 - pan[2:0];
  endfunction
  function automatic signed [15:0] clamp16(input signed [21:0] value);
    if (value > 22'sd32767)       clamp16 = 16'sh7fff;
    else if (value < -22'sd32768) clamp16 = -16'sh8000;
    else                          clamp16 = value[15:0];
  endfunction

  // which of the original's three branches the tick takes
  wire s_pick = step_ce && !df_busy[sel] && desc_pending[sel] != 28'd0;
  wire s_dfr  = step_ce && df_busy[sel] && !rom_req[sel];
  wire s_stp  = step_ce && !df_busy[sel] && desc_pending[sel] == 28'd0 && !rom_req[sel];
  wire [4:0] x_slot = slot[sel];
  wire t0 = s_stp && tick[sel] == 3'd0 && s_active[sel][x_slot];
  wire t1 = s_stp && tick[sel] == 3'd1 && f2_pend[sel];
  wire t2 = s_stp && tick[sel] == 3'd2 && eg_p_valid[sel];
  wire r1 = s_stp && tick[sel] == 3'd1;
  wire r2 = s_stp && tick[sel] == 3'd2;
  wire r3 = s_stp && tick[sel] == 3'd3;
  wire t3 = r3 && pos_pend[sel];
  wire t4 = s_stp && tick[sel] == 3'd4 && mac_pend[sel];
  wire t7 = s_stp && tick[sel] == 3'd7;
  wire pass_end = t7 && x_slot == 5'd27;

  // the pick: the sample number of the lowest pending slot
  wire [4:0] x_pick = pick[sel];
  wire [8:0] pick_sample = {sreg2b0[sel][x_pick],
                            (smp1_bw_v[sel] && smp1_bw_a[sel] == x_pick) ? w_d[sel] :
                            smp1_rd[sel]};
  // the descriptor's next byte: twelve bytes a sample
  wire [21:0] df_addr = (df_sample[sel] * 22'd12) + {18'd0, df_idx[sel]};

  // tick 0: the position and the sample's address
  wire [83:0] desc_cur   = desc_fwd[sel] ? desc_word[sel] : desc_rd[sel];
  wire [21:0] s_start    = desc_cur[21:0];
  wire [15:0] s_loop     = desc_cur[37:22];
  wire [16:0] s_end      = desc_cur[54:38];
  wire [27:0] s_egr      = desc_cur[82:55];
  wire        s_fmt12    = desc_cur[83];
  wire        x_pzero    = pos_zero[sel][x_slot];
  wire [31:0] s_pos      = x_pzero ? 32'd0 : pos_rd;
  wire [15:0] s_prev     = x_pzero ? 16'd0 : prev_rd;
  wire [5:0]  pit_cur    = pit_fwd[sel] ? w_d[sel][7:2] : pit_rd[sel];
  wire [7:0]  oct_cur    = oct_fwd[sel] ? w_d[sel]      : oct_rd[sel];
  wire [19:0] spos       = s_pos[31:12];
  // the LFOs at tick 0: each phase takes its step if its depth is not 0, and its upper byte
  // goes through gew.cpp's triangle to the scale table (the vibrato's now, the tremolo's at
  // tick 1); a scale is read by the tick after the next
  function automatic [3:0] lfo_inc(input [2:0] f);
    case (f)
      3'd0: lfo_inc = 4'd0;
      3'd1: lfo_inc = 4'd2;
      3'd2: lfo_inc = 4'd4;
      3'd3: lfo_inc = 4'd6;
      3'd4: lfo_inc = 4'd7;
      3'd5: lfo_inc = 4'd8;
      3'd6: lfo_inc = 4'd9;
      default: lfo_inc = 4'd10;
    endcase
  endfunction
  function automatic [7:0] lfo_ptri(input [7:0] i);
    case (i[7:6])
      2'd0:    lfo_ptri = {i[6:0], 1'b0} + 8'd128;
      2'd1:    lfo_ptri = 8'd127 - {i[6:0], 1'b0};          // 383 - 2i
      2'd2:    lfo_ptri = 8'd128 - {i[6:0], 1'b0};          // 384 - 2i
      default: lfo_ptri = {i[6:0], 1'b0} + 8'd129;          // 2i - 383
    endcase
  endfunction
  function automatic [7:0] lfo_atri(input [7:0] i);
    lfo_atri = i[7] ? {i[6:0], 1'b0} : 8'd255 - {i[6:0], 1'b0};
  endfunction
  wire [16:0] lfo_cur = lfo_t[sel];
  wire [2:0]  l_ef    = lfo_cur[8:6];
  wire [2:0]  l_vib   = lfo_cur[5:3];
  wire [2:0]  l_tr    = lfo_cur[2:0];
  wire [15:0] pph_n   = (l_vib != 3'd0) ? lph_rd[15:0]  + {12'd0, lfo_inc(l_ef)} : lph_rd[15:0];
  wire [15:0] aph_n   = (l_tr  != 3'd0) ? lph_rd[31:16] + {12'd0, lfo_inc(l_ef)} : lph_rd[31:16];
  assign lph_we = t0;
  assign lph_wd = {aph_n, pph_n};
  assign prom_a = {l_vib, lfo_ptri(pph_n[15:8])};
  assign arom_a = {l_trem[sel], l_atri[sel]};
  logic        pq_v, pq_c, aq_v, aq_c;
  always_ff @(posedge clk) begin
    pq_v <= t0;
    pq_c <= sel;
    aq_v <= r1;
    aq_c <= sel;
    if (pq_v) l_pscale[pq_c] <= prom_q;
    if (aq_v) l_ascale[aq_c] <= (l_atri[aq_c] == 8'd0) ? 9'd256 : {1'b0, arom_q};
  end
  // tick 2: the step, with the vibrato (gew.cpp: step * scale >> 8, in 32 bits)
  /* verilator lint_off UNUSEDSIGNAL */
  logic [31:0] pstep32;
  logic [28:0] vprod;
  /* verilator lint_on UNUSEDSIGNAL */
  logic [19:0] vstep_n;
  logic [31:0] u_pos0;
  logic [31:0] next_pos;
  logic        pos_chg;
  /* verilator lint_off UNUSEDSIGNAL */
  logic [31:0] loop_span;
  /* verilator lint_on UNUSEDSIGNAL */
  logic [21:0] a_base, a1;
  logic [22:0] m1, m2;
  logic [1:0]  st0;
  logic [6:0]  egs_addr_n;
  wire         x_ezero = eg_zero[sel][x_slot];
  wire         x_rel   = rel_pend[sel][x_slot];
  always_comb begin
    // gew.cpp, in its order: offset += step; prev follows a change of the integer position;
    // then the loop, modulo 2^32
    // (tick 3, with the step made at tick 2)
    pstep32   = pitch_step(oct_cur[7:4], {oct_cur[3:0], pit_cur});
    vprod     = pstep32[19:0] * (9'd244 + {4'd0, l_pscale[sel]});
    vstep_n   = l_vibon[sel] ? vprod[27:8] : pstep32[19:0];
    u_pos0    = m_pzero[sel] ? 32'd0 : pos_rd;
    next_pos  = u_pos0 + {12'd0, vstep[sel]};
    pos_chg   = next_pos[31:12] != u_pos0[31:12];
    loop_span = {15'd0, s_end} - {16'd0, s_loop};
    if (next_pos >= {3'd0, s_end, 12'd0})
      next_pos = next_pos - {loop_span[19:0], 12'd0};
    // the address, 22 bits wrapping as the chip's do; a 12-bit voice packs two samples in three bytes
    a_base = s_start + {1'b0, spos[19:1], 1'b0} + {2'b0, spos[19:1]};
    if (!s_fmt12)      a1 = s_start + {2'b0, spos};
    else if (spos[0])  a1 = a_base + 22'd2;
    else               a1 = a_base;
    m1 = mpcm_map(a1, i_bank[sel]);
    m2 = mpcm_map(a_base + 22'd1, i_bank[sel]);
    // the envelope's state as this sample finds it, and the step ROM's address for it
    st0 = x_ezero ? EG_ATTACK : eg_rd[27:26];
    if (x_rel) st0 = EG_RELEASE;
    case (st0)
      EG_ATTACK: egs_addr_n = {1'b0, s_egr[27:22]};
      EG_DECAY1: egs_addr_n = {1'b1, s_egr[21:16]};
      EG_DECAY2: egs_addr_n = {1'b1, s_egr[15:10]};
      default:   egs_addr_n = {1'b1, s_egr[9:4]};
    endcase
  end
  assign pos_we = t3;
  assign pos_wd = next_pos;

  // tick 2: the envelope, gew.cpp's envelope_generator_update()
  logic [1:0]  eg_next_state;
  logic [25:0] eg_next_vol;
  logic        eg_next_dead;            // release reached zero: the voice stops
  wire  [4:0]  x_egslot = eg_p_slot[sel];
  wire  [25:0] x_egvol  = eg_p_vol[sel];
  // a retrigger between this slot's tick 0 and tick 2 made the snapshot stale
  wire         eg_stale = eg_zero[sel][x_egslot] && !eg_p_zero[sel];
  always_comb begin
    logic signed [27:0] v;
    eg_next_state = eg_p_state[sel];
    eg_next_dead  = 1'b0;
    case (eg_p_state[sel])
      EG_ATTACK: begin
        v = $signed({2'b00, x_egvol}) + $signed({1'b0, egs_q});
        if (v >= 28'sh3FF_0000) begin
          eg_next_state = EG_DECAY1;
          v = 28'sh3FF_0000;
        end
      end
      EG_DECAY1: begin
        v = $signed({2'b00, x_egvol}) - $signed({1'b0, egs_q});
        if (v <= 0) v = 28'sd0;
        if ({2'b00, v[25:22]} <= {2'b00, eg_p_dl[sel]}) eg_next_state = EG_DECAY2;
      end
      EG_DECAY2: begin
        v = $signed({2'b00, x_egvol}) - $signed({1'b0, egs_q});
        if (v <= 0) v = 28'sd0;
      end
      default: begin   // RELEASE
        v = $signed({2'b00, x_egvol}) - $signed({1'b0, egs_q});
        if (v <= 0) begin v = 28'sd0; eg_next_dead = 1'b1; end
      end
    endcase
    eg_next_vol = v[25:0];
  end
  assign eg_we = t2;
  assign eg_wd = {eg_next_state, eg_next_vol};

  // tick 4, first half: the sample (8 bits, or 12 from the packed pair) and MAME's linear
  // interpolation against the previous one. What the second half needs is taken along, so
  // a write to the level or the pan lands exactly where it did.
  wire [3:0] pan_cur = pan_fwd[sel] ? w_d[sel][7:4] : pan_rd[sel];
  wire [6:0] lvl_cur = lvl_fwd[sel] ? w_d[sel][7:1] : lvl_rd[sel];
  // the level: the sample is mixed with the one the voice has, then that takes a step to the
  // one written (gew.cpp: 78.2 ms over the whole range down, twice that up)
  wire [18:0] tl_now  = tl_q[sel];
  wire        tl_move = tl_now[18:12] != lvl_cur;
  wire [18:0] tl_next = tl_now[18:12] > lvl_cur ? tl_now - 19'd152 : tl_now + 19'd76;
  assign panl_a = {pan_row(pan_cur, 1'b1), tl_now[18:12]};
  assign panr_a = {pan_row(pan_cur, 1'b0), tl_now[18:12]};
  logic signed [15:0] csmp, lerp_s;
  always_comb begin
    logic signed [16:0] diff;
    /* verilator lint_off UNUSEDSIGNAL */
    logic signed [29:0] lerp;
    logic signed [16:0] sum17;
    /* verilator lint_on UNUSEDSIGNAL */
    if (m_fmt12[sel]) csmp = {smp_hi[sel], (m_odd[sel] ? smp_lo[sel][7:4] : smp_lo[sel][3:0]), 4'h0};
    else              csmp = {smp_hi[sel], 8'h00};
    diff   = $signed({csmp[15], csmp}) - $signed({m_prev[sel][15], m_prev[sel]});
    lerp   = diff * $signed({1'b0, m_fpart[sel]});
    sum17  = $signed({m_prev[sel][15], m_prev[sel]}) + lerp[28:12];
    lerp_s = sum17[15:0];
  end
  assign prev_we = t4;
  assign prev_wd = m_chg[sel] ? csmp : m_prev[sel];

  // the tremolo (gew.cpp: sample * scale >> 8), on the sample interpolated at tick 3
  /* verilator lint_off UNUSEDSIGNAL */
  logic signed [25:0] tprod;
  /* verilator lint_on UNUSEDSIGNAL */
  logic signed [15:0] tsmp;
  always_comb begin
    tprod = m_lerp[sel] * $signed({1'b0, l_ascale[sel]});
    tsmp  = (l_trem[sel] != 3'd0) ? tprod[23:8] : m_lerp[sel];
  end
  // second half, in the next clock: the gain (gew.cpp: sample * envelope >> 10), and in the
  // one after it level and pan, a product with the pan ROM's word >> 12
  logic        b_v, b_c, b_mute, c_v, c_c;
  logic signed [15:0] b_sample;
  logic [12:0] b_gain;
  logic signed [18:0] c_s;
  logic [10:0] c_gl, c_gr;
  logic signed [17:0] panned_l, panned_r;
  /* verilator lint_off UNUSEDSIGNAL */
  logic signed [28:0] enved;
  logic signed [30:0] prod_l, prod_r;
  /* verilator lint_on UNUSEDSIGNAL */
  always_comb begin
    enved    = b_sample * $signed({1'b0, b_gain});
    prod_l   = c_s * $signed({1'b0, c_gl});
    prod_r   = c_s * $signed({1'b0, c_gr});
    panned_l = prod_l[29:12];
    panned_r = prod_r[29:12];
  end
  always_ff @(posedge clk) begin
    b_v      <= t4;
    b_c      <= sel;
    b_sample <= tsmp;
    b_gain   <= gain_q;
    b_mute   <= pan_cur == 4'h8;
    c_v      <= b_v;
    c_c      <= b_c;
    c_s      <= enved[28:10];
    c_gl     <= b_mute ? 11'd0 : panl_q;
    c_gr     <= b_mute ? 11'd0 : panr_q;
  end

  // ------------------------------------------------------------------ the registers behind the ports
  // Their next values as nets: the second chip's ports are these.
  logic        n_rom_req [2], n_rom_is_desc [2], n_stb [2];
  logic [21:0] n_rom_addr [2];
  logic [4:0]  n_df_slot [2], n_play_slot [2];
  logic signed [15:0] n_out_l [2], n_out_r [2];
  always_comb begin
    for (int c = 0; c < 2; c++) begin
      n_rom_req[c]     = rom_req[c];
      n_rom_is_desc[c] = rom_is_desc[c];
      n_rom_addr[c]    = rom_addr[c];
      n_df_slot[c]     = df_slot[c];
      n_play_slot[c]   = play_slot[c];
      n_stb[c]         = 1'b0;
      n_out_l[c]       = out_l[c];
      n_out_r[c]       = out_r[c];
      if (rom_req[c] && i_ack[c]) n_rom_req[c] = 1'b0;
      if (sel == c[0]) begin
        if (s_pick) n_df_slot[c] = x_pick;
        if (s_dfr) begin
          n_rom_req[c]     = 1'b1;
          n_rom_is_desc[c] = 1'b1;
          n_rom_addr[c]    = df_addr;
        end
        if (pass_end) begin
          n_stb[c]   = 1'b1;
          n_out_l[c] = clamp16(acc_l[c]);
          n_out_r[c] = clamp16(acc_r[c]);
        end
        if (t1 && f2_valid[c]) begin
          n_rom_req[c]     = 1'b1;
          n_rom_is_desc[c] = 1'b0;
          n_rom_addr[c]    = f2_addr[c];
        end
        if (t0) begin
          n_play_slot[c] = x_slot;
          if (m1[22]) begin
            n_rom_req[c]     = 1'b1;
            n_rom_is_desc[c] = 1'b0;
            n_rom_addr[c]    = m1[21:0];
          end
        end
      end
      if (i_rst[c]) begin
        n_rom_req[c] = 1'b0; n_rom_is_desc[c] = 1'b0; n_rom_addr[c] = 22'd0;
        n_df_slot[c] = 5'd0; n_play_slot[c] = 5'd0; n_stb[c] = 1'b0;
        n_out_l[c] = 16'sd0; n_out_r[c] = 16'sd0;
      end
    end
  end
  assign rom_req1    = rom_req[0];
  assign rom_addr1   = rom_addr[0];
  assign rom_slot1   = rom_is_desc[0] ? df_slot[0] : play_slot[0];
  assign sample_stb1 = stb[0];
  assign out_l1      = out_l[0];
  assign out_r1      = out_r[0];
  assign rom_req2    = n_rom_req[1];
  assign rom_addr2   = n_rom_addr[1];
  assign rom_slot2   = n_rom_is_desc[1] ? n_df_slot[1] : n_play_slot[1];
  assign sample_stb2 = n_stb[1];
  assign out_l2      = n_out_l[1];
  assign out_r2      = n_out_r[1];

  // ------------------------------------------------------------------ the state
  // Per chip in the original's order - register write, ROM answer, tick - so that where two
  // of them assign the same bit in one clock the same one wins.
  always_ff @(posedge clk) begin
    for (int c = 0; c < 2; c++) begin
      rom_req[c]     <= n_rom_req[c];
      rom_is_desc[c] <= n_rom_is_desc[c];
      rom_addr[c]    <= n_rom_addr[c];
      df_slot[c]     <= n_df_slot[c];
      play_slot[c]   <= n_play_slot[c];
      stb[c]         <= n_stb[c];
      out_l[c]       <= n_out_l[c];
      out_r[c]       <= n_out_r[c];
      // the forwards: a write in this clock to the word a registered read is taking
      w_d[c]     <= i_wd[c];
      pan_fwd[c] <= sreg_we[c] && cur_reg[c] == 3'd0 && cur_slot[c] == play_slot[c];
      lvl_fwd[c] <= sreg_we[c] && cur_reg[c] == 3'd5 && cur_slot[c] == play_slot[c];
      pit_fwd[c] <= sreg_we[c] && cur_reg[c] == 3'd2 && cur_slot[c] == st_rd_addr[c];
      oct_fwd[c] <= sreg_we[c] && cur_reg[c] == 3'd3 && cur_slot[c] == st_rd_addr[c];
      o5_fwd[c]  <= sreg_we[c] && cur_reg[c] == 3'd3 && !i_rst[c];
      kon_fwd[c] <= kon_we[c] && cur_slot[c] == df_slot[c];
      kon_fwd_d[c] <= o5_cur[c];
      rel_fwd[c] <= df_done[c] && df_slot[c] == cur_slot_n[c];

      if (i_rst[c]) begin
        cur_slot[c] <= 5'd0; cur_slot_valid[c] <= 1'b1; cur_reg[c] <= 3'd0;
        sreg2b0[c] <= 28'd0;
        s_active[c] <= 28'd0; pos_zero[c] <= 28'd0; eg_zero[c] <= 28'd0; rel_pend[c] <= 28'd0;
        desc_pending[c] <= 28'd0; key_wait[c] <= 28'd0;
        df_sample[c] <= 9'd0; df_idx[c] <= 4'd0; df_busy[c] <= 1'b0;
        for (int i = 0; i < 11; i++) df_buf[c][i] <= 8'd0;
        desc_fwd[c] <= 1'b0; kon_used[c] <= 5'd0;
        tick[c] <= 3'd0; slot[c] <= 5'd0;
        acc_l[c] <= 22'sd0; acc_r[c] <= 22'sd0;
        eg_p_valid[c] <= 1'b0; eg_p_slot[c] <= 5'd0; eg_p_state[c] <= 2'd0; eg_p_vol[c] <= 26'd0;
        eg_p_dl[c] <= 4'd0; eg_p_zero[c] <= 1'b0; eg_p_rel[c] <= 1'b0;
        egs_addr[c] <= 7'd0; gain_addr[c] <= 10'd0;
        mac_pend[c] <= 1'b0; smp_hi[c] <= 8'd0; smp_lo[c] <= 8'd0;
        f_ph[c] <= 1'b0; f2_pend[c] <= 1'b0; f2_valid[c] <= 1'b0; f2_addr[c] <= 22'd0;
        m_fmt12[c] <= 1'b0; m_odd[c] <= 1'b0; m_chg[c] <= 1'b0; m_fpart[c] <= 12'd0; m_prev[c] <= 16'd0;
        tl_pend[c] <= 1'b0;
        lp_pend[c] <= 1'b0; pos_pend[c] <= 1'b0;
      end
      else begin
        desc_fwd[c] <= 1'b0;
        if (df_done[c] && lfo_cpu[c]) begin
          lp_pend[c] <= 1'b1;
          lp_a[c]    <= df_slot[c];
          lp_d6[c]   <= df_buf[c][7];
          lp_d7[c]   <= i_dat[c][3:0];
        end
        else if (!lfo_cpu[c]) lp_pend[c] <= 1'b0;
        if (!tl_cpu_we[c] || cur_slot[c] == tl_pend_a[c]) tl_pend[c] <= 1'b0;

        // ---- the register interface, taken on every clock
        if (i_wr[c]) begin
          case (i_addr[c])
            2'd1: begin
              // the slot selector; every eighth value is a hole
              cur_slot_valid[c] <= (i_wd[c][2:0] != 3'd7);
              cur_slot[c]       <= cur_slot_n[c];
            end
            2'd2: cur_reg[c] <= (i_wd[c] > 8'd7) ? 3'd7 : i_wd[c][2:0];
            2'd0: if (cur_slot_valid[c]) begin
              if (cur_reg[c] == 3'd2) sreg2b0[c][cur_slot[c]] <= i_wd[c][0];
              if (cur_reg[c] == 3'd1) begin
                // a new sample number: fetch its descriptor; a playing voice restarts with it
                desc_pending[c][cur_slot[c]] <= 1'b1;
                if (s_active[c][cur_slot[c]]) begin
                  s_active[c][cur_slot[c]] <= 1'b0;
                  key_wait[c][cur_slot[c]] <= 1'b1;
                end
              end
              if (cur_reg[c] == 3'd4) begin
                if (i_wd[c][7]) begin
                  // key-on: the voice starts when its descriptor has been fetched
                  s_active[c][cur_slot[c]]     <= 1'b0;
                  key_wait[c][cur_slot[c]]     <= 1'b1;
                  desc_pending[c][cur_slot[c]] <= 1'b1;
                end
                else if (s_active[c][cur_slot[c]] &&
                         (rel_fwd[c] ? df_buf[c][10][3:0] : rel_rd[c]) != 4'hf) begin
                  // key-off of a playing voice with a release rate: RELEASE, it stops at zero
                  rel_pend[c][cur_slot[c]] <= 1'b1;
                end
                else begin
                  // release rate F, or not playing: stop at once
                  s_active[c][cur_slot[c]] <= 1'b0;
                  key_wait[c][cur_slot[c]] <= 1'b0;
                end
              end
            end
            default: ;
          endcase
        end

        // ---- the sample ROM's answer, taken on every clock
        if (rom_req[c] && i_ack[c]) begin
          if (rom_is_desc[c]) begin
            if (df_idx[c] != 4'd11) begin
              df_buf[c][df_idx[c]] <= i_dat[c];
              df_idx[c] <= df_idx[c] + 4'd1;
            end
            else begin
              // the descriptor is complete (the RAMs take it with df_done)
              df_busy[c]  <= 1'b0;
              desc_fwd[c] <= (df_slot[c] == st_rd_addr[c]);
              kon_used[c] <= kon_fwd[c] ? kon_fwd_d[c] : kon_rd[c];
              if (key_wait[c][df_slot[c]]) begin
                s_active[c][df_slot[c]] <= 1'b1;
                pos_zero[c][df_slot[c]] <= 1'b1;
                eg_zero[c][df_slot[c]]  <= 1'b1;
                rel_pend[c][df_slot[c]] <= 1'b0;
                key_wait[c][df_slot[c]] <= 1'b0;
              end
            end
          end
          else if (f_ph[c]) smp_lo[c] <= i_dat[c];
          else              smp_hi[c] <= i_dat[c];
        end

        // ---- the mix's second half
        if (c_v && c_c == c[0]) begin
          acc_l[c] <= acc_l[c] + {{4{panned_l[17]}}, panned_l};
          acc_r[c] <= acc_r[c] + {{4{panned_r[17]}}, panned_r};
        end

        // ---- the tick, with the shared datapath's results
        if (sel == c[0]) begin
          if (s_pick) begin
            df_sample[c] <= pick_sample;
            df_idx[c]    <= 4'd0;
            df_busy[c]   <= 1'b1;
            desc_pending[c][x_pick] <= 1'b0;
          end
          if (s_stp) begin
            tick[c] <= tick[c] + 3'd1;
            if (t7) begin
              if (pass_end) begin
                slot[c]  <= 5'd0;
                acc_l[c] <= 22'sd0;
                acc_r[c] <= 22'sd0;
              end
              else slot[c] <= x_slot + 5'd1;
            end
          end
          if (t2) begin
            eg_p_valid[c] <= 1'b0;
            gain_addr[c]  <= eg_next_vol[25:16];
            if (!eg_stale) begin
              if (eg_p_zero[c]) eg_zero[c][x_egslot]  <= 1'b0;
              if (eg_p_rel[c])  rel_pend[c][x_egslot] <= 1'b0;
              if (eg_next_dead) s_active[c][x_egslot] <= 1'b0;
            end
          end
          if (t1) begin
            // the 12-bit voice's second byte, the middle of the three
            f2_pend[c] <= 1'b0;
            f_ph[c]    <= 1'b1;
            if (!f2_valid[c]) smp_lo[c] <= 8'h00;
          end
          if (t4) mac_pend[c] <= 1'b0;
          if (r2) vstep[c] <= vstep_n;
          if (r3) m_lerp[c] <= lerp_s;
          if (t3) begin
            m_chg[c]    <= pos_chg;
            pos_pend[c] <= 1'b0;
          end
          if (t4 && tl_move && !(tl_cpu_we[c] && cur_slot[c] == play_slot[c])) begin
            tl_pend[c]   <= 1'b1;
            tl_pend_a[c] <= play_slot[c];
            tl_pend_d[c] <= tl_next;
          end
          if (t0) begin
            m_pzero[c]  <= x_pzero;
            pos_pend[c] <= 1'b1;
            l_atri[c]   <= lfo_atri(aph_n[15:8]);
            l_trem[c]   <= l_tr;
            l_vibon[c]  <= l_vib != 3'd0;
            pos_zero[c][x_slot] <= 1'b0;
            m_fpart[c] <= s_pos[11:0];
            m_prev[c]  <= s_prev;
            m_fmt12[c] <= s_fmt12;
            m_odd[c]   <= spos[0];
            mac_pend[c] <= 1'b1;
            f_ph[c]     <= 1'b0;
            f2_pend[c]  <= s_fmt12;
            f2_valid[c] <= m2[22];
            f2_addr[c]  <= m2[21:0];
            if (!m1[22]) smp_hi[c] <= 8'h00;
            eg_p_valid[c] <= 1'b1;
            eg_p_slot[c]  <= x_slot;
            eg_p_state[c] <= st0;
            eg_p_vol[c]   <= x_ezero ? 26'd0 : eg_rd[25:0];
            eg_p_dl[c]    <= s_egr[3:0];
            eg_p_zero[c]  <= x_ezero;
            eg_p_rel[c]   <= x_rel;
            egs_addr[c]   <= egs_addr_n;
          end
        end
      end
    end
  end

endmodule


// 2^A words in a block RAM, one write port, one registered read port; a read of the word
// being written returns the old one, as the plain array does in simulation.
module m1_mpcm_ram #(
    parameter int W = 8,
    parameter int A = 5
) (
    input  logic         clk,
    input  logic         we,
    input  logic [A-1:0] wa,
    input  logic [W-1:0] wd,
    input  logic [A-1:0] ra,
    output logic [W-1:0] q
);
  (* ramstyle = "M10K" *) logic [W-1:0] m [0:(1 << A) - 1];
  always_ff @(posedge clk) begin
    if (we) m[wa] <= wd;
    q <= m[ra];
  end
endmodule


// The same in LUT RAM (MLAB) for the narrow tables, whose block RAMs are wanted elsewhere (the
// 3D layer's segment table, the music board): the read is asynchronous and registered here, so
// a read of the word being written at that clock still returns the old one.
module m1_mpcm_mlab #(
    parameter int W = 8,
    parameter int A = 5
) (
    input  logic         clk,
    input  logic         we,
    input  logic [A-1:0] wa,
    input  logic [W-1:0] wd,
    input  logic [A-1:0] ra,
    output logic [W-1:0] q
);
  // (2026-11-29: back in a block RAM - 50 M10K were free after the 3D layer left the SDRAM, and each of these six
  // small RAMs took a whole MLAB, ten ALMs, while the design no longer fitted by 5-7 LABs. The read is registered,
  // so an M10K does the same: old data when the same word is written at that clock, as written here.)
  (* ramstyle = "M10K" *) logic [W-1:0] m [0:(1 << A) - 1];
  wire [W-1:0] rd = m[ra];
  always_ff @(posedge clk) begin
    if (we) m[wa] <= wd;
    q <= rd;
  end
endmodule


// 32 words of two bytes in a block RAM, each byte with its own write enable; one registered
// read port (Intel's template for a RAM with byte enables).
module m1_mpcm_ram2 (
    input  logic       clk,
    input  logic       we0,
    input  logic       we1,
    input  logic [4:0] wa,
    input  logic [7:0] wd0,
    input  logic [7:0] wd1,
    input  logic [4:0] ra,
    output logic [7:0] q0,
    output logic [7:0] q1
);
  (* ramstyle = "M10K" *) logic [1:0][7:0] m [0:31];
  logic [1:0][7:0] q;
  always_ff @(posedge clk) begin
    if (we0 || we1) begin
      if (we0) m[wa][0] <= wd0;
      if (we1) m[wa][1] <= wd1;
    end
    q <= m[ra];
  end
  assign q0 = q[0];
  assign q1 = q[1];
endmodule


// 32 words in LUT RAM, read in the same clock. The construct is the original's for its
// register 1 (no_rw_check: a read of the word being written returns the old one; where one
// written in the clock before matters, m1_mpcm_pair bypasses it or does not read it).
module m1_mpcm_lutram #(
    parameter int W = 8
) (
    input  logic         clk,
    input  logic         we,
    input  logic [4:0]   wa,
    input  logic [W-1:0] wd,
    input  logic [4:0]   ra,
    output logic [W-1:0] q
);
  (* ramstyle = "MLAB, no_rw_check" *) reg [W-1:0] m [0:31];
  initial for (int i = 0; i < 32; i++) m[i] = '0;
  always @(posedge clk) if (we) m[wa] <= wd;
  assign q = m[ra];
endmodule


// gew.cpp's level and pan table (its left table for pan 0..7: {row, level} -> the factor, 4096
// = 4 times full scale), made from third_party/sega-model1-mister/sim/sound/multipcm_ref.h.
module m1_mpcm_panrom (
    input  logic        clk,
    input  logic [9:0]  a,
    output logic [10:0] q
);
  always_ff @(posedge clk) begin
    case (a)
      10'd0: q <= 11'd1024; 10'd1: q <= 11'd980; 10'd2: q <= 11'd939; 10'd3: q <= 11'd899; 10'd4: q <= 11'd861; 10'd5: q <= 11'd825; 10'd6: q <= 11'd790; 10'd7: q <= 11'd756;
      10'd8: q <= 11'd724; 10'd9: q <= 11'd694; 10'd10: q <= 11'd664; 10'd11: q <= 11'd636; 10'd12: q <= 11'd609; 10'd13: q <= 11'd584; 10'd14: q <= 11'd559; 10'd15: q <= 11'd535;
      10'd16: q <= 11'd513; 10'd17: q <= 11'd491; 10'd18: q <= 11'd470; 10'd19: q <= 11'd450; 10'd20: q <= 11'd431; 10'd21: q <= 11'd413; 10'd22: q <= 11'd396; 10'd23: q <= 11'd379;
      10'd24: q <= 11'd363; 10'd25: q <= 11'd347; 10'd26: q <= 11'd333; 10'd27: q <= 11'd319; 10'd28: q <= 11'd305; 10'd29: q <= 11'd292; 10'd30: q <= 11'd280; 10'd31: q <= 11'd268;
      10'd32: q <= 11'd257; 10'd33: q <= 11'd246; 10'd34: q <= 11'd235; 10'd35: q <= 11'd225; 10'd36: q <= 11'd216; 10'd37: q <= 11'd207; 10'd38: q <= 11'd198; 10'd39: q <= 11'd190;
      10'd40: q <= 11'd182; 10'd41: q <= 11'd174; 10'd42: q <= 11'd167; 10'd43: q <= 11'd159; 10'd44: q <= 11'd153; 10'd45: q <= 11'd146; 10'd46: q <= 11'd140; 10'd47: q <= 11'd134;
      10'd48: q <= 11'd128; 10'd49: q <= 11'd123; 10'd50: q <= 11'd118; 10'd51: q <= 11'd113; 10'd52: q <= 11'd108; 10'd53: q <= 11'd103; 10'd54: q <= 11'd99; 10'd55: q <= 11'd95;
      10'd56: q <= 11'd91; 10'd57: q <= 11'd87; 10'd58: q <= 11'd83; 10'd59: q <= 11'd80; 10'd60: q <= 11'd76; 10'd61: q <= 11'd73; 10'd62: q <= 11'd70; 10'd63: q <= 11'd67;
      10'd64: q <= 11'd64; 10'd65: q <= 11'd61; 10'd66: q <= 11'd59; 10'd67: q <= 11'd56; 10'd68: q <= 11'd54; 10'd69: q <= 11'd52; 10'd70: q <= 11'd49; 10'd71: q <= 11'd47;
      10'd72: q <= 11'd45; 10'd73: q <= 11'd43; 10'd74: q <= 11'd41; 10'd75: q <= 11'd40; 10'd76: q <= 11'd38; 10'd77: q <= 11'd36; 10'd78: q <= 11'd35; 10'd79: q <= 11'd33;
      10'd80: q <= 11'd32; 10'd81: q <= 11'd31; 10'd82: q <= 11'd29; 10'd83: q <= 11'd28; 10'd84: q <= 11'd27; 10'd85: q <= 11'd26; 10'd86: q <= 11'd24; 10'd87: q <= 11'd23;
      10'd88: q <= 11'd22; 10'd89: q <= 11'd21; 10'd90: q <= 11'd21; 10'd91: q <= 11'd20; 10'd92: q <= 11'd19; 10'd93: q <= 11'd18; 10'd94: q <= 11'd17; 10'd95: q <= 11'd16;
      10'd96: q <= 11'd16; 10'd97: q <= 11'd15; 10'd98: q <= 11'd14; 10'd99: q <= 11'd14; 10'd100: q <= 11'd13; 10'd101: q <= 11'd13; 10'd102: q <= 11'd12; 10'd103: q <= 11'd11;
      10'd104: q <= 11'd11; 10'd105: q <= 11'd11; 10'd106: q <= 11'd10; 10'd107: q <= 11'd10; 10'd108: q <= 11'd9; 10'd109: q <= 11'd9; 10'd110: q <= 11'd8; 10'd111: q <= 11'd8;
      10'd112: q <= 11'd8; 10'd113: q <= 11'd7; 10'd114: q <= 11'd7; 10'd115: q <= 11'd7; 10'd116: q <= 11'd6; 10'd117: q <= 11'd6; 10'd118: q <= 11'd6; 10'd119: q <= 11'd6;
      10'd120: q <= 11'd5; 10'd121: q <= 11'd5; 10'd122: q <= 11'd5; 10'd123: q <= 11'd5; 10'd124: q <= 11'd4; 10'd125: q <= 11'd4; 10'd126: q <= 11'd4; 10'd127: q <= 11'd4;
      10'd128: q <= 11'd724; 10'd129: q <= 11'd694; 10'd130: q <= 11'd664; 10'd131: q <= 11'd636; 10'd132: q <= 11'd609; 10'd133: q <= 11'd584; 10'd134: q <= 11'd559; 10'd135: q <= 11'd535;
      10'd136: q <= 11'd513; 10'd137: q <= 11'd491; 10'd138: q <= 11'd470; 10'd139: q <= 11'd450; 10'd140: q <= 11'd431; 10'd141: q <= 11'd413; 10'd142: q <= 11'd396; 10'd143: q <= 11'd379;
      10'd144: q <= 11'd363; 10'd145: q <= 11'd347; 10'd146: q <= 11'd333; 10'd147: q <= 11'd319; 10'd148: q <= 11'd305; 10'd149: q <= 11'd292; 10'd150: q <= 11'd280; 10'd151: q <= 11'd268;
      10'd152: q <= 11'd257; 10'd153: q <= 11'd246; 10'd154: q <= 11'd235; 10'd155: q <= 11'd225; 10'd156: q <= 11'd216; 10'd157: q <= 11'd207; 10'd158: q <= 11'd198; 10'd159: q <= 11'd190;
      10'd160: q <= 11'd182; 10'd161: q <= 11'd174; 10'd162: q <= 11'd167; 10'd163: q <= 11'd159; 10'd164: q <= 11'd153; 10'd165: q <= 11'd146; 10'd166: q <= 11'd140; 10'd167: q <= 11'd134;
      10'd168: q <= 11'd128; 10'd169: q <= 11'd123; 10'd170: q <= 11'd118; 10'd171: q <= 11'd113; 10'd172: q <= 11'd108; 10'd173: q <= 11'd103; 10'd174: q <= 11'd99; 10'd175: q <= 11'd95;
      10'd176: q <= 11'd91; 10'd177: q <= 11'd87; 10'd178: q <= 11'd83; 10'd179: q <= 11'd80; 10'd180: q <= 11'd76; 10'd181: q <= 11'd73; 10'd182: q <= 11'd70; 10'd183: q <= 11'd67;
      10'd184: q <= 11'd64; 10'd185: q <= 11'd61; 10'd186: q <= 11'd59; 10'd187: q <= 11'd56; 10'd188: q <= 11'd54; 10'd189: q <= 11'd52; 10'd190: q <= 11'd49; 10'd191: q <= 11'd47;
      10'd192: q <= 11'd45; 10'd193: q <= 11'd43; 10'd194: q <= 11'd41; 10'd195: q <= 11'd40; 10'd196: q <= 11'd38; 10'd197: q <= 11'd36; 10'd198: q <= 11'd35; 10'd199: q <= 11'd33;
      10'd200: q <= 11'd32; 10'd201: q <= 11'd31; 10'd202: q <= 11'd29; 10'd203: q <= 11'd28; 10'd204: q <= 11'd27; 10'd205: q <= 11'd26; 10'd206: q <= 11'd24; 10'd207: q <= 11'd23;
      10'd208: q <= 11'd22; 10'd209: q <= 11'd21; 10'd210: q <= 11'd21; 10'd211: q <= 11'd20; 10'd212: q <= 11'd19; 10'd213: q <= 11'd18; 10'd214: q <= 11'd17; 10'd215: q <= 11'd16;
      10'd216: q <= 11'd16; 10'd217: q <= 11'd15; 10'd218: q <= 11'd14; 10'd219: q <= 11'd14; 10'd220: q <= 11'd13; 10'd221: q <= 11'd13; 10'd222: q <= 11'd12; 10'd223: q <= 11'd11;
      10'd224: q <= 11'd11; 10'd225: q <= 11'd11; 10'd226: q <= 11'd10; 10'd227: q <= 11'd10; 10'd228: q <= 11'd9; 10'd229: q <= 11'd9; 10'd230: q <= 11'd8; 10'd231: q <= 11'd8;
      10'd232: q <= 11'd8; 10'd233: q <= 11'd7; 10'd234: q <= 11'd7; 10'd235: q <= 11'd7; 10'd236: q <= 11'd6; 10'd237: q <= 11'd6; 10'd238: q <= 11'd6; 10'd239: q <= 11'd6;
      10'd240: q <= 11'd5; 10'd241: q <= 11'd5; 10'd242: q <= 11'd5; 10'd243: q <= 11'd5; 10'd244: q <= 11'd4; 10'd245: q <= 11'd4; 10'd246: q <= 11'd4; 10'd247: q <= 11'd4;
      10'd248: q <= 11'd4; 10'd249: q <= 11'd3; 10'd250: q <= 11'd3; 10'd251: q <= 11'd3; 10'd252: q <= 11'd3; 10'd253: q <= 11'd3; 10'd254: q <= 11'd3; 10'd255: q <= 11'd3;
      10'd256: q <= 11'd513; 10'd257: q <= 11'd491; 10'd258: q <= 11'd470; 10'd259: q <= 11'd450; 10'd260: q <= 11'd431; 10'd261: q <= 11'd413; 10'd262: q <= 11'd396; 10'd263: q <= 11'd379;
      10'd264: q <= 11'd363; 10'd265: q <= 11'd347; 10'd266: q <= 11'd333; 10'd267: q <= 11'd319; 10'd268: q <= 11'd305; 10'd269: q <= 11'd292; 10'd270: q <= 11'd280; 10'd271: q <= 11'd268;
      10'd272: q <= 11'd257; 10'd273: q <= 11'd246; 10'd274: q <= 11'd235; 10'd275: q <= 11'd225; 10'd276: q <= 11'd216; 10'd277: q <= 11'd207; 10'd278: q <= 11'd198; 10'd279: q <= 11'd190;
      10'd280: q <= 11'd182; 10'd281: q <= 11'd174; 10'd282: q <= 11'd167; 10'd283: q <= 11'd159; 10'd284: q <= 11'd153; 10'd285: q <= 11'd146; 10'd286: q <= 11'd140; 10'd287: q <= 11'd134;
      10'd288: q <= 11'd128; 10'd289: q <= 11'd123; 10'd290: q <= 11'd118; 10'd291: q <= 11'd113; 10'd292: q <= 11'd108; 10'd293: q <= 11'd103; 10'd294: q <= 11'd99; 10'd295: q <= 11'd95;
      10'd296: q <= 11'd91; 10'd297: q <= 11'd87; 10'd298: q <= 11'd83; 10'd299: q <= 11'd80; 10'd300: q <= 11'd76; 10'd301: q <= 11'd73; 10'd302: q <= 11'd70; 10'd303: q <= 11'd67;
      10'd304: q <= 11'd64; 10'd305: q <= 11'd61; 10'd306: q <= 11'd59; 10'd307: q <= 11'd56; 10'd308: q <= 11'd54; 10'd309: q <= 11'd52; 10'd310: q <= 11'd49; 10'd311: q <= 11'd47;
      10'd312: q <= 11'd45; 10'd313: q <= 11'd43; 10'd314: q <= 11'd41; 10'd315: q <= 11'd40; 10'd316: q <= 11'd38; 10'd317: q <= 11'd36; 10'd318: q <= 11'd35; 10'd319: q <= 11'd33;
      10'd320: q <= 11'd32; 10'd321: q <= 11'd31; 10'd322: q <= 11'd29; 10'd323: q <= 11'd28; 10'd324: q <= 11'd27; 10'd325: q <= 11'd26; 10'd326: q <= 11'd24; 10'd327: q <= 11'd23;
      10'd328: q <= 11'd22; 10'd329: q <= 11'd21; 10'd330: q <= 11'd21; 10'd331: q <= 11'd20; 10'd332: q <= 11'd19; 10'd333: q <= 11'd18; 10'd334: q <= 11'd17; 10'd335: q <= 11'd16;
      10'd336: q <= 11'd16; 10'd337: q <= 11'd15; 10'd338: q <= 11'd14; 10'd339: q <= 11'd14; 10'd340: q <= 11'd13; 10'd341: q <= 11'd13; 10'd342: q <= 11'd12; 10'd343: q <= 11'd11;
      10'd344: q <= 11'd11; 10'd345: q <= 11'd11; 10'd346: q <= 11'd10; 10'd347: q <= 11'd10; 10'd348: q <= 11'd9; 10'd349: q <= 11'd9; 10'd350: q <= 11'd8; 10'd351: q <= 11'd8;
      10'd352: q <= 11'd8; 10'd353: q <= 11'd7; 10'd354: q <= 11'd7; 10'd355: q <= 11'd7; 10'd356: q <= 11'd6; 10'd357: q <= 11'd6; 10'd358: q <= 11'd6; 10'd359: q <= 11'd6;
      10'd360: q <= 11'd5; 10'd361: q <= 11'd5; 10'd362: q <= 11'd5; 10'd363: q <= 11'd5; 10'd364: q <= 11'd4; 10'd365: q <= 11'd4; 10'd366: q <= 11'd4; 10'd367: q <= 11'd4;
      10'd368: q <= 11'd4; 10'd369: q <= 11'd3; 10'd370: q <= 11'd3; 10'd371: q <= 11'd3; 10'd372: q <= 11'd3; 10'd373: q <= 11'd3; 10'd374: q <= 11'd3; 10'd375: q <= 11'd3;
      10'd376: q <= 11'd2; 10'd377: q <= 11'd2; 10'd378: q <= 11'd2; 10'd379: q <= 11'd2; 10'd380: q <= 11'd2; 10'd381: q <= 11'd2; 10'd382: q <= 11'd2; 10'd383: q <= 11'd2;
      10'd384: q <= 11'd363; 10'd385: q <= 11'd347; 10'd386: q <= 11'd333; 10'd387: q <= 11'd319; 10'd388: q <= 11'd305; 10'd389: q <= 11'd292; 10'd390: q <= 11'd280; 10'd391: q <= 11'd268;
      10'd392: q <= 11'd257; 10'd393: q <= 11'd246; 10'd394: q <= 11'd235; 10'd395: q <= 11'd225; 10'd396: q <= 11'd216; 10'd397: q <= 11'd207; 10'd398: q <= 11'd198; 10'd399: q <= 11'd190;
      10'd400: q <= 11'd182; 10'd401: q <= 11'd174; 10'd402: q <= 11'd167; 10'd403: q <= 11'd159; 10'd404: q <= 11'd153; 10'd405: q <= 11'd146; 10'd406: q <= 11'd140; 10'd407: q <= 11'd134;
      10'd408: q <= 11'd128; 10'd409: q <= 11'd123; 10'd410: q <= 11'd118; 10'd411: q <= 11'd113; 10'd412: q <= 11'd108; 10'd413: q <= 11'd103; 10'd414: q <= 11'd99; 10'd415: q <= 11'd95;
      10'd416: q <= 11'd91; 10'd417: q <= 11'd87; 10'd418: q <= 11'd83; 10'd419: q <= 11'd80; 10'd420: q <= 11'd76; 10'd421: q <= 11'd73; 10'd422: q <= 11'd70; 10'd423: q <= 11'd67;
      10'd424: q <= 11'd64; 10'd425: q <= 11'd61; 10'd426: q <= 11'd59; 10'd427: q <= 11'd56; 10'd428: q <= 11'd54; 10'd429: q <= 11'd52; 10'd430: q <= 11'd49; 10'd431: q <= 11'd47;
      10'd432: q <= 11'd45; 10'd433: q <= 11'd43; 10'd434: q <= 11'd41; 10'd435: q <= 11'd40; 10'd436: q <= 11'd38; 10'd437: q <= 11'd36; 10'd438: q <= 11'd35; 10'd439: q <= 11'd33;
      10'd440: q <= 11'd32; 10'd441: q <= 11'd31; 10'd442: q <= 11'd29; 10'd443: q <= 11'd28; 10'd444: q <= 11'd27; 10'd445: q <= 11'd26; 10'd446: q <= 11'd24; 10'd447: q <= 11'd23;
      10'd448: q <= 11'd22; 10'd449: q <= 11'd21; 10'd450: q <= 11'd21; 10'd451: q <= 11'd20; 10'd452: q <= 11'd19; 10'd453: q <= 11'd18; 10'd454: q <= 11'd17; 10'd455: q <= 11'd16;
      10'd456: q <= 11'd16; 10'd457: q <= 11'd15; 10'd458: q <= 11'd14; 10'd459: q <= 11'd14; 10'd460: q <= 11'd13; 10'd461: q <= 11'd13; 10'd462: q <= 11'd12; 10'd463: q <= 11'd11;
      10'd464: q <= 11'd11; 10'd465: q <= 11'd11; 10'd466: q <= 11'd10; 10'd467: q <= 11'd10; 10'd468: q <= 11'd9; 10'd469: q <= 11'd9; 10'd470: q <= 11'd8; 10'd471: q <= 11'd8;
      10'd472: q <= 11'd8; 10'd473: q <= 11'd7; 10'd474: q <= 11'd7; 10'd475: q <= 11'd7; 10'd476: q <= 11'd6; 10'd477: q <= 11'd6; 10'd478: q <= 11'd6; 10'd479: q <= 11'd6;
      10'd480: q <= 11'd5; 10'd481: q <= 11'd5; 10'd482: q <= 11'd5; 10'd483: q <= 11'd5; 10'd484: q <= 11'd4; 10'd485: q <= 11'd4; 10'd486: q <= 11'd4; 10'd487: q <= 11'd4;
      10'd488: q <= 11'd4; 10'd489: q <= 11'd3; 10'd490: q <= 11'd3; 10'd491: q <= 11'd3; 10'd492: q <= 11'd3; 10'd493: q <= 11'd3; 10'd494: q <= 11'd3; 10'd495: q <= 11'd3;
      10'd496: q <= 11'd2; 10'd497: q <= 11'd2; 10'd498: q <= 11'd2; 10'd499: q <= 11'd2; 10'd500: q <= 11'd2; 10'd501: q <= 11'd2; 10'd502: q <= 11'd2; 10'd503: q <= 11'd2;
      10'd504: q <= 11'd2; 10'd505: q <= 11'd1; 10'd506: q <= 11'd1; 10'd507: q <= 11'd1; 10'd508: q <= 11'd1; 10'd509: q <= 11'd1; 10'd510: q <= 11'd1; 10'd511: q <= 11'd1;
      10'd512: q <= 11'd257; 10'd513: q <= 11'd246; 10'd514: q <= 11'd235; 10'd515: q <= 11'd225; 10'd516: q <= 11'd216; 10'd517: q <= 11'd207; 10'd518: q <= 11'd198; 10'd519: q <= 11'd190;
      10'd520: q <= 11'd182; 10'd521: q <= 11'd174; 10'd522: q <= 11'd167; 10'd523: q <= 11'd159; 10'd524: q <= 11'd153; 10'd525: q <= 11'd146; 10'd526: q <= 11'd140; 10'd527: q <= 11'd134;
      10'd528: q <= 11'd128; 10'd529: q <= 11'd123; 10'd530: q <= 11'd118; 10'd531: q <= 11'd113; 10'd532: q <= 11'd108; 10'd533: q <= 11'd103; 10'd534: q <= 11'd99; 10'd535: q <= 11'd95;
      10'd536: q <= 11'd91; 10'd537: q <= 11'd87; 10'd538: q <= 11'd83; 10'd539: q <= 11'd80; 10'd540: q <= 11'd76; 10'd541: q <= 11'd73; 10'd542: q <= 11'd70; 10'd543: q <= 11'd67;
      10'd544: q <= 11'd64; 10'd545: q <= 11'd61; 10'd546: q <= 11'd59; 10'd547: q <= 11'd56; 10'd548: q <= 11'd54; 10'd549: q <= 11'd52; 10'd550: q <= 11'd49; 10'd551: q <= 11'd47;
      10'd552: q <= 11'd45; 10'd553: q <= 11'd43; 10'd554: q <= 11'd41; 10'd555: q <= 11'd40; 10'd556: q <= 11'd38; 10'd557: q <= 11'd36; 10'd558: q <= 11'd35; 10'd559: q <= 11'd33;
      10'd560: q <= 11'd32; 10'd561: q <= 11'd31; 10'd562: q <= 11'd29; 10'd563: q <= 11'd28; 10'd564: q <= 11'd27; 10'd565: q <= 11'd26; 10'd566: q <= 11'd24; 10'd567: q <= 11'd23;
      10'd568: q <= 11'd22; 10'd569: q <= 11'd21; 10'd570: q <= 11'd21; 10'd571: q <= 11'd20; 10'd572: q <= 11'd19; 10'd573: q <= 11'd18; 10'd574: q <= 11'd17; 10'd575: q <= 11'd16;
      10'd576: q <= 11'd16; 10'd577: q <= 11'd15; 10'd578: q <= 11'd14; 10'd579: q <= 11'd14; 10'd580: q <= 11'd13; 10'd581: q <= 11'd13; 10'd582: q <= 11'd12; 10'd583: q <= 11'd11;
      10'd584: q <= 11'd11; 10'd585: q <= 11'd11; 10'd586: q <= 11'd10; 10'd587: q <= 11'd10; 10'd588: q <= 11'd9; 10'd589: q <= 11'd9; 10'd590: q <= 11'd8; 10'd591: q <= 11'd8;
      10'd592: q <= 11'd8; 10'd593: q <= 11'd7; 10'd594: q <= 11'd7; 10'd595: q <= 11'd7; 10'd596: q <= 11'd6; 10'd597: q <= 11'd6; 10'd598: q <= 11'd6; 10'd599: q <= 11'd6;
      10'd600: q <= 11'd5; 10'd601: q <= 11'd5; 10'd602: q <= 11'd5; 10'd603: q <= 11'd5; 10'd604: q <= 11'd4; 10'd605: q <= 11'd4; 10'd606: q <= 11'd4; 10'd607: q <= 11'd4;
      10'd608: q <= 11'd4; 10'd609: q <= 11'd3; 10'd610: q <= 11'd3; 10'd611: q <= 11'd3; 10'd612: q <= 11'd3; 10'd613: q <= 11'd3; 10'd614: q <= 11'd3; 10'd615: q <= 11'd3;
      10'd616: q <= 11'd2; 10'd617: q <= 11'd2; 10'd618: q <= 11'd2; 10'd619: q <= 11'd2; 10'd620: q <= 11'd2; 10'd621: q <= 11'd2; 10'd622: q <= 11'd2; 10'd623: q <= 11'd2;
      10'd624: q <= 11'd2; 10'd625: q <= 11'd1; 10'd626: q <= 11'd1; 10'd627: q <= 11'd1; 10'd628: q <= 11'd1; 10'd629: q <= 11'd1; 10'd630: q <= 11'd1; 10'd631: q <= 11'd1;
      10'd632: q <= 11'd1; 10'd633: q <= 11'd1; 10'd634: q <= 11'd1; 10'd635: q <= 11'd1; 10'd636: q <= 11'd1; 10'd637: q <= 11'd1; 10'd638: q <= 11'd1; 10'd639: q <= 11'd1;
      10'd640: q <= 11'd182; 10'd641: q <= 11'd174; 10'd642: q <= 11'd167; 10'd643: q <= 11'd159; 10'd644: q <= 11'd153; 10'd645: q <= 11'd146; 10'd646: q <= 11'd140; 10'd647: q <= 11'd134;
      10'd648: q <= 11'd128; 10'd649: q <= 11'd123; 10'd650: q <= 11'd118; 10'd651: q <= 11'd113; 10'd652: q <= 11'd108; 10'd653: q <= 11'd103; 10'd654: q <= 11'd99; 10'd655: q <= 11'd95;
      10'd656: q <= 11'd91; 10'd657: q <= 11'd87; 10'd658: q <= 11'd83; 10'd659: q <= 11'd80; 10'd660: q <= 11'd76; 10'd661: q <= 11'd73; 10'd662: q <= 11'd70; 10'd663: q <= 11'd67;
      10'd664: q <= 11'd64; 10'd665: q <= 11'd61; 10'd666: q <= 11'd59; 10'd667: q <= 11'd56; 10'd668: q <= 11'd54; 10'd669: q <= 11'd52; 10'd670: q <= 11'd49; 10'd671: q <= 11'd47;
      10'd672: q <= 11'd45; 10'd673: q <= 11'd43; 10'd674: q <= 11'd41; 10'd675: q <= 11'd40; 10'd676: q <= 11'd38; 10'd677: q <= 11'd36; 10'd678: q <= 11'd35; 10'd679: q <= 11'd33;
      10'd680: q <= 11'd32; 10'd681: q <= 11'd31; 10'd682: q <= 11'd29; 10'd683: q <= 11'd28; 10'd684: q <= 11'd27; 10'd685: q <= 11'd26; 10'd686: q <= 11'd24; 10'd687: q <= 11'd23;
      10'd688: q <= 11'd22; 10'd689: q <= 11'd21; 10'd690: q <= 11'd21; 10'd691: q <= 11'd20; 10'd692: q <= 11'd19; 10'd693: q <= 11'd18; 10'd694: q <= 11'd17; 10'd695: q <= 11'd16;
      10'd696: q <= 11'd16; 10'd697: q <= 11'd15; 10'd698: q <= 11'd14; 10'd699: q <= 11'd14; 10'd700: q <= 11'd13; 10'd701: q <= 11'd13; 10'd702: q <= 11'd12; 10'd703: q <= 11'd11;
      10'd704: q <= 11'd11; 10'd705: q <= 11'd11; 10'd706: q <= 11'd10; 10'd707: q <= 11'd10; 10'd708: q <= 11'd9; 10'd709: q <= 11'd9; 10'd710: q <= 11'd8; 10'd711: q <= 11'd8;
      10'd712: q <= 11'd8; 10'd713: q <= 11'd7; 10'd714: q <= 11'd7; 10'd715: q <= 11'd7; 10'd716: q <= 11'd6; 10'd717: q <= 11'd6; 10'd718: q <= 11'd6; 10'd719: q <= 11'd6;
      10'd720: q <= 11'd5; 10'd721: q <= 11'd5; 10'd722: q <= 11'd5; 10'd723: q <= 11'd5; 10'd724: q <= 11'd4; 10'd725: q <= 11'd4; 10'd726: q <= 11'd4; 10'd727: q <= 11'd4;
      10'd728: q <= 11'd4; 10'd729: q <= 11'd3; 10'd730: q <= 11'd3; 10'd731: q <= 11'd3; 10'd732: q <= 11'd3; 10'd733: q <= 11'd3; 10'd734: q <= 11'd3; 10'd735: q <= 11'd3;
      10'd736: q <= 11'd2; 10'd737: q <= 11'd2; 10'd738: q <= 11'd2; 10'd739: q <= 11'd2; 10'd740: q <= 11'd2; 10'd741: q <= 11'd2; 10'd742: q <= 11'd2; 10'd743: q <= 11'd2;
      10'd744: q <= 11'd2; 10'd745: q <= 11'd1; 10'd746: q <= 11'd1; 10'd747: q <= 11'd1; 10'd748: q <= 11'd1; 10'd749: q <= 11'd1; 10'd750: q <= 11'd1; 10'd751: q <= 11'd1;
      10'd752: q <= 11'd1; 10'd753: q <= 11'd1; 10'd754: q <= 11'd1; 10'd755: q <= 11'd1; 10'd756: q <= 11'd1; 10'd757: q <= 11'd1; 10'd758: q <= 11'd1; 10'd759: q <= 11'd1;
      10'd760: q <= 11'd1; 10'd761: q <= 11'd0; 10'd762: q <= 11'd0; 10'd763: q <= 11'd0; 10'd764: q <= 11'd0; 10'd765: q <= 11'd0; 10'd766: q <= 11'd0; 10'd767: q <= 11'd0;
      10'd768: q <= 11'd128; 10'd769: q <= 11'd123; 10'd770: q <= 11'd118; 10'd771: q <= 11'd113; 10'd772: q <= 11'd108; 10'd773: q <= 11'd103; 10'd774: q <= 11'd99; 10'd775: q <= 11'd95;
      10'd776: q <= 11'd91; 10'd777: q <= 11'd87; 10'd778: q <= 11'd83; 10'd779: q <= 11'd80; 10'd780: q <= 11'd76; 10'd781: q <= 11'd73; 10'd782: q <= 11'd70; 10'd783: q <= 11'd67;
      10'd784: q <= 11'd64; 10'd785: q <= 11'd61; 10'd786: q <= 11'd59; 10'd787: q <= 11'd56; 10'd788: q <= 11'd54; 10'd789: q <= 11'd52; 10'd790: q <= 11'd49; 10'd791: q <= 11'd47;
      10'd792: q <= 11'd45; 10'd793: q <= 11'd43; 10'd794: q <= 11'd41; 10'd795: q <= 11'd40; 10'd796: q <= 11'd38; 10'd797: q <= 11'd36; 10'd798: q <= 11'd35; 10'd799: q <= 11'd33;
      10'd800: q <= 11'd32; 10'd801: q <= 11'd31; 10'd802: q <= 11'd29; 10'd803: q <= 11'd28; 10'd804: q <= 11'd27; 10'd805: q <= 11'd26; 10'd806: q <= 11'd24; 10'd807: q <= 11'd23;
      10'd808: q <= 11'd22; 10'd809: q <= 11'd21; 10'd810: q <= 11'd21; 10'd811: q <= 11'd20; 10'd812: q <= 11'd19; 10'd813: q <= 11'd18; 10'd814: q <= 11'd17; 10'd815: q <= 11'd16;
      10'd816: q <= 11'd16; 10'd817: q <= 11'd15; 10'd818: q <= 11'd14; 10'd819: q <= 11'd14; 10'd820: q <= 11'd13; 10'd821: q <= 11'd13; 10'd822: q <= 11'd12; 10'd823: q <= 11'd11;
      10'd824: q <= 11'd11; 10'd825: q <= 11'd11; 10'd826: q <= 11'd10; 10'd827: q <= 11'd10; 10'd828: q <= 11'd9; 10'd829: q <= 11'd9; 10'd830: q <= 11'd8; 10'd831: q <= 11'd8;
      10'd832: q <= 11'd8; 10'd833: q <= 11'd7; 10'd834: q <= 11'd7; 10'd835: q <= 11'd7; 10'd836: q <= 11'd6; 10'd837: q <= 11'd6; 10'd838: q <= 11'd6; 10'd839: q <= 11'd6;
      10'd840: q <= 11'd5; 10'd841: q <= 11'd5; 10'd842: q <= 11'd5; 10'd843: q <= 11'd5; 10'd844: q <= 11'd4; 10'd845: q <= 11'd4; 10'd846: q <= 11'd4; 10'd847: q <= 11'd4;
      10'd848: q <= 11'd4; 10'd849: q <= 11'd3; 10'd850: q <= 11'd3; 10'd851: q <= 11'd3; 10'd852: q <= 11'd3; 10'd853: q <= 11'd3; 10'd854: q <= 11'd3; 10'd855: q <= 11'd3;
      10'd856: q <= 11'd2; 10'd857: q <= 11'd2; 10'd858: q <= 11'd2; 10'd859: q <= 11'd2; 10'd860: q <= 11'd2; 10'd861: q <= 11'd2; 10'd862: q <= 11'd2; 10'd863: q <= 11'd2;
      10'd864: q <= 11'd2; 10'd865: q <= 11'd1; 10'd866: q <= 11'd1; 10'd867: q <= 11'd1; 10'd868: q <= 11'd1; 10'd869: q <= 11'd1; 10'd870: q <= 11'd1; 10'd871: q <= 11'd1;
      10'd872: q <= 11'd1; 10'd873: q <= 11'd1; 10'd874: q <= 11'd1; 10'd875: q <= 11'd1; 10'd876: q <= 11'd1; 10'd877: q <= 11'd1; 10'd878: q <= 11'd1; 10'd879: q <= 11'd1;
      10'd880: q <= 11'd1; 10'd881: q <= 11'd0; 10'd882: q <= 11'd0; 10'd883: q <= 11'd0; 10'd884: q <= 11'd0; 10'd885: q <= 11'd0; 10'd886: q <= 11'd0; 10'd887: q <= 11'd0;
      10'd888: q <= 11'd0; 10'd889: q <= 11'd0; 10'd890: q <= 11'd0; 10'd891: q <= 11'd0; 10'd892: q <= 11'd0; 10'd893: q <= 11'd0; 10'd894: q <= 11'd0; 10'd895: q <= 11'd0;
      10'd896: q <= 11'd0; 10'd897: q <= 11'd0; 10'd898: q <= 11'd0; 10'd899: q <= 11'd0; 10'd900: q <= 11'd0; 10'd901: q <= 11'd0; 10'd902: q <= 11'd0; 10'd903: q <= 11'd0;
      10'd904: q <= 11'd0; 10'd905: q <= 11'd0; 10'd906: q <= 11'd0; 10'd907: q <= 11'd0; 10'd908: q <= 11'd0; 10'd909: q <= 11'd0; 10'd910: q <= 11'd0; 10'd911: q <= 11'd0;
      10'd912: q <= 11'd0; 10'd913: q <= 11'd0; 10'd914: q <= 11'd0; 10'd915: q <= 11'd0; 10'd916: q <= 11'd0; 10'd917: q <= 11'd0; 10'd918: q <= 11'd0; 10'd919: q <= 11'd0;
      10'd920: q <= 11'd0; 10'd921: q <= 11'd0; 10'd922: q <= 11'd0; 10'd923: q <= 11'd0; 10'd924: q <= 11'd0; 10'd925: q <= 11'd0; 10'd926: q <= 11'd0; 10'd927: q <= 11'd0;
      10'd928: q <= 11'd0; 10'd929: q <= 11'd0; 10'd930: q <= 11'd0; 10'd931: q <= 11'd0; 10'd932: q <= 11'd0; 10'd933: q <= 11'd0; 10'd934: q <= 11'd0; 10'd935: q <= 11'd0;
      10'd936: q <= 11'd0; 10'd937: q <= 11'd0; 10'd938: q <= 11'd0; 10'd939: q <= 11'd0; 10'd940: q <= 11'd0; 10'd941: q <= 11'd0; 10'd942: q <= 11'd0; 10'd943: q <= 11'd0;
      10'd944: q <= 11'd0; 10'd945: q <= 11'd0; 10'd946: q <= 11'd0; 10'd947: q <= 11'd0; 10'd948: q <= 11'd0; 10'd949: q <= 11'd0; 10'd950: q <= 11'd0; 10'd951: q <= 11'd0;
      10'd952: q <= 11'd0; 10'd953: q <= 11'd0; 10'd954: q <= 11'd0; 10'd955: q <= 11'd0; 10'd956: q <= 11'd0; 10'd957: q <= 11'd0; 10'd958: q <= 11'd0; 10'd959: q <= 11'd0;
      10'd960: q <= 11'd0; 10'd961: q <= 11'd0; 10'd962: q <= 11'd0; 10'd963: q <= 11'd0; 10'd964: q <= 11'd0; 10'd965: q <= 11'd0; 10'd966: q <= 11'd0; 10'd967: q <= 11'd0;
      10'd968: q <= 11'd0; 10'd969: q <= 11'd0; 10'd970: q <= 11'd0; 10'd971: q <= 11'd0; 10'd972: q <= 11'd0; 10'd973: q <= 11'd0; 10'd974: q <= 11'd0; 10'd975: q <= 11'd0;
      10'd976: q <= 11'd0; 10'd977: q <= 11'd0; 10'd978: q <= 11'd0; 10'd979: q <= 11'd0; 10'd980: q <= 11'd0; 10'd981: q <= 11'd0; 10'd982: q <= 11'd0; 10'd983: q <= 11'd0;
      10'd984: q <= 11'd0; 10'd985: q <= 11'd0; 10'd986: q <= 11'd0; 10'd987: q <= 11'd0; 10'd988: q <= 11'd0; 10'd989: q <= 11'd0; 10'd990: q <= 11'd0; 10'd991: q <= 11'd0;
      10'd992: q <= 11'd0; 10'd993: q <= 11'd0; 10'd994: q <= 11'd0; 10'd995: q <= 11'd0; 10'd996: q <= 11'd0; 10'd997: q <= 11'd0; 10'd998: q <= 11'd0; 10'd999: q <= 11'd0;
      10'd1000: q <= 11'd0; 10'd1001: q <= 11'd0; 10'd1002: q <= 11'd0; 10'd1003: q <= 11'd0; 10'd1004: q <= 11'd0; 10'd1005: q <= 11'd0; 10'd1006: q <= 11'd0; 10'd1007: q <= 11'd0;
      10'd1008: q <= 11'd0; 10'd1009: q <= 11'd0; 10'd1010: q <= 11'd0; 10'd1011: q <= 11'd0; 10'd1012: q <= 11'd0; 10'd1013: q <= 11'd0; 10'd1014: q <= 11'd0; 10'd1015: q <= 11'd0;
      10'd1016: q <= 11'd0; 10'd1017: q <= 11'd0; 10'd1018: q <= 11'd0; 10'd1019: q <= 11'd0; 10'd1020: q <= 11'd0; 10'd1021: q <= 11'd0; 10'd1022: q <= 11'd0; 10'd1023: q <= 11'd0;
    endcase
  end
endmodule


// gew.cpp's vibrato scale, {depth, triangle} -> 256 * 2^(cents / 1200) less 244, and its tremolo
// scale, {depth, triangle} -> 256 * 10^(-dB / 20) (the 256 of triangle 0 is read as 0), made
// from third_party/sega-model1-mister/sim/sound/multipcm_ref.h (build/sim/mpcmref/gen_lfo.cpp).
module m1_mpcm_lfop (
    input  logic        clk,
    input  logic [10:0] a,
    output logic [4:0]  q
);
  always_ff @(posedge clk) begin
    case (a)
      11'd0: q <= 5'd12; 11'd1: q <= 5'd12; 11'd2: q <= 5'd12; 11'd3: q <= 5'd12; 11'd4: q <= 5'd12; 11'd5: q <= 5'd12; 11'd6: q <= 5'd12; 11'd7: q <= 5'd12;
      11'd8: q <= 5'd12; 11'd9: q <= 5'd12; 11'd10: q <= 5'd12; 11'd11: q <= 5'd12; 11'd12: q <= 5'd12; 11'd13: q <= 5'd12; 11'd14: q <= 5'd12; 11'd15: q <= 5'd12;
      11'd16: q <= 5'd12; 11'd17: q <= 5'd12; 11'd18: q <= 5'd12; 11'd19: q <= 5'd12; 11'd20: q <= 5'd12; 11'd21: q <= 5'd12; 11'd22: q <= 5'd12; 11'd23: q <= 5'd12;
      11'd24: q <= 5'd12; 11'd25: q <= 5'd12; 11'd26: q <= 5'd12; 11'd27: q <= 5'd12; 11'd28: q <= 5'd12; 11'd29: q <= 5'd12; 11'd30: q <= 5'd12; 11'd31: q <= 5'd12;
      11'd32: q <= 5'd12; 11'd33: q <= 5'd12; 11'd34: q <= 5'd12; 11'd35: q <= 5'd12; 11'd36: q <= 5'd12; 11'd37: q <= 5'd12; 11'd38: q <= 5'd12; 11'd39: q <= 5'd12;
      11'd40: q <= 5'd12; 11'd41: q <= 5'd12; 11'd42: q <= 5'd12; 11'd43: q <= 5'd12; 11'd44: q <= 5'd12; 11'd45: q <= 5'd12; 11'd46: q <= 5'd12; 11'd47: q <= 5'd12;
      11'd48: q <= 5'd12; 11'd49: q <= 5'd12; 11'd50: q <= 5'd12; 11'd51: q <= 5'd12; 11'd52: q <= 5'd12; 11'd53: q <= 5'd12; 11'd54: q <= 5'd12; 11'd55: q <= 5'd12;
      11'd56: q <= 5'd12; 11'd57: q <= 5'd12; 11'd58: q <= 5'd12; 11'd59: q <= 5'd12; 11'd60: q <= 5'd12; 11'd61: q <= 5'd12; 11'd62: q <= 5'd12; 11'd63: q <= 5'd12;
      11'd64: q <= 5'd12; 11'd65: q <= 5'd12; 11'd66: q <= 5'd12; 11'd67: q <= 5'd12; 11'd68: q <= 5'd12; 11'd69: q <= 5'd12; 11'd70: q <= 5'd12; 11'd71: q <= 5'd12;
      11'd72: q <= 5'd12; 11'd73: q <= 5'd12; 11'd74: q <= 5'd12; 11'd75: q <= 5'd12; 11'd76: q <= 5'd12; 11'd77: q <= 5'd12; 11'd78: q <= 5'd12; 11'd79: q <= 5'd12;
      11'd80: q <= 5'd12; 11'd81: q <= 5'd12; 11'd82: q <= 5'd12; 11'd83: q <= 5'd12; 11'd84: q <= 5'd12; 11'd85: q <= 5'd12; 11'd86: q <= 5'd12; 11'd87: q <= 5'd12;
      11'd88: q <= 5'd12; 11'd89: q <= 5'd12; 11'd90: q <= 5'd12; 11'd91: q <= 5'd12; 11'd92: q <= 5'd12; 11'd93: q <= 5'd12; 11'd94: q <= 5'd12; 11'd95: q <= 5'd12;
      11'd96: q <= 5'd12; 11'd97: q <= 5'd12; 11'd98: q <= 5'd12; 11'd99: q <= 5'd12; 11'd100: q <= 5'd12; 11'd101: q <= 5'd12; 11'd102: q <= 5'd12; 11'd103: q <= 5'd12;
      11'd104: q <= 5'd12; 11'd105: q <= 5'd12; 11'd106: q <= 5'd12; 11'd107: q <= 5'd12; 11'd108: q <= 5'd12; 11'd109: q <= 5'd12; 11'd110: q <= 5'd12; 11'd111: q <= 5'd12;
      11'd112: q <= 5'd12; 11'd113: q <= 5'd12; 11'd114: q <= 5'd12; 11'd115: q <= 5'd12; 11'd116: q <= 5'd12; 11'd117: q <= 5'd12; 11'd118: q <= 5'd12; 11'd119: q <= 5'd12;
      11'd120: q <= 5'd12; 11'd121: q <= 5'd12; 11'd122: q <= 5'd12; 11'd123: q <= 5'd12; 11'd124: q <= 5'd12; 11'd125: q <= 5'd12; 11'd126: q <= 5'd12; 11'd127: q <= 5'd12;
      11'd128: q <= 5'd12; 11'd129: q <= 5'd12; 11'd130: q <= 5'd12; 11'd131: q <= 5'd12; 11'd132: q <= 5'd12; 11'd133: q <= 5'd12; 11'd134: q <= 5'd12; 11'd135: q <= 5'd12;
      11'd136: q <= 5'd12; 11'd137: q <= 5'd12; 11'd138: q <= 5'd12; 11'd139: q <= 5'd12; 11'd140: q <= 5'd12; 11'd141: q <= 5'd12; 11'd142: q <= 5'd12; 11'd143: q <= 5'd12;
      11'd144: q <= 5'd12; 11'd145: q <= 5'd12; 11'd146: q <= 5'd12; 11'd147: q <= 5'd12; 11'd148: q <= 5'd12; 11'd149: q <= 5'd12; 11'd150: q <= 5'd12; 11'd151: q <= 5'd12;
      11'd152: q <= 5'd12; 11'd153: q <= 5'd12; 11'd154: q <= 5'd12; 11'd155: q <= 5'd12; 11'd156: q <= 5'd12; 11'd157: q <= 5'd12; 11'd158: q <= 5'd12; 11'd159: q <= 5'd12;
      11'd160: q <= 5'd12; 11'd161: q <= 5'd12; 11'd162: q <= 5'd12; 11'd163: q <= 5'd12; 11'd164: q <= 5'd12; 11'd165: q <= 5'd12; 11'd166: q <= 5'd12; 11'd167: q <= 5'd12;
      11'd168: q <= 5'd12; 11'd169: q <= 5'd12; 11'd170: q <= 5'd12; 11'd171: q <= 5'd12; 11'd172: q <= 5'd12; 11'd173: q <= 5'd12; 11'd174: q <= 5'd12; 11'd175: q <= 5'd12;
      11'd176: q <= 5'd12; 11'd177: q <= 5'd12; 11'd178: q <= 5'd12; 11'd179: q <= 5'd12; 11'd180: q <= 5'd12; 11'd181: q <= 5'd12; 11'd182: q <= 5'd12; 11'd183: q <= 5'd12;
      11'd184: q <= 5'd12; 11'd185: q <= 5'd12; 11'd186: q <= 5'd12; 11'd187: q <= 5'd12; 11'd188: q <= 5'd12; 11'd189: q <= 5'd12; 11'd190: q <= 5'd12; 11'd191: q <= 5'd12;
      11'd192: q <= 5'd12; 11'd193: q <= 5'd12; 11'd194: q <= 5'd12; 11'd195: q <= 5'd12; 11'd196: q <= 5'd12; 11'd197: q <= 5'd12; 11'd198: q <= 5'd12; 11'd199: q <= 5'd12;
      11'd200: q <= 5'd12; 11'd201: q <= 5'd12; 11'd202: q <= 5'd12; 11'd203: q <= 5'd12; 11'd204: q <= 5'd12; 11'd205: q <= 5'd12; 11'd206: q <= 5'd12; 11'd207: q <= 5'd12;
      11'd208: q <= 5'd12; 11'd209: q <= 5'd12; 11'd210: q <= 5'd12; 11'd211: q <= 5'd12; 11'd212: q <= 5'd12; 11'd213: q <= 5'd12; 11'd214: q <= 5'd12; 11'd215: q <= 5'd12;
      11'd216: q <= 5'd12; 11'd217: q <= 5'd12; 11'd218: q <= 5'd12; 11'd219: q <= 5'd12; 11'd220: q <= 5'd12; 11'd221: q <= 5'd12; 11'd222: q <= 5'd12; 11'd223: q <= 5'd12;
      11'd224: q <= 5'd12; 11'd225: q <= 5'd12; 11'd226: q <= 5'd12; 11'd227: q <= 5'd12; 11'd228: q <= 5'd12; 11'd229: q <= 5'd12; 11'd230: q <= 5'd12; 11'd231: q <= 5'd12;
      11'd232: q <= 5'd12; 11'd233: q <= 5'd12; 11'd234: q <= 5'd12; 11'd235: q <= 5'd12; 11'd236: q <= 5'd12; 11'd237: q <= 5'd12; 11'd238: q <= 5'd12; 11'd239: q <= 5'd12;
      11'd240: q <= 5'd12; 11'd241: q <= 5'd12; 11'd242: q <= 5'd12; 11'd243: q <= 5'd12; 11'd244: q <= 5'd12; 11'd245: q <= 5'd12; 11'd246: q <= 5'd12; 11'd247: q <= 5'd12;
      11'd248: q <= 5'd12; 11'd249: q <= 5'd12; 11'd250: q <= 5'd12; 11'd251: q <= 5'd12; 11'd252: q <= 5'd12; 11'd253: q <= 5'd12; 11'd254: q <= 5'd12; 11'd255: q <= 5'd12;
      11'd256: q <= 5'd11; 11'd257: q <= 5'd11; 11'd258: q <= 5'd11; 11'd259: q <= 5'd11; 11'd260: q <= 5'd11; 11'd261: q <= 5'd11; 11'd262: q <= 5'd11; 11'd263: q <= 5'd11;
      11'd264: q <= 5'd11; 11'd265: q <= 5'd11; 11'd266: q <= 5'd11; 11'd267: q <= 5'd11; 11'd268: q <= 5'd11; 11'd269: q <= 5'd11; 11'd270: q <= 5'd11; 11'd271: q <= 5'd11;
      11'd272: q <= 5'd11; 11'd273: q <= 5'd11; 11'd274: q <= 5'd11; 11'd275: q <= 5'd11; 11'd276: q <= 5'd11; 11'd277: q <= 5'd11; 11'd278: q <= 5'd11; 11'd279: q <= 5'd11;
      11'd280: q <= 5'd11; 11'd281: q <= 5'd11; 11'd282: q <= 5'd11; 11'd283: q <= 5'd11; 11'd284: q <= 5'd11; 11'd285: q <= 5'd11; 11'd286: q <= 5'd11; 11'd287: q <= 5'd11;
      11'd288: q <= 5'd11; 11'd289: q <= 5'd11; 11'd290: q <= 5'd11; 11'd291: q <= 5'd11; 11'd292: q <= 5'd11; 11'd293: q <= 5'd11; 11'd294: q <= 5'd11; 11'd295: q <= 5'd11;
      11'd296: q <= 5'd11; 11'd297: q <= 5'd11; 11'd298: q <= 5'd11; 11'd299: q <= 5'd11; 11'd300: q <= 5'd11; 11'd301: q <= 5'd11; 11'd302: q <= 5'd11; 11'd303: q <= 5'd11;
      11'd304: q <= 5'd11; 11'd305: q <= 5'd11; 11'd306: q <= 5'd11; 11'd307: q <= 5'd11; 11'd308: q <= 5'd11; 11'd309: q <= 5'd11; 11'd310: q <= 5'd11; 11'd311: q <= 5'd11;
      11'd312: q <= 5'd11; 11'd313: q <= 5'd11; 11'd314: q <= 5'd11; 11'd315: q <= 5'd11; 11'd316: q <= 5'd11; 11'd317: q <= 5'd11; 11'd318: q <= 5'd11; 11'd319: q <= 5'd11;
      11'd320: q <= 5'd11; 11'd321: q <= 5'd11; 11'd322: q <= 5'd11; 11'd323: q <= 5'd11; 11'd324: q <= 5'd11; 11'd325: q <= 5'd11; 11'd326: q <= 5'd11; 11'd327: q <= 5'd11;
      11'd328: q <= 5'd11; 11'd329: q <= 5'd11; 11'd330: q <= 5'd11; 11'd331: q <= 5'd11; 11'd332: q <= 5'd11; 11'd333: q <= 5'd11; 11'd334: q <= 5'd11; 11'd335: q <= 5'd11;
      11'd336: q <= 5'd11; 11'd337: q <= 5'd11; 11'd338: q <= 5'd11; 11'd339: q <= 5'd11; 11'd340: q <= 5'd11; 11'd341: q <= 5'd11; 11'd342: q <= 5'd11; 11'd343: q <= 5'd11;
      11'd344: q <= 5'd11; 11'd345: q <= 5'd11; 11'd346: q <= 5'd11; 11'd347: q <= 5'd11; 11'd348: q <= 5'd11; 11'd349: q <= 5'd11; 11'd350: q <= 5'd11; 11'd351: q <= 5'd11;
      11'd352: q <= 5'd11; 11'd353: q <= 5'd11; 11'd354: q <= 5'd11; 11'd355: q <= 5'd11; 11'd356: q <= 5'd11; 11'd357: q <= 5'd11; 11'd358: q <= 5'd11; 11'd359: q <= 5'd11;
      11'd360: q <= 5'd11; 11'd361: q <= 5'd11; 11'd362: q <= 5'd11; 11'd363: q <= 5'd11; 11'd364: q <= 5'd11; 11'd365: q <= 5'd11; 11'd366: q <= 5'd11; 11'd367: q <= 5'd11;
      11'd368: q <= 5'd11; 11'd369: q <= 5'd11; 11'd370: q <= 5'd11; 11'd371: q <= 5'd11; 11'd372: q <= 5'd11; 11'd373: q <= 5'd11; 11'd374: q <= 5'd11; 11'd375: q <= 5'd11;
      11'd376: q <= 5'd11; 11'd377: q <= 5'd11; 11'd378: q <= 5'd11; 11'd379: q <= 5'd11; 11'd380: q <= 5'd11; 11'd381: q <= 5'd11; 11'd382: q <= 5'd11; 11'd383: q <= 5'd11;
      11'd384: q <= 5'd12; 11'd385: q <= 5'd12; 11'd386: q <= 5'd12; 11'd387: q <= 5'd12; 11'd388: q <= 5'd12; 11'd389: q <= 5'd12; 11'd390: q <= 5'd12; 11'd391: q <= 5'd12;
      11'd392: q <= 5'd12; 11'd393: q <= 5'd12; 11'd394: q <= 5'd12; 11'd395: q <= 5'd12; 11'd396: q <= 5'd12; 11'd397: q <= 5'd12; 11'd398: q <= 5'd12; 11'd399: q <= 5'd12;
      11'd400: q <= 5'd12; 11'd401: q <= 5'd12; 11'd402: q <= 5'd12; 11'd403: q <= 5'd12; 11'd404: q <= 5'd12; 11'd405: q <= 5'd12; 11'd406: q <= 5'd12; 11'd407: q <= 5'd12;
      11'd408: q <= 5'd12; 11'd409: q <= 5'd12; 11'd410: q <= 5'd12; 11'd411: q <= 5'd12; 11'd412: q <= 5'd12; 11'd413: q <= 5'd12; 11'd414: q <= 5'd12; 11'd415: q <= 5'd12;
      11'd416: q <= 5'd12; 11'd417: q <= 5'd12; 11'd418: q <= 5'd12; 11'd419: q <= 5'd12; 11'd420: q <= 5'd12; 11'd421: q <= 5'd12; 11'd422: q <= 5'd12; 11'd423: q <= 5'd12;
      11'd424: q <= 5'd12; 11'd425: q <= 5'd12; 11'd426: q <= 5'd12; 11'd427: q <= 5'd12; 11'd428: q <= 5'd12; 11'd429: q <= 5'd12; 11'd430: q <= 5'd12; 11'd431: q <= 5'd12;
      11'd432: q <= 5'd12; 11'd433: q <= 5'd12; 11'd434: q <= 5'd12; 11'd435: q <= 5'd12; 11'd436: q <= 5'd12; 11'd437: q <= 5'd12; 11'd438: q <= 5'd12; 11'd439: q <= 5'd12;
      11'd440: q <= 5'd12; 11'd441: q <= 5'd12; 11'd442: q <= 5'd12; 11'd443: q <= 5'd12; 11'd444: q <= 5'd12; 11'd445: q <= 5'd12; 11'd446: q <= 5'd12; 11'd447: q <= 5'd12;
      11'd448: q <= 5'd12; 11'd449: q <= 5'd12; 11'd450: q <= 5'd12; 11'd451: q <= 5'd12; 11'd452: q <= 5'd12; 11'd453: q <= 5'd12; 11'd454: q <= 5'd12; 11'd455: q <= 5'd12;
      11'd456: q <= 5'd12; 11'd457: q <= 5'd12; 11'd458: q <= 5'd12; 11'd459: q <= 5'd12; 11'd460: q <= 5'd12; 11'd461: q <= 5'd12; 11'd462: q <= 5'd12; 11'd463: q <= 5'd12;
      11'd464: q <= 5'd12; 11'd465: q <= 5'd12; 11'd466: q <= 5'd12; 11'd467: q <= 5'd12; 11'd468: q <= 5'd12; 11'd469: q <= 5'd12; 11'd470: q <= 5'd12; 11'd471: q <= 5'd12;
      11'd472: q <= 5'd12; 11'd473: q <= 5'd12; 11'd474: q <= 5'd12; 11'd475: q <= 5'd12; 11'd476: q <= 5'd12; 11'd477: q <= 5'd12; 11'd478: q <= 5'd12; 11'd479: q <= 5'd12;
      11'd480: q <= 5'd12; 11'd481: q <= 5'd12; 11'd482: q <= 5'd12; 11'd483: q <= 5'd12; 11'd484: q <= 5'd12; 11'd485: q <= 5'd12; 11'd486: q <= 5'd12; 11'd487: q <= 5'd12;
      11'd488: q <= 5'd12; 11'd489: q <= 5'd12; 11'd490: q <= 5'd12; 11'd491: q <= 5'd12; 11'd492: q <= 5'd12; 11'd493: q <= 5'd12; 11'd494: q <= 5'd12; 11'd495: q <= 5'd12;
      11'd496: q <= 5'd12; 11'd497: q <= 5'd12; 11'd498: q <= 5'd12; 11'd499: q <= 5'd12; 11'd500: q <= 5'd12; 11'd501: q <= 5'd12; 11'd502: q <= 5'd12; 11'd503: q <= 5'd12;
      11'd504: q <= 5'd12; 11'd505: q <= 5'd12; 11'd506: q <= 5'd12; 11'd507: q <= 5'd12; 11'd508: q <= 5'd12; 11'd509: q <= 5'd12; 11'd510: q <= 5'd12; 11'd511: q <= 5'd12;
      11'd512: q <= 5'd11; 11'd513: q <= 5'd11; 11'd514: q <= 5'd11; 11'd515: q <= 5'd11; 11'd516: q <= 5'd11; 11'd517: q <= 5'd11; 11'd518: q <= 5'd11; 11'd519: q <= 5'd11;
      11'd520: q <= 5'd11; 11'd521: q <= 5'd11; 11'd522: q <= 5'd11; 11'd523: q <= 5'd11; 11'd524: q <= 5'd11; 11'd525: q <= 5'd11; 11'd526: q <= 5'd11; 11'd527: q <= 5'd11;
      11'd528: q <= 5'd11; 11'd529: q <= 5'd11; 11'd530: q <= 5'd11; 11'd531: q <= 5'd11; 11'd532: q <= 5'd11; 11'd533: q <= 5'd11; 11'd534: q <= 5'd11; 11'd535: q <= 5'd11;
      11'd536: q <= 5'd11; 11'd537: q <= 5'd11; 11'd538: q <= 5'd11; 11'd539: q <= 5'd11; 11'd540: q <= 5'd11; 11'd541: q <= 5'd11; 11'd542: q <= 5'd11; 11'd543: q <= 5'd11;
      11'd544: q <= 5'd11; 11'd545: q <= 5'd11; 11'd546: q <= 5'd11; 11'd547: q <= 5'd11; 11'd548: q <= 5'd11; 11'd549: q <= 5'd11; 11'd550: q <= 5'd11; 11'd551: q <= 5'd11;
      11'd552: q <= 5'd11; 11'd553: q <= 5'd11; 11'd554: q <= 5'd11; 11'd555: q <= 5'd11; 11'd556: q <= 5'd11; 11'd557: q <= 5'd11; 11'd558: q <= 5'd11; 11'd559: q <= 5'd11;
      11'd560: q <= 5'd11; 11'd561: q <= 5'd11; 11'd562: q <= 5'd11; 11'd563: q <= 5'd11; 11'd564: q <= 5'd11; 11'd565: q <= 5'd11; 11'd566: q <= 5'd11; 11'd567: q <= 5'd11;
      11'd568: q <= 5'd11; 11'd569: q <= 5'd11; 11'd570: q <= 5'd11; 11'd571: q <= 5'd11; 11'd572: q <= 5'd11; 11'd573: q <= 5'd11; 11'd574: q <= 5'd11; 11'd575: q <= 5'd11;
      11'd576: q <= 5'd11; 11'd577: q <= 5'd11; 11'd578: q <= 5'd11; 11'd579: q <= 5'd11; 11'd580: q <= 5'd11; 11'd581: q <= 5'd11; 11'd582: q <= 5'd11; 11'd583: q <= 5'd11;
      11'd584: q <= 5'd11; 11'd585: q <= 5'd11; 11'd586: q <= 5'd11; 11'd587: q <= 5'd11; 11'd588: q <= 5'd11; 11'd589: q <= 5'd11; 11'd590: q <= 5'd11; 11'd591: q <= 5'd11;
      11'd592: q <= 5'd11; 11'd593: q <= 5'd11; 11'd594: q <= 5'd11; 11'd595: q <= 5'd11; 11'd596: q <= 5'd11; 11'd597: q <= 5'd11; 11'd598: q <= 5'd11; 11'd599: q <= 5'd11;
      11'd600: q <= 5'd11; 11'd601: q <= 5'd11; 11'd602: q <= 5'd11; 11'd603: q <= 5'd11; 11'd604: q <= 5'd11; 11'd605: q <= 5'd11; 11'd606: q <= 5'd11; 11'd607: q <= 5'd11;
      11'd608: q <= 5'd11; 11'd609: q <= 5'd11; 11'd610: q <= 5'd11; 11'd611: q <= 5'd11; 11'd612: q <= 5'd11; 11'd613: q <= 5'd11; 11'd614: q <= 5'd11; 11'd615: q <= 5'd11;
      11'd616: q <= 5'd11; 11'd617: q <= 5'd11; 11'd618: q <= 5'd11; 11'd619: q <= 5'd11; 11'd620: q <= 5'd11; 11'd621: q <= 5'd11; 11'd622: q <= 5'd11; 11'd623: q <= 5'd11;
      11'd624: q <= 5'd11; 11'd625: q <= 5'd11; 11'd626: q <= 5'd11; 11'd627: q <= 5'd11; 11'd628: q <= 5'd11; 11'd629: q <= 5'd11; 11'd630: q <= 5'd11; 11'd631: q <= 5'd11;
      11'd632: q <= 5'd11; 11'd633: q <= 5'd11; 11'd634: q <= 5'd11; 11'd635: q <= 5'd11; 11'd636: q <= 5'd11; 11'd637: q <= 5'd11; 11'd638: q <= 5'd11; 11'd639: q <= 5'd11;
      11'd640: q <= 5'd12; 11'd641: q <= 5'd12; 11'd642: q <= 5'd12; 11'd643: q <= 5'd12; 11'd644: q <= 5'd12; 11'd645: q <= 5'd12; 11'd646: q <= 5'd12; 11'd647: q <= 5'd12;
      11'd648: q <= 5'd12; 11'd649: q <= 5'd12; 11'd650: q <= 5'd12; 11'd651: q <= 5'd12; 11'd652: q <= 5'd12; 11'd653: q <= 5'd12; 11'd654: q <= 5'd12; 11'd655: q <= 5'd12;
      11'd656: q <= 5'd12; 11'd657: q <= 5'd12; 11'd658: q <= 5'd12; 11'd659: q <= 5'd12; 11'd660: q <= 5'd12; 11'd661: q <= 5'd12; 11'd662: q <= 5'd12; 11'd663: q <= 5'd12;
      11'd664: q <= 5'd12; 11'd665: q <= 5'd12; 11'd666: q <= 5'd12; 11'd667: q <= 5'd12; 11'd668: q <= 5'd12; 11'd669: q <= 5'd12; 11'd670: q <= 5'd12; 11'd671: q <= 5'd12;
      11'd672: q <= 5'd12; 11'd673: q <= 5'd12; 11'd674: q <= 5'd12; 11'd675: q <= 5'd12; 11'd676: q <= 5'd12; 11'd677: q <= 5'd12; 11'd678: q <= 5'd12; 11'd679: q <= 5'd12;
      11'd680: q <= 5'd12; 11'd681: q <= 5'd12; 11'd682: q <= 5'd12; 11'd683: q <= 5'd12; 11'd684: q <= 5'd12; 11'd685: q <= 5'd12; 11'd686: q <= 5'd12; 11'd687: q <= 5'd12;
      11'd688: q <= 5'd12; 11'd689: q <= 5'd12; 11'd690: q <= 5'd12; 11'd691: q <= 5'd12; 11'd692: q <= 5'd12; 11'd693: q <= 5'd12; 11'd694: q <= 5'd12; 11'd695: q <= 5'd12;
      11'd696: q <= 5'd12; 11'd697: q <= 5'd12; 11'd698: q <= 5'd12; 11'd699: q <= 5'd12; 11'd700: q <= 5'd12; 11'd701: q <= 5'd12; 11'd702: q <= 5'd12; 11'd703: q <= 5'd12;
      11'd704: q <= 5'd12; 11'd705: q <= 5'd12; 11'd706: q <= 5'd12; 11'd707: q <= 5'd12; 11'd708: q <= 5'd12; 11'd709: q <= 5'd12; 11'd710: q <= 5'd12; 11'd711: q <= 5'd12;
      11'd712: q <= 5'd12; 11'd713: q <= 5'd12; 11'd714: q <= 5'd12; 11'd715: q <= 5'd12; 11'd716: q <= 5'd12; 11'd717: q <= 5'd12; 11'd718: q <= 5'd12; 11'd719: q <= 5'd12;
      11'd720: q <= 5'd12; 11'd721: q <= 5'd12; 11'd722: q <= 5'd12; 11'd723: q <= 5'd12; 11'd724: q <= 5'd12; 11'd725: q <= 5'd12; 11'd726: q <= 5'd12; 11'd727: q <= 5'd12;
      11'd728: q <= 5'd12; 11'd729: q <= 5'd12; 11'd730: q <= 5'd12; 11'd731: q <= 5'd12; 11'd732: q <= 5'd12; 11'd733: q <= 5'd12; 11'd734: q <= 5'd12; 11'd735: q <= 5'd12;
      11'd736: q <= 5'd12; 11'd737: q <= 5'd12; 11'd738: q <= 5'd12; 11'd739: q <= 5'd12; 11'd740: q <= 5'd12; 11'd741: q <= 5'd12; 11'd742: q <= 5'd12; 11'd743: q <= 5'd12;
      11'd744: q <= 5'd12; 11'd745: q <= 5'd12; 11'd746: q <= 5'd12; 11'd747: q <= 5'd12; 11'd748: q <= 5'd12; 11'd749: q <= 5'd12; 11'd750: q <= 5'd12; 11'd751: q <= 5'd12;
      11'd752: q <= 5'd12; 11'd753: q <= 5'd12; 11'd754: q <= 5'd12; 11'd755: q <= 5'd12; 11'd756: q <= 5'd12; 11'd757: q <= 5'd12; 11'd758: q <= 5'd12; 11'd759: q <= 5'd12;
      11'd760: q <= 5'd12; 11'd761: q <= 5'd12; 11'd762: q <= 5'd12; 11'd763: q <= 5'd12; 11'd764: q <= 5'd12; 11'd765: q <= 5'd12; 11'd766: q <= 5'd12; 11'd767: q <= 5'd12;
      11'd768: q <= 5'd11; 11'd769: q <= 5'd11; 11'd770: q <= 5'd11; 11'd771: q <= 5'd11; 11'd772: q <= 5'd11; 11'd773: q <= 5'd11; 11'd774: q <= 5'd11; 11'd775: q <= 5'd11;
      11'd776: q <= 5'd11; 11'd777: q <= 5'd11; 11'd778: q <= 5'd11; 11'd779: q <= 5'd11; 11'd780: q <= 5'd11; 11'd781: q <= 5'd11; 11'd782: q <= 5'd11; 11'd783: q <= 5'd11;
      11'd784: q <= 5'd11; 11'd785: q <= 5'd11; 11'd786: q <= 5'd11; 11'd787: q <= 5'd11; 11'd788: q <= 5'd11; 11'd789: q <= 5'd11; 11'd790: q <= 5'd11; 11'd791: q <= 5'd11;
      11'd792: q <= 5'd11; 11'd793: q <= 5'd11; 11'd794: q <= 5'd11; 11'd795: q <= 5'd11; 11'd796: q <= 5'd11; 11'd797: q <= 5'd11; 11'd798: q <= 5'd11; 11'd799: q <= 5'd11;
      11'd800: q <= 5'd11; 11'd801: q <= 5'd11; 11'd802: q <= 5'd11; 11'd803: q <= 5'd11; 11'd804: q <= 5'd11; 11'd805: q <= 5'd11; 11'd806: q <= 5'd11; 11'd807: q <= 5'd11;
      11'd808: q <= 5'd11; 11'd809: q <= 5'd11; 11'd810: q <= 5'd11; 11'd811: q <= 5'd11; 11'd812: q <= 5'd11; 11'd813: q <= 5'd11; 11'd814: q <= 5'd11; 11'd815: q <= 5'd11;
      11'd816: q <= 5'd11; 11'd817: q <= 5'd11; 11'd818: q <= 5'd11; 11'd819: q <= 5'd11; 11'd820: q <= 5'd11; 11'd821: q <= 5'd11; 11'd822: q <= 5'd11; 11'd823: q <= 5'd11;
      11'd824: q <= 5'd11; 11'd825: q <= 5'd11; 11'd826: q <= 5'd11; 11'd827: q <= 5'd11; 11'd828: q <= 5'd11; 11'd829: q <= 5'd11; 11'd830: q <= 5'd11; 11'd831: q <= 5'd11;
      11'd832: q <= 5'd11; 11'd833: q <= 5'd11; 11'd834: q <= 5'd11; 11'd835: q <= 5'd11; 11'd836: q <= 5'd11; 11'd837: q <= 5'd11; 11'd838: q <= 5'd11; 11'd839: q <= 5'd11;
      11'd840: q <= 5'd11; 11'd841: q <= 5'd11; 11'd842: q <= 5'd11; 11'd843: q <= 5'd11; 11'd844: q <= 5'd11; 11'd845: q <= 5'd11; 11'd846: q <= 5'd11; 11'd847: q <= 5'd11;
      11'd848: q <= 5'd11; 11'd849: q <= 5'd11; 11'd850: q <= 5'd11; 11'd851: q <= 5'd11; 11'd852: q <= 5'd11; 11'd853: q <= 5'd11; 11'd854: q <= 5'd11; 11'd855: q <= 5'd11;
      11'd856: q <= 5'd11; 11'd857: q <= 5'd11; 11'd858: q <= 5'd11; 11'd859: q <= 5'd11; 11'd860: q <= 5'd11; 11'd861: q <= 5'd11; 11'd862: q <= 5'd11; 11'd863: q <= 5'd11;
      11'd864: q <= 5'd11; 11'd865: q <= 5'd11; 11'd866: q <= 5'd11; 11'd867: q <= 5'd11; 11'd868: q <= 5'd11; 11'd869: q <= 5'd11; 11'd870: q <= 5'd11; 11'd871: q <= 5'd11;
      11'd872: q <= 5'd11; 11'd873: q <= 5'd11; 11'd874: q <= 5'd11; 11'd875: q <= 5'd11; 11'd876: q <= 5'd11; 11'd877: q <= 5'd11; 11'd878: q <= 5'd11; 11'd879: q <= 5'd11;
      11'd880: q <= 5'd11; 11'd881: q <= 5'd11; 11'd882: q <= 5'd11; 11'd883: q <= 5'd11; 11'd884: q <= 5'd11; 11'd885: q <= 5'd11; 11'd886: q <= 5'd11; 11'd887: q <= 5'd11;
      11'd888: q <= 5'd11; 11'd889: q <= 5'd11; 11'd890: q <= 5'd11; 11'd891: q <= 5'd11; 11'd892: q <= 5'd11; 11'd893: q <= 5'd11; 11'd894: q <= 5'd11; 11'd895: q <= 5'd11;
      11'd896: q <= 5'd12; 11'd897: q <= 5'd12; 11'd898: q <= 5'd12; 11'd899: q <= 5'd12; 11'd900: q <= 5'd12; 11'd901: q <= 5'd12; 11'd902: q <= 5'd12; 11'd903: q <= 5'd12;
      11'd904: q <= 5'd12; 11'd905: q <= 5'd12; 11'd906: q <= 5'd12; 11'd907: q <= 5'd12; 11'd908: q <= 5'd12; 11'd909: q <= 5'd12; 11'd910: q <= 5'd12; 11'd911: q <= 5'd12;
      11'd912: q <= 5'd12; 11'd913: q <= 5'd12; 11'd914: q <= 5'd12; 11'd915: q <= 5'd12; 11'd916: q <= 5'd12; 11'd917: q <= 5'd12; 11'd918: q <= 5'd12; 11'd919: q <= 5'd12;
      11'd920: q <= 5'd12; 11'd921: q <= 5'd12; 11'd922: q <= 5'd12; 11'd923: q <= 5'd12; 11'd924: q <= 5'd12; 11'd925: q <= 5'd12; 11'd926: q <= 5'd12; 11'd927: q <= 5'd12;
      11'd928: q <= 5'd12; 11'd929: q <= 5'd12; 11'd930: q <= 5'd12; 11'd931: q <= 5'd12; 11'd932: q <= 5'd12; 11'd933: q <= 5'd12; 11'd934: q <= 5'd12; 11'd935: q <= 5'd12;
      11'd936: q <= 5'd12; 11'd937: q <= 5'd12; 11'd938: q <= 5'd12; 11'd939: q <= 5'd12; 11'd940: q <= 5'd12; 11'd941: q <= 5'd12; 11'd942: q <= 5'd12; 11'd943: q <= 5'd12;
      11'd944: q <= 5'd12; 11'd945: q <= 5'd12; 11'd946: q <= 5'd12; 11'd947: q <= 5'd12; 11'd948: q <= 5'd12; 11'd949: q <= 5'd12; 11'd950: q <= 5'd12; 11'd951: q <= 5'd12;
      11'd952: q <= 5'd12; 11'd953: q <= 5'd12; 11'd954: q <= 5'd12; 11'd955: q <= 5'd12; 11'd956: q <= 5'd12; 11'd957: q <= 5'd12; 11'd958: q <= 5'd12; 11'd959: q <= 5'd12;
      11'd960: q <= 5'd12; 11'd961: q <= 5'd12; 11'd962: q <= 5'd12; 11'd963: q <= 5'd12; 11'd964: q <= 5'd12; 11'd965: q <= 5'd12; 11'd966: q <= 5'd12; 11'd967: q <= 5'd12;
      11'd968: q <= 5'd12; 11'd969: q <= 5'd12; 11'd970: q <= 5'd12; 11'd971: q <= 5'd12; 11'd972: q <= 5'd12; 11'd973: q <= 5'd12; 11'd974: q <= 5'd12; 11'd975: q <= 5'd12;
      11'd976: q <= 5'd12; 11'd977: q <= 5'd12; 11'd978: q <= 5'd12; 11'd979: q <= 5'd12; 11'd980: q <= 5'd12; 11'd981: q <= 5'd12; 11'd982: q <= 5'd12; 11'd983: q <= 5'd12;
      11'd984: q <= 5'd12; 11'd985: q <= 5'd12; 11'd986: q <= 5'd12; 11'd987: q <= 5'd12; 11'd988: q <= 5'd12; 11'd989: q <= 5'd12; 11'd990: q <= 5'd12; 11'd991: q <= 5'd12;
      11'd992: q <= 5'd12; 11'd993: q <= 5'd12; 11'd994: q <= 5'd12; 11'd995: q <= 5'd12; 11'd996: q <= 5'd12; 11'd997: q <= 5'd12; 11'd998: q <= 5'd12; 11'd999: q <= 5'd12;
      11'd1000: q <= 5'd12; 11'd1001: q <= 5'd12; 11'd1002: q <= 5'd12; 11'd1003: q <= 5'd12; 11'd1004: q <= 5'd12; 11'd1005: q <= 5'd12; 11'd1006: q <= 5'd12; 11'd1007: q <= 5'd12;
      11'd1008: q <= 5'd12; 11'd1009: q <= 5'd12; 11'd1010: q <= 5'd12; 11'd1011: q <= 5'd12; 11'd1012: q <= 5'd12; 11'd1013: q <= 5'd12; 11'd1014: q <= 5'd12; 11'd1015: q <= 5'd12;
      11'd1016: q <= 5'd12; 11'd1017: q <= 5'd12; 11'd1018: q <= 5'd12; 11'd1019: q <= 5'd12; 11'd1020: q <= 5'd12; 11'd1021: q <= 5'd12; 11'd1022: q <= 5'd12; 11'd1023: q <= 5'd12;
      11'd1024: q <= 5'd10; 11'd1025: q <= 5'd10; 11'd1026: q <= 5'd10; 11'd1027: q <= 5'd10; 11'd1028: q <= 5'd10; 11'd1029: q <= 5'd10; 11'd1030: q <= 5'd10; 11'd1031: q <= 5'd10;
      11'd1032: q <= 5'd10; 11'd1033: q <= 5'd10; 11'd1034: q <= 5'd10; 11'd1035: q <= 5'd10; 11'd1036: q <= 5'd10; 11'd1037: q <= 5'd10; 11'd1038: q <= 5'd10; 11'd1039: q <= 5'd10;
      11'd1040: q <= 5'd10; 11'd1041: q <= 5'd10; 11'd1042: q <= 5'd10; 11'd1043: q <= 5'd10; 11'd1044: q <= 5'd10; 11'd1045: q <= 5'd10; 11'd1046: q <= 5'd10; 11'd1047: q <= 5'd10;
      11'd1048: q <= 5'd10; 11'd1049: q <= 5'd10; 11'd1050: q <= 5'd10; 11'd1051: q <= 5'd10; 11'd1052: q <= 5'd10; 11'd1053: q <= 5'd10; 11'd1054: q <= 5'd10; 11'd1055: q <= 5'd10;
      11'd1056: q <= 5'd10; 11'd1057: q <= 5'd10; 11'd1058: q <= 5'd10; 11'd1059: q <= 5'd10; 11'd1060: q <= 5'd10; 11'd1061: q <= 5'd10; 11'd1062: q <= 5'd10; 11'd1063: q <= 5'd10;
      11'd1064: q <= 5'd10; 11'd1065: q <= 5'd10; 11'd1066: q <= 5'd10; 11'd1067: q <= 5'd11; 11'd1068: q <= 5'd11; 11'd1069: q <= 5'd11; 11'd1070: q <= 5'd11; 11'd1071: q <= 5'd11;
      11'd1072: q <= 5'd11; 11'd1073: q <= 5'd11; 11'd1074: q <= 5'd11; 11'd1075: q <= 5'd11; 11'd1076: q <= 5'd11; 11'd1077: q <= 5'd11; 11'd1078: q <= 5'd11; 11'd1079: q <= 5'd11;
      11'd1080: q <= 5'd11; 11'd1081: q <= 5'd11; 11'd1082: q <= 5'd11; 11'd1083: q <= 5'd11; 11'd1084: q <= 5'd11; 11'd1085: q <= 5'd11; 11'd1086: q <= 5'd11; 11'd1087: q <= 5'd11;
      11'd1088: q <= 5'd11; 11'd1089: q <= 5'd11; 11'd1090: q <= 5'd11; 11'd1091: q <= 5'd11; 11'd1092: q <= 5'd11; 11'd1093: q <= 5'd11; 11'd1094: q <= 5'd11; 11'd1095: q <= 5'd11;
      11'd1096: q <= 5'd11; 11'd1097: q <= 5'd11; 11'd1098: q <= 5'd11; 11'd1099: q <= 5'd11; 11'd1100: q <= 5'd11; 11'd1101: q <= 5'd11; 11'd1102: q <= 5'd11; 11'd1103: q <= 5'd11;
      11'd1104: q <= 5'd11; 11'd1105: q <= 5'd11; 11'd1106: q <= 5'd11; 11'd1107: q <= 5'd11; 11'd1108: q <= 5'd11; 11'd1109: q <= 5'd11; 11'd1110: q <= 5'd11; 11'd1111: q <= 5'd11;
      11'd1112: q <= 5'd11; 11'd1113: q <= 5'd11; 11'd1114: q <= 5'd11; 11'd1115: q <= 5'd11; 11'd1116: q <= 5'd11; 11'd1117: q <= 5'd11; 11'd1118: q <= 5'd11; 11'd1119: q <= 5'd11;
      11'd1120: q <= 5'd11; 11'd1121: q <= 5'd11; 11'd1122: q <= 5'd11; 11'd1123: q <= 5'd11; 11'd1124: q <= 5'd11; 11'd1125: q <= 5'd11; 11'd1126: q <= 5'd11; 11'd1127: q <= 5'd11;
      11'd1128: q <= 5'd11; 11'd1129: q <= 5'd11; 11'd1130: q <= 5'd11; 11'd1131: q <= 5'd11; 11'd1132: q <= 5'd11; 11'd1133: q <= 5'd11; 11'd1134: q <= 5'd11; 11'd1135: q <= 5'd11;
      11'd1136: q <= 5'd11; 11'd1137: q <= 5'd11; 11'd1138: q <= 5'd11; 11'd1139: q <= 5'd11; 11'd1140: q <= 5'd11; 11'd1141: q <= 5'd11; 11'd1142: q <= 5'd11; 11'd1143: q <= 5'd11;
      11'd1144: q <= 5'd11; 11'd1145: q <= 5'd11; 11'd1146: q <= 5'd11; 11'd1147: q <= 5'd11; 11'd1148: q <= 5'd11; 11'd1149: q <= 5'd11; 11'd1150: q <= 5'd11; 11'd1151: q <= 5'd11;
      11'd1152: q <= 5'd12; 11'd1153: q <= 5'd12; 11'd1154: q <= 5'd12; 11'd1155: q <= 5'd12; 11'd1156: q <= 5'd12; 11'd1157: q <= 5'd12; 11'd1158: q <= 5'd12; 11'd1159: q <= 5'd12;
      11'd1160: q <= 5'd12; 11'd1161: q <= 5'd12; 11'd1162: q <= 5'd12; 11'd1163: q <= 5'd12; 11'd1164: q <= 5'd12; 11'd1165: q <= 5'd12; 11'd1166: q <= 5'd12; 11'd1167: q <= 5'd12;
      11'd1168: q <= 5'd12; 11'd1169: q <= 5'd12; 11'd1170: q <= 5'd12; 11'd1171: q <= 5'd12; 11'd1172: q <= 5'd12; 11'd1173: q <= 5'd12; 11'd1174: q <= 5'd12; 11'd1175: q <= 5'd12;
      11'd1176: q <= 5'd12; 11'd1177: q <= 5'd12; 11'd1178: q <= 5'd12; 11'd1179: q <= 5'd12; 11'd1180: q <= 5'd12; 11'd1181: q <= 5'd12; 11'd1182: q <= 5'd12; 11'd1183: q <= 5'd12;
      11'd1184: q <= 5'd12; 11'd1185: q <= 5'd12; 11'd1186: q <= 5'd12; 11'd1187: q <= 5'd12; 11'd1188: q <= 5'd12; 11'd1189: q <= 5'd12; 11'd1190: q <= 5'd12; 11'd1191: q <= 5'd12;
      11'd1192: q <= 5'd12; 11'd1193: q <= 5'd12; 11'd1194: q <= 5'd12; 11'd1195: q <= 5'd12; 11'd1196: q <= 5'd12; 11'd1197: q <= 5'd12; 11'd1198: q <= 5'd12; 11'd1199: q <= 5'd12;
      11'd1200: q <= 5'd12; 11'd1201: q <= 5'd12; 11'd1202: q <= 5'd12; 11'd1203: q <= 5'd12; 11'd1204: q <= 5'd12; 11'd1205: q <= 5'd12; 11'd1206: q <= 5'd12; 11'd1207: q <= 5'd12;
      11'd1208: q <= 5'd12; 11'd1209: q <= 5'd12; 11'd1210: q <= 5'd12; 11'd1211: q <= 5'd12; 11'd1212: q <= 5'd12; 11'd1213: q <= 5'd12; 11'd1214: q <= 5'd12; 11'd1215: q <= 5'd12;
      11'd1216: q <= 5'd12; 11'd1217: q <= 5'd12; 11'd1218: q <= 5'd12; 11'd1219: q <= 5'd12; 11'd1220: q <= 5'd12; 11'd1221: q <= 5'd12; 11'd1222: q <= 5'd12; 11'd1223: q <= 5'd12;
      11'd1224: q <= 5'd12; 11'd1225: q <= 5'd12; 11'd1226: q <= 5'd12; 11'd1227: q <= 5'd12; 11'd1228: q <= 5'd12; 11'd1229: q <= 5'd12; 11'd1230: q <= 5'd12; 11'd1231: q <= 5'd12;
      11'd1232: q <= 5'd12; 11'd1233: q <= 5'd12; 11'd1234: q <= 5'd12; 11'd1235: q <= 5'd12; 11'd1236: q <= 5'd12; 11'd1237: q <= 5'd12; 11'd1238: q <= 5'd13; 11'd1239: q <= 5'd13;
      11'd1240: q <= 5'd13; 11'd1241: q <= 5'd13; 11'd1242: q <= 5'd13; 11'd1243: q <= 5'd13; 11'd1244: q <= 5'd13; 11'd1245: q <= 5'd13; 11'd1246: q <= 5'd13; 11'd1247: q <= 5'd13;
      11'd1248: q <= 5'd13; 11'd1249: q <= 5'd13; 11'd1250: q <= 5'd13; 11'd1251: q <= 5'd13; 11'd1252: q <= 5'd13; 11'd1253: q <= 5'd13; 11'd1254: q <= 5'd13; 11'd1255: q <= 5'd13;
      11'd1256: q <= 5'd13; 11'd1257: q <= 5'd13; 11'd1258: q <= 5'd13; 11'd1259: q <= 5'd13; 11'd1260: q <= 5'd13; 11'd1261: q <= 5'd13; 11'd1262: q <= 5'd13; 11'd1263: q <= 5'd13;
      11'd1264: q <= 5'd13; 11'd1265: q <= 5'd13; 11'd1266: q <= 5'd13; 11'd1267: q <= 5'd13; 11'd1268: q <= 5'd13; 11'd1269: q <= 5'd13; 11'd1270: q <= 5'd13; 11'd1271: q <= 5'd13;
      11'd1272: q <= 5'd13; 11'd1273: q <= 5'd13; 11'd1274: q <= 5'd13; 11'd1275: q <= 5'd13; 11'd1276: q <= 5'd13; 11'd1277: q <= 5'd13; 11'd1278: q <= 5'd13; 11'd1279: q <= 5'd13;
      11'd1280: q <= 5'd9; 11'd1281: q <= 5'd9; 11'd1282: q <= 5'd9; 11'd1283: q <= 5'd9; 11'd1284: q <= 5'd9; 11'd1285: q <= 5'd9; 11'd1286: q <= 5'd9; 11'd1287: q <= 5'd9;
      11'd1288: q <= 5'd9; 11'd1289: q <= 5'd9; 11'd1290: q <= 5'd9; 11'd1291: q <= 5'd9; 11'd1292: q <= 5'd9; 11'd1293: q <= 5'd9; 11'd1294: q <= 5'd9; 11'd1295: q <= 5'd9;
      11'd1296: q <= 5'd9; 11'd1297: q <= 5'd9; 11'd1298: q <= 5'd9; 11'd1299: q <= 5'd9; 11'd1300: q <= 5'd9; 11'd1301: q <= 5'd9; 11'd1302: q <= 5'd9; 11'd1303: q <= 5'd9;
      11'd1304: q <= 5'd9; 11'd1305: q <= 5'd9; 11'd1306: q <= 5'd9; 11'd1307: q <= 5'd9; 11'd1308: q <= 5'd9; 11'd1309: q <= 5'd9; 11'd1310: q <= 5'd9; 11'd1311: q <= 5'd9;
      11'd1312: q <= 5'd9; 11'd1313: q <= 5'd9; 11'd1314: q <= 5'd9; 11'd1315: q <= 5'd9; 11'd1316: q <= 5'd9; 11'd1317: q <= 5'd9; 11'd1318: q <= 5'd9; 11'd1319: q <= 5'd9;
      11'd1320: q <= 5'd9; 11'd1321: q <= 5'd9; 11'd1322: q <= 5'd10; 11'd1323: q <= 5'd10; 11'd1324: q <= 5'd10; 11'd1325: q <= 5'd10; 11'd1326: q <= 5'd10; 11'd1327: q <= 5'd10;
      11'd1328: q <= 5'd10; 11'd1329: q <= 5'd10; 11'd1330: q <= 5'd10; 11'd1331: q <= 5'd10; 11'd1332: q <= 5'd10; 11'd1333: q <= 5'd10; 11'd1334: q <= 5'd10; 11'd1335: q <= 5'd10;
      11'd1336: q <= 5'd10; 11'd1337: q <= 5'd10; 11'd1338: q <= 5'd10; 11'd1339: q <= 5'd10; 11'd1340: q <= 5'd10; 11'd1341: q <= 5'd10; 11'd1342: q <= 5'd10; 11'd1343: q <= 5'd10;
      11'd1344: q <= 5'd10; 11'd1345: q <= 5'd10; 11'd1346: q <= 5'd10; 11'd1347: q <= 5'd10; 11'd1348: q <= 5'd10; 11'd1349: q <= 5'd10; 11'd1350: q <= 5'd10; 11'd1351: q <= 5'd10;
      11'd1352: q <= 5'd10; 11'd1353: q <= 5'd10; 11'd1354: q <= 5'd10; 11'd1355: q <= 5'd10; 11'd1356: q <= 5'd10; 11'd1357: q <= 5'd10; 11'd1358: q <= 5'd10; 11'd1359: q <= 5'd10;
      11'd1360: q <= 5'd10; 11'd1361: q <= 5'd10; 11'd1362: q <= 5'd10; 11'd1363: q <= 5'd10; 11'd1364: q <= 5'd10; 11'd1365: q <= 5'd11; 11'd1366: q <= 5'd11; 11'd1367: q <= 5'd11;
      11'd1368: q <= 5'd11; 11'd1369: q <= 5'd11; 11'd1370: q <= 5'd11; 11'd1371: q <= 5'd11; 11'd1372: q <= 5'd11; 11'd1373: q <= 5'd11; 11'd1374: q <= 5'd11; 11'd1375: q <= 5'd11;
      11'd1376: q <= 5'd11; 11'd1377: q <= 5'd11; 11'd1378: q <= 5'd11; 11'd1379: q <= 5'd11; 11'd1380: q <= 5'd11; 11'd1381: q <= 5'd11; 11'd1382: q <= 5'd11; 11'd1383: q <= 5'd11;
      11'd1384: q <= 5'd11; 11'd1385: q <= 5'd11; 11'd1386: q <= 5'd11; 11'd1387: q <= 5'd11; 11'd1388: q <= 5'd11; 11'd1389: q <= 5'd11; 11'd1390: q <= 5'd11; 11'd1391: q <= 5'd11;
      11'd1392: q <= 5'd11; 11'd1393: q <= 5'd11; 11'd1394: q <= 5'd11; 11'd1395: q <= 5'd11; 11'd1396: q <= 5'd11; 11'd1397: q <= 5'd11; 11'd1398: q <= 5'd11; 11'd1399: q <= 5'd11;
      11'd1400: q <= 5'd11; 11'd1401: q <= 5'd11; 11'd1402: q <= 5'd11; 11'd1403: q <= 5'd11; 11'd1404: q <= 5'd11; 11'd1405: q <= 5'd11; 11'd1406: q <= 5'd11; 11'd1407: q <= 5'd11;
      11'd1408: q <= 5'd12; 11'd1409: q <= 5'd12; 11'd1410: q <= 5'd12; 11'd1411: q <= 5'd12; 11'd1412: q <= 5'd12; 11'd1413: q <= 5'd12; 11'd1414: q <= 5'd12; 11'd1415: q <= 5'd12;
      11'd1416: q <= 5'd12; 11'd1417: q <= 5'd12; 11'd1418: q <= 5'd12; 11'd1419: q <= 5'd12; 11'd1420: q <= 5'd12; 11'd1421: q <= 5'd12; 11'd1422: q <= 5'd12; 11'd1423: q <= 5'd12;
      11'd1424: q <= 5'd12; 11'd1425: q <= 5'd12; 11'd1426: q <= 5'd12; 11'd1427: q <= 5'd12; 11'd1428: q <= 5'd12; 11'd1429: q <= 5'd12; 11'd1430: q <= 5'd12; 11'd1431: q <= 5'd12;
      11'd1432: q <= 5'd12; 11'd1433: q <= 5'd12; 11'd1434: q <= 5'd12; 11'd1435: q <= 5'd12; 11'd1436: q <= 5'd12; 11'd1437: q <= 5'd12; 11'd1438: q <= 5'd12; 11'd1439: q <= 5'd12;
      11'd1440: q <= 5'd12; 11'd1441: q <= 5'd12; 11'd1442: q <= 5'd12; 11'd1443: q <= 5'd12; 11'd1444: q <= 5'd12; 11'd1445: q <= 5'd12; 11'd1446: q <= 5'd12; 11'd1447: q <= 5'd12;
      11'd1448: q <= 5'd12; 11'd1449: q <= 5'd12; 11'd1450: q <= 5'd12; 11'd1451: q <= 5'd13; 11'd1452: q <= 5'd13; 11'd1453: q <= 5'd13; 11'd1454: q <= 5'd13; 11'd1455: q <= 5'd13;
      11'd1456: q <= 5'd13; 11'd1457: q <= 5'd13; 11'd1458: q <= 5'd13; 11'd1459: q <= 5'd13; 11'd1460: q <= 5'd13; 11'd1461: q <= 5'd13; 11'd1462: q <= 5'd13; 11'd1463: q <= 5'd13;
      11'd1464: q <= 5'd13; 11'd1465: q <= 5'd13; 11'd1466: q <= 5'd13; 11'd1467: q <= 5'd13; 11'd1468: q <= 5'd13; 11'd1469: q <= 5'd13; 11'd1470: q <= 5'd13; 11'd1471: q <= 5'd13;
      11'd1472: q <= 5'd13; 11'd1473: q <= 5'd13; 11'd1474: q <= 5'd13; 11'd1475: q <= 5'd13; 11'd1476: q <= 5'd13; 11'd1477: q <= 5'd13; 11'd1478: q <= 5'd13; 11'd1479: q <= 5'd13;
      11'd1480: q <= 5'd13; 11'd1481: q <= 5'd13; 11'd1482: q <= 5'd13; 11'd1483: q <= 5'd13; 11'd1484: q <= 5'd13; 11'd1485: q <= 5'd13; 11'd1486: q <= 5'd13; 11'd1487: q <= 5'd13;
      11'd1488: q <= 5'd13; 11'd1489: q <= 5'd13; 11'd1490: q <= 5'd13; 11'd1491: q <= 5'd13; 11'd1492: q <= 5'd13; 11'd1493: q <= 5'd13; 11'd1494: q <= 5'd14; 11'd1495: q <= 5'd14;
      11'd1496: q <= 5'd14; 11'd1497: q <= 5'd14; 11'd1498: q <= 5'd14; 11'd1499: q <= 5'd14; 11'd1500: q <= 5'd14; 11'd1501: q <= 5'd14; 11'd1502: q <= 5'd14; 11'd1503: q <= 5'd14;
      11'd1504: q <= 5'd14; 11'd1505: q <= 5'd14; 11'd1506: q <= 5'd14; 11'd1507: q <= 5'd14; 11'd1508: q <= 5'd14; 11'd1509: q <= 5'd14; 11'd1510: q <= 5'd14; 11'd1511: q <= 5'd14;
      11'd1512: q <= 5'd14; 11'd1513: q <= 5'd14; 11'd1514: q <= 5'd14; 11'd1515: q <= 5'd14; 11'd1516: q <= 5'd14; 11'd1517: q <= 5'd14; 11'd1518: q <= 5'd14; 11'd1519: q <= 5'd14;
      11'd1520: q <= 5'd14; 11'd1521: q <= 5'd14; 11'd1522: q <= 5'd14; 11'd1523: q <= 5'd14; 11'd1524: q <= 5'd14; 11'd1525: q <= 5'd14; 11'd1526: q <= 5'd14; 11'd1527: q <= 5'd14;
      11'd1528: q <= 5'd14; 11'd1529: q <= 5'd14; 11'd1530: q <= 5'd14; 11'd1531: q <= 5'd14; 11'd1532: q <= 5'd14; 11'd1533: q <= 5'd14; 11'd1534: q <= 5'd14; 11'd1535: q <= 5'd14;
      11'd1536: q <= 5'd6; 11'd1537: q <= 5'd6; 11'd1538: q <= 5'd6; 11'd1539: q <= 5'd6; 11'd1540: q <= 5'd6; 11'd1541: q <= 5'd6; 11'd1542: q <= 5'd6; 11'd1543: q <= 5'd6;
      11'd1544: q <= 5'd6; 11'd1545: q <= 5'd6; 11'd1546: q <= 5'd6; 11'd1547: q <= 5'd6; 11'd1548: q <= 5'd6; 11'd1549: q <= 5'd6; 11'd1550: q <= 5'd6; 11'd1551: q <= 5'd6;
      11'd1552: q <= 5'd6; 11'd1553: q <= 5'd6; 11'd1554: q <= 5'd6; 11'd1555: q <= 5'd6; 11'd1556: q <= 5'd7; 11'd1557: q <= 5'd7; 11'd1558: q <= 5'd7; 11'd1559: q <= 5'd7;
      11'd1560: q <= 5'd7; 11'd1561: q <= 5'd7; 11'd1562: q <= 5'd7; 11'd1563: q <= 5'd7; 11'd1564: q <= 5'd7; 11'd1565: q <= 5'd7; 11'd1566: q <= 5'd7; 11'd1567: q <= 5'd7;
      11'd1568: q <= 5'd7; 11'd1569: q <= 5'd7; 11'd1570: q <= 5'd7; 11'd1571: q <= 5'd7; 11'd1572: q <= 5'd7; 11'd1573: q <= 5'd7; 11'd1574: q <= 5'd7; 11'd1575: q <= 5'd7;
      11'd1576: q <= 5'd7; 11'd1577: q <= 5'd7; 11'd1578: q <= 5'd8; 11'd1579: q <= 5'd8; 11'd1580: q <= 5'd8; 11'd1581: q <= 5'd8; 11'd1582: q <= 5'd8; 11'd1583: q <= 5'd8;
      11'd1584: q <= 5'd8; 11'd1585: q <= 5'd8; 11'd1586: q <= 5'd8; 11'd1587: q <= 5'd8; 11'd1588: q <= 5'd8; 11'd1589: q <= 5'd8; 11'd1590: q <= 5'd8; 11'd1591: q <= 5'd8;
      11'd1592: q <= 5'd8; 11'd1593: q <= 5'd8; 11'd1594: q <= 5'd8; 11'd1595: q <= 5'd8; 11'd1596: q <= 5'd8; 11'd1597: q <= 5'd8; 11'd1598: q <= 5'd8; 11'd1599: q <= 5'd9;
      11'd1600: q <= 5'd9; 11'd1601: q <= 5'd9; 11'd1602: q <= 5'd9; 11'd1603: q <= 5'd9; 11'd1604: q <= 5'd9; 11'd1605: q <= 5'd9; 11'd1606: q <= 5'd9; 11'd1607: q <= 5'd9;
      11'd1608: q <= 5'd9; 11'd1609: q <= 5'd9; 11'd1610: q <= 5'd9; 11'd1611: q <= 5'd9; 11'd1612: q <= 5'd9; 11'd1613: q <= 5'd9; 11'd1614: q <= 5'd9; 11'd1615: q <= 5'd9;
      11'd1616: q <= 5'd9; 11'd1617: q <= 5'd9; 11'd1618: q <= 5'd9; 11'd1619: q <= 5'd9; 11'd1620: q <= 5'd9; 11'd1621: q <= 5'd10; 11'd1622: q <= 5'd10; 11'd1623: q <= 5'd10;
      11'd1624: q <= 5'd10; 11'd1625: q <= 5'd10; 11'd1626: q <= 5'd10; 11'd1627: q <= 5'd10; 11'd1628: q <= 5'd10; 11'd1629: q <= 5'd10; 11'd1630: q <= 5'd10; 11'd1631: q <= 5'd10;
      11'd1632: q <= 5'd10; 11'd1633: q <= 5'd10; 11'd1634: q <= 5'd10; 11'd1635: q <= 5'd10; 11'd1636: q <= 5'd10; 11'd1637: q <= 5'd10; 11'd1638: q <= 5'd10; 11'd1639: q <= 5'd10;
      11'd1640: q <= 5'd10; 11'd1641: q <= 5'd10; 11'd1642: q <= 5'd10; 11'd1643: q <= 5'd11; 11'd1644: q <= 5'd11; 11'd1645: q <= 5'd11; 11'd1646: q <= 5'd11; 11'd1647: q <= 5'd11;
      11'd1648: q <= 5'd11; 11'd1649: q <= 5'd11; 11'd1650: q <= 5'd11; 11'd1651: q <= 5'd11; 11'd1652: q <= 5'd11; 11'd1653: q <= 5'd11; 11'd1654: q <= 5'd11; 11'd1655: q <= 5'd11;
      11'd1656: q <= 5'd11; 11'd1657: q <= 5'd11; 11'd1658: q <= 5'd11; 11'd1659: q <= 5'd11; 11'd1660: q <= 5'd11; 11'd1661: q <= 5'd11; 11'd1662: q <= 5'd11; 11'd1663: q <= 5'd11;
      11'd1664: q <= 5'd12; 11'd1665: q <= 5'd12; 11'd1666: q <= 5'd12; 11'd1667: q <= 5'd12; 11'd1668: q <= 5'd12; 11'd1669: q <= 5'd12; 11'd1670: q <= 5'd12; 11'd1671: q <= 5'd12;
      11'd1672: q <= 5'd12; 11'd1673: q <= 5'd12; 11'd1674: q <= 5'd12; 11'd1675: q <= 5'd12; 11'd1676: q <= 5'd12; 11'd1677: q <= 5'd12; 11'd1678: q <= 5'd12; 11'd1679: q <= 5'd12;
      11'd1680: q <= 5'd12; 11'd1681: q <= 5'd12; 11'd1682: q <= 5'd12; 11'd1683: q <= 5'd12; 11'd1684: q <= 5'd12; 11'd1685: q <= 5'd12; 11'd1686: q <= 5'd13; 11'd1687: q <= 5'd13;
      11'd1688: q <= 5'd13; 11'd1689: q <= 5'd13; 11'd1690: q <= 5'd13; 11'd1691: q <= 5'd13; 11'd1692: q <= 5'd13; 11'd1693: q <= 5'd13; 11'd1694: q <= 5'd13; 11'd1695: q <= 5'd13;
      11'd1696: q <= 5'd13; 11'd1697: q <= 5'd13; 11'd1698: q <= 5'd13; 11'd1699: q <= 5'd13; 11'd1700: q <= 5'd13; 11'd1701: q <= 5'd13; 11'd1702: q <= 5'd13; 11'd1703: q <= 5'd13;
      11'd1704: q <= 5'd13; 11'd1705: q <= 5'd13; 11'd1706: q <= 5'd13; 11'd1707: q <= 5'd14; 11'd1708: q <= 5'd14; 11'd1709: q <= 5'd14; 11'd1710: q <= 5'd14; 11'd1711: q <= 5'd14;
      11'd1712: q <= 5'd14; 11'd1713: q <= 5'd14; 11'd1714: q <= 5'd14; 11'd1715: q <= 5'd14; 11'd1716: q <= 5'd14; 11'd1717: q <= 5'd14; 11'd1718: q <= 5'd14; 11'd1719: q <= 5'd14;
      11'd1720: q <= 5'd14; 11'd1721: q <= 5'd14; 11'd1722: q <= 5'd14; 11'd1723: q <= 5'd14; 11'd1724: q <= 5'd14; 11'd1725: q <= 5'd14; 11'd1726: q <= 5'd14; 11'd1727: q <= 5'd14;
      11'd1728: q <= 5'd14; 11'd1729: q <= 5'd15; 11'd1730: q <= 5'd15; 11'd1731: q <= 5'd15; 11'd1732: q <= 5'd15; 11'd1733: q <= 5'd15; 11'd1734: q <= 5'd15; 11'd1735: q <= 5'd15;
      11'd1736: q <= 5'd15; 11'd1737: q <= 5'd15; 11'd1738: q <= 5'd15; 11'd1739: q <= 5'd15; 11'd1740: q <= 5'd15; 11'd1741: q <= 5'd15; 11'd1742: q <= 5'd15; 11'd1743: q <= 5'd15;
      11'd1744: q <= 5'd15; 11'd1745: q <= 5'd15; 11'd1746: q <= 5'd15; 11'd1747: q <= 5'd15; 11'd1748: q <= 5'd15; 11'd1749: q <= 5'd15; 11'd1750: q <= 5'd16; 11'd1751: q <= 5'd16;
      11'd1752: q <= 5'd16; 11'd1753: q <= 5'd16; 11'd1754: q <= 5'd16; 11'd1755: q <= 5'd16; 11'd1756: q <= 5'd16; 11'd1757: q <= 5'd16; 11'd1758: q <= 5'd16; 11'd1759: q <= 5'd16;
      11'd1760: q <= 5'd16; 11'd1761: q <= 5'd16; 11'd1762: q <= 5'd16; 11'd1763: q <= 5'd16; 11'd1764: q <= 5'd16; 11'd1765: q <= 5'd16; 11'd1766: q <= 5'd16; 11'd1767: q <= 5'd16;
      11'd1768: q <= 5'd16; 11'd1769: q <= 5'd16; 11'd1770: q <= 5'd16; 11'd1771: q <= 5'd17; 11'd1772: q <= 5'd17; 11'd1773: q <= 5'd17; 11'd1774: q <= 5'd17; 11'd1775: q <= 5'd17;
      11'd1776: q <= 5'd17; 11'd1777: q <= 5'd17; 11'd1778: q <= 5'd17; 11'd1779: q <= 5'd17; 11'd1780: q <= 5'd17; 11'd1781: q <= 5'd17; 11'd1782: q <= 5'd17; 11'd1783: q <= 5'd17;
      11'd1784: q <= 5'd17; 11'd1785: q <= 5'd17; 11'd1786: q <= 5'd17; 11'd1787: q <= 5'd17; 11'd1788: q <= 5'd17; 11'd1789: q <= 5'd17; 11'd1790: q <= 5'd17; 11'd1791: q <= 5'd17;
      11'd1792: q <= 5'd0; 11'd1793: q <= 5'd0; 11'd1794: q <= 5'd0; 11'd1795: q <= 5'd0; 11'd1796: q <= 5'd0; 11'd1797: q <= 5'd0; 11'd1798: q <= 5'd1; 11'd1799: q <= 5'd1;
      11'd1800: q <= 5'd1; 11'd1801: q <= 5'd1; 11'd1802: q <= 5'd1; 11'd1803: q <= 5'd1; 11'd1804: q <= 5'd1; 11'd1805: q <= 5'd1; 11'd1806: q <= 5'd1; 11'd1807: q <= 5'd1;
      11'd1808: q <= 5'd1; 11'd1809: q <= 5'd2; 11'd1810: q <= 5'd2; 11'd1811: q <= 5'd2; 11'd1812: q <= 5'd2; 11'd1813: q <= 5'd2; 11'd1814: q <= 5'd2; 11'd1815: q <= 5'd2;
      11'd1816: q <= 5'd2; 11'd1817: q <= 5'd2; 11'd1818: q <= 5'd2; 11'd1819: q <= 5'd2; 11'd1820: q <= 5'd3; 11'd1821: q <= 5'd3; 11'd1822: q <= 5'd3; 11'd1823: q <= 5'd3;
      11'd1824: q <= 5'd3; 11'd1825: q <= 5'd3; 11'd1826: q <= 5'd3; 11'd1827: q <= 5'd3; 11'd1828: q <= 5'd3; 11'd1829: q <= 5'd3; 11'd1830: q <= 5'd3; 11'd1831: q <= 5'd3;
      11'd1832: q <= 5'd4; 11'd1833: q <= 5'd4; 11'd1834: q <= 5'd4; 11'd1835: q <= 5'd4; 11'd1836: q <= 5'd4; 11'd1837: q <= 5'd4; 11'd1838: q <= 5'd4; 11'd1839: q <= 5'd4;
      11'd1840: q <= 5'd4; 11'd1841: q <= 5'd4; 11'd1842: q <= 5'd4; 11'd1843: q <= 5'd5; 11'd1844: q <= 5'd5; 11'd1845: q <= 5'd5; 11'd1846: q <= 5'd5; 11'd1847: q <= 5'd5;
      11'd1848: q <= 5'd5; 11'd1849: q <= 5'd5; 11'd1850: q <= 5'd5; 11'd1851: q <= 5'd5; 11'd1852: q <= 5'd5; 11'd1853: q <= 5'd5; 11'd1854: q <= 5'd6; 11'd1855: q <= 5'd6;
      11'd1856: q <= 5'd6; 11'd1857: q <= 5'd6; 11'd1858: q <= 5'd6; 11'd1859: q <= 5'd6; 11'd1860: q <= 5'd6; 11'd1861: q <= 5'd6; 11'd1862: q <= 5'd6; 11'd1863: q <= 5'd6;
      11'd1864: q <= 5'd6; 11'd1865: q <= 5'd7; 11'd1866: q <= 5'd7; 11'd1867: q <= 5'd7; 11'd1868: q <= 5'd7; 11'd1869: q <= 5'd7; 11'd1870: q <= 5'd7; 11'd1871: q <= 5'd7;
      11'd1872: q <= 5'd7; 11'd1873: q <= 5'd7; 11'd1874: q <= 5'd7; 11'd1875: q <= 5'd7; 11'd1876: q <= 5'd8; 11'd1877: q <= 5'd8; 11'd1878: q <= 5'd8; 11'd1879: q <= 5'd8;
      11'd1880: q <= 5'd8; 11'd1881: q <= 5'd8; 11'd1882: q <= 5'd8; 11'd1883: q <= 5'd8; 11'd1884: q <= 5'd8; 11'd1885: q <= 5'd8; 11'd1886: q <= 5'd8; 11'd1887: q <= 5'd8;
      11'd1888: q <= 5'd9; 11'd1889: q <= 5'd9; 11'd1890: q <= 5'd9; 11'd1891: q <= 5'd9; 11'd1892: q <= 5'd9; 11'd1893: q <= 5'd9; 11'd1894: q <= 5'd9; 11'd1895: q <= 5'd9;
      11'd1896: q <= 5'd9; 11'd1897: q <= 5'd9; 11'd1898: q <= 5'd9; 11'd1899: q <= 5'd10; 11'd1900: q <= 5'd10; 11'd1901: q <= 5'd10; 11'd1902: q <= 5'd10; 11'd1903: q <= 5'd10;
      11'd1904: q <= 5'd10; 11'd1905: q <= 5'd10; 11'd1906: q <= 5'd10; 11'd1907: q <= 5'd10; 11'd1908: q <= 5'd10; 11'd1909: q <= 5'd10; 11'd1910: q <= 5'd11; 11'd1911: q <= 5'd11;
      11'd1912: q <= 5'd11; 11'd1913: q <= 5'd11; 11'd1914: q <= 5'd11; 11'd1915: q <= 5'd11; 11'd1916: q <= 5'd11; 11'd1917: q <= 5'd11; 11'd1918: q <= 5'd11; 11'd1919: q <= 5'd11;
      11'd1920: q <= 5'd12; 11'd1921: q <= 5'd12; 11'd1922: q <= 5'd12; 11'd1923: q <= 5'd12; 11'd1924: q <= 5'd12; 11'd1925: q <= 5'd12; 11'd1926: q <= 5'd12; 11'd1927: q <= 5'd12;
      11'd1928: q <= 5'd12; 11'd1929: q <= 5'd12; 11'd1930: q <= 5'd12; 11'd1931: q <= 5'd13; 11'd1932: q <= 5'd13; 11'd1933: q <= 5'd13; 11'd1934: q <= 5'd13; 11'd1935: q <= 5'd13;
      11'd1936: q <= 5'd13; 11'd1937: q <= 5'd13; 11'd1938: q <= 5'd13; 11'd1939: q <= 5'd13; 11'd1940: q <= 5'd13; 11'd1941: q <= 5'd13; 11'd1942: q <= 5'd14; 11'd1943: q <= 5'd14;
      11'd1944: q <= 5'd14; 11'd1945: q <= 5'd14; 11'd1946: q <= 5'd14; 11'd1947: q <= 5'd14; 11'd1948: q <= 5'd14; 11'd1949: q <= 5'd14; 11'd1950: q <= 5'd14; 11'd1951: q <= 5'd14;
      11'd1952: q <= 5'd14; 11'd1953: q <= 5'd15; 11'd1954: q <= 5'd15; 11'd1955: q <= 5'd15; 11'd1956: q <= 5'd15; 11'd1957: q <= 5'd15; 11'd1958: q <= 5'd15; 11'd1959: q <= 5'd15;
      11'd1960: q <= 5'd15; 11'd1961: q <= 5'd15; 11'd1962: q <= 5'd15; 11'd1963: q <= 5'd15; 11'd1964: q <= 5'd16; 11'd1965: q <= 5'd16; 11'd1966: q <= 5'd16; 11'd1967: q <= 5'd16;
      11'd1968: q <= 5'd16; 11'd1969: q <= 5'd16; 11'd1970: q <= 5'd16; 11'd1971: q <= 5'd16; 11'd1972: q <= 5'd16; 11'd1973: q <= 5'd16; 11'd1974: q <= 5'd16; 11'd1975: q <= 5'd17;
      11'd1976: q <= 5'd17; 11'd1977: q <= 5'd17; 11'd1978: q <= 5'd17; 11'd1979: q <= 5'd17; 11'd1980: q <= 5'd17; 11'd1981: q <= 5'd17; 11'd1982: q <= 5'd17; 11'd1983: q <= 5'd17;
      11'd1984: q <= 5'd17; 11'd1985: q <= 5'd18; 11'd1986: q <= 5'd18; 11'd1987: q <= 5'd18; 11'd1988: q <= 5'd18; 11'd1989: q <= 5'd18; 11'd1990: q <= 5'd18; 11'd1991: q <= 5'd18;
      11'd1992: q <= 5'd18; 11'd1993: q <= 5'd18; 11'd1994: q <= 5'd18; 11'd1995: q <= 5'd18; 11'd1996: q <= 5'd19; 11'd1997: q <= 5'd19; 11'd1998: q <= 5'd19; 11'd1999: q <= 5'd19;
      11'd2000: q <= 5'd19; 11'd2001: q <= 5'd19; 11'd2002: q <= 5'd19; 11'd2003: q <= 5'd19; 11'd2004: q <= 5'd19; 11'd2005: q <= 5'd19; 11'd2006: q <= 5'd20; 11'd2007: q <= 5'd20;
      11'd2008: q <= 5'd20; 11'd2009: q <= 5'd20; 11'd2010: q <= 5'd20; 11'd2011: q <= 5'd20; 11'd2012: q <= 5'd20; 11'd2013: q <= 5'd20; 11'd2014: q <= 5'd20; 11'd2015: q <= 5'd20;
      11'd2016: q <= 5'd20; 11'd2017: q <= 5'd21; 11'd2018: q <= 5'd21; 11'd2019: q <= 5'd21; 11'd2020: q <= 5'd21; 11'd2021: q <= 5'd21; 11'd2022: q <= 5'd21; 11'd2023: q <= 5'd21;
      11'd2024: q <= 5'd21; 11'd2025: q <= 5'd21; 11'd2026: q <= 5'd21; 11'd2027: q <= 5'd21; 11'd2028: q <= 5'd22; 11'd2029: q <= 5'd22; 11'd2030: q <= 5'd22; 11'd2031: q <= 5'd22;
      11'd2032: q <= 5'd22; 11'd2033: q <= 5'd22; 11'd2034: q <= 5'd22; 11'd2035: q <= 5'd22; 11'd2036: q <= 5'd22; 11'd2037: q <= 5'd22; 11'd2038: q <= 5'd23; 11'd2039: q <= 5'd23;
      11'd2040: q <= 5'd23; 11'd2041: q <= 5'd23; 11'd2042: q <= 5'd23; 11'd2043: q <= 5'd23; 11'd2044: q <= 5'd23; 11'd2045: q <= 5'd23; 11'd2046: q <= 5'd23; 11'd2047: q <= 5'd23;
    endcase
  end
endmodule

module m1_mpcm_lfoa (
    input  logic        clk,
    input  logic [10:0] a,
    output logic [7:0]  q
);
  always_ff @(posedge clk) begin
    case (a)
      11'd0: q <= 8'd0; 11'd1: q <= 8'd0; 11'd2: q <= 8'd0; 11'd3: q <= 8'd0; 11'd4: q <= 8'd0; 11'd5: q <= 8'd0; 11'd6: q <= 8'd0; 11'd7: q <= 8'd0;
      11'd8: q <= 8'd0; 11'd9: q <= 8'd0; 11'd10: q <= 8'd0; 11'd11: q <= 8'd0; 11'd12: q <= 8'd0; 11'd13: q <= 8'd0; 11'd14: q <= 8'd0; 11'd15: q <= 8'd0;
      11'd16: q <= 8'd0; 11'd17: q <= 8'd0; 11'd18: q <= 8'd0; 11'd19: q <= 8'd0; 11'd20: q <= 8'd0; 11'd21: q <= 8'd0; 11'd22: q <= 8'd0; 11'd23: q <= 8'd0;
      11'd24: q <= 8'd0; 11'd25: q <= 8'd0; 11'd26: q <= 8'd0; 11'd27: q <= 8'd0; 11'd28: q <= 8'd0; 11'd29: q <= 8'd0; 11'd30: q <= 8'd0; 11'd31: q <= 8'd0;
      11'd32: q <= 8'd0; 11'd33: q <= 8'd0; 11'd34: q <= 8'd0; 11'd35: q <= 8'd0; 11'd36: q <= 8'd0; 11'd37: q <= 8'd0; 11'd38: q <= 8'd0; 11'd39: q <= 8'd0;
      11'd40: q <= 8'd0; 11'd41: q <= 8'd0; 11'd42: q <= 8'd0; 11'd43: q <= 8'd0; 11'd44: q <= 8'd0; 11'd45: q <= 8'd0; 11'd46: q <= 8'd0; 11'd47: q <= 8'd0;
      11'd48: q <= 8'd0; 11'd49: q <= 8'd0; 11'd50: q <= 8'd0; 11'd51: q <= 8'd0; 11'd52: q <= 8'd0; 11'd53: q <= 8'd0; 11'd54: q <= 8'd0; 11'd55: q <= 8'd0;
      11'd56: q <= 8'd0; 11'd57: q <= 8'd0; 11'd58: q <= 8'd0; 11'd59: q <= 8'd0; 11'd60: q <= 8'd0; 11'd61: q <= 8'd0; 11'd62: q <= 8'd0; 11'd63: q <= 8'd0;
      11'd64: q <= 8'd0; 11'd65: q <= 8'd0; 11'd66: q <= 8'd0; 11'd67: q <= 8'd0; 11'd68: q <= 8'd0; 11'd69: q <= 8'd0; 11'd70: q <= 8'd0; 11'd71: q <= 8'd0;
      11'd72: q <= 8'd0; 11'd73: q <= 8'd0; 11'd74: q <= 8'd0; 11'd75: q <= 8'd0; 11'd76: q <= 8'd0; 11'd77: q <= 8'd0; 11'd78: q <= 8'd0; 11'd79: q <= 8'd0;
      11'd80: q <= 8'd0; 11'd81: q <= 8'd0; 11'd82: q <= 8'd0; 11'd83: q <= 8'd0; 11'd84: q <= 8'd0; 11'd85: q <= 8'd0; 11'd86: q <= 8'd0; 11'd87: q <= 8'd0;
      11'd88: q <= 8'd0; 11'd89: q <= 8'd0; 11'd90: q <= 8'd0; 11'd91: q <= 8'd0; 11'd92: q <= 8'd0; 11'd93: q <= 8'd0; 11'd94: q <= 8'd0; 11'd95: q <= 8'd0;
      11'd96: q <= 8'd0; 11'd97: q <= 8'd0; 11'd98: q <= 8'd0; 11'd99: q <= 8'd0; 11'd100: q <= 8'd0; 11'd101: q <= 8'd0; 11'd102: q <= 8'd0; 11'd103: q <= 8'd0;
      11'd104: q <= 8'd0; 11'd105: q <= 8'd0; 11'd106: q <= 8'd0; 11'd107: q <= 8'd0; 11'd108: q <= 8'd0; 11'd109: q <= 8'd0; 11'd110: q <= 8'd0; 11'd111: q <= 8'd0;
      11'd112: q <= 8'd0; 11'd113: q <= 8'd0; 11'd114: q <= 8'd0; 11'd115: q <= 8'd0; 11'd116: q <= 8'd0; 11'd117: q <= 8'd0; 11'd118: q <= 8'd0; 11'd119: q <= 8'd0;
      11'd120: q <= 8'd0; 11'd121: q <= 8'd0; 11'd122: q <= 8'd0; 11'd123: q <= 8'd0; 11'd124: q <= 8'd0; 11'd125: q <= 8'd0; 11'd126: q <= 8'd0; 11'd127: q <= 8'd0;
      11'd128: q <= 8'd0; 11'd129: q <= 8'd0; 11'd130: q <= 8'd0; 11'd131: q <= 8'd0; 11'd132: q <= 8'd0; 11'd133: q <= 8'd0; 11'd134: q <= 8'd0; 11'd135: q <= 8'd0;
      11'd136: q <= 8'd0; 11'd137: q <= 8'd0; 11'd138: q <= 8'd0; 11'd139: q <= 8'd0; 11'd140: q <= 8'd0; 11'd141: q <= 8'd0; 11'd142: q <= 8'd0; 11'd143: q <= 8'd0;
      11'd144: q <= 8'd0; 11'd145: q <= 8'd0; 11'd146: q <= 8'd0; 11'd147: q <= 8'd0; 11'd148: q <= 8'd0; 11'd149: q <= 8'd0; 11'd150: q <= 8'd0; 11'd151: q <= 8'd0;
      11'd152: q <= 8'd0; 11'd153: q <= 8'd0; 11'd154: q <= 8'd0; 11'd155: q <= 8'd0; 11'd156: q <= 8'd0; 11'd157: q <= 8'd0; 11'd158: q <= 8'd0; 11'd159: q <= 8'd0;
      11'd160: q <= 8'd0; 11'd161: q <= 8'd0; 11'd162: q <= 8'd0; 11'd163: q <= 8'd0; 11'd164: q <= 8'd0; 11'd165: q <= 8'd0; 11'd166: q <= 8'd0; 11'd167: q <= 8'd0;
      11'd168: q <= 8'd0; 11'd169: q <= 8'd0; 11'd170: q <= 8'd0; 11'd171: q <= 8'd0; 11'd172: q <= 8'd0; 11'd173: q <= 8'd0; 11'd174: q <= 8'd0; 11'd175: q <= 8'd0;
      11'd176: q <= 8'd0; 11'd177: q <= 8'd0; 11'd178: q <= 8'd0; 11'd179: q <= 8'd0; 11'd180: q <= 8'd0; 11'd181: q <= 8'd0; 11'd182: q <= 8'd0; 11'd183: q <= 8'd0;
      11'd184: q <= 8'd0; 11'd185: q <= 8'd0; 11'd186: q <= 8'd0; 11'd187: q <= 8'd0; 11'd188: q <= 8'd0; 11'd189: q <= 8'd0; 11'd190: q <= 8'd0; 11'd191: q <= 8'd0;
      11'd192: q <= 8'd0; 11'd193: q <= 8'd0; 11'd194: q <= 8'd0; 11'd195: q <= 8'd0; 11'd196: q <= 8'd0; 11'd197: q <= 8'd0; 11'd198: q <= 8'd0; 11'd199: q <= 8'd0;
      11'd200: q <= 8'd0; 11'd201: q <= 8'd0; 11'd202: q <= 8'd0; 11'd203: q <= 8'd0; 11'd204: q <= 8'd0; 11'd205: q <= 8'd0; 11'd206: q <= 8'd0; 11'd207: q <= 8'd0;
      11'd208: q <= 8'd0; 11'd209: q <= 8'd0; 11'd210: q <= 8'd0; 11'd211: q <= 8'd0; 11'd212: q <= 8'd0; 11'd213: q <= 8'd0; 11'd214: q <= 8'd0; 11'd215: q <= 8'd0;
      11'd216: q <= 8'd0; 11'd217: q <= 8'd0; 11'd218: q <= 8'd0; 11'd219: q <= 8'd0; 11'd220: q <= 8'd0; 11'd221: q <= 8'd0; 11'd222: q <= 8'd0; 11'd223: q <= 8'd0;
      11'd224: q <= 8'd0; 11'd225: q <= 8'd0; 11'd226: q <= 8'd0; 11'd227: q <= 8'd0; 11'd228: q <= 8'd0; 11'd229: q <= 8'd0; 11'd230: q <= 8'd0; 11'd231: q <= 8'd0;
      11'd232: q <= 8'd0; 11'd233: q <= 8'd0; 11'd234: q <= 8'd0; 11'd235: q <= 8'd0; 11'd236: q <= 8'd0; 11'd237: q <= 8'd0; 11'd238: q <= 8'd0; 11'd239: q <= 8'd0;
      11'd240: q <= 8'd0; 11'd241: q <= 8'd0; 11'd242: q <= 8'd0; 11'd243: q <= 8'd0; 11'd244: q <= 8'd0; 11'd245: q <= 8'd0; 11'd246: q <= 8'd0; 11'd247: q <= 8'd0;
      11'd248: q <= 8'd0; 11'd249: q <= 8'd0; 11'd250: q <= 8'd0; 11'd251: q <= 8'd0; 11'd252: q <= 8'd0; 11'd253: q <= 8'd0; 11'd254: q <= 8'd0; 11'd255: q <= 8'd0;
      11'd256: q <= 8'd0; 11'd257: q <= 8'd255; 11'd258: q <= 8'd255; 11'd259: q <= 8'd255; 11'd260: q <= 8'd255; 11'd261: q <= 8'd255; 11'd262: q <= 8'd255; 11'd263: q <= 8'd255;
      11'd264: q <= 8'd255; 11'd265: q <= 8'd255; 11'd266: q <= 8'd255; 11'd267: q <= 8'd255; 11'd268: q <= 8'd255; 11'd269: q <= 8'd255; 11'd270: q <= 8'd255; 11'd271: q <= 8'd255;
      11'd272: q <= 8'd255; 11'd273: q <= 8'd255; 11'd274: q <= 8'd255; 11'd275: q <= 8'd255; 11'd276: q <= 8'd255; 11'd277: q <= 8'd255; 11'd278: q <= 8'd254; 11'd279: q <= 8'd254;
      11'd280: q <= 8'd254; 11'd281: q <= 8'd254; 11'd282: q <= 8'd254; 11'd283: q <= 8'd254; 11'd284: q <= 8'd254; 11'd285: q <= 8'd254; 11'd286: q <= 8'd254; 11'd287: q <= 8'd254;
      11'd288: q <= 8'd254; 11'd289: q <= 8'd254; 11'd290: q <= 8'd254; 11'd291: q <= 8'd254; 11'd292: q <= 8'd254; 11'd293: q <= 8'd254; 11'd294: q <= 8'd254; 11'd295: q <= 8'd254;
      11'd296: q <= 8'd254; 11'd297: q <= 8'd254; 11'd298: q <= 8'd254; 11'd299: q <= 8'd254; 11'd300: q <= 8'd253; 11'd301: q <= 8'd253; 11'd302: q <= 8'd253; 11'd303: q <= 8'd253;
      11'd304: q <= 8'd253; 11'd305: q <= 8'd253; 11'd306: q <= 8'd253; 11'd307: q <= 8'd253; 11'd308: q <= 8'd253; 11'd309: q <= 8'd253; 11'd310: q <= 8'd253; 11'd311: q <= 8'd253;
      11'd312: q <= 8'd253; 11'd313: q <= 8'd253; 11'd314: q <= 8'd253; 11'd315: q <= 8'd253; 11'd316: q <= 8'd253; 11'd317: q <= 8'd253; 11'd318: q <= 8'd253; 11'd319: q <= 8'd253;
      11'd320: q <= 8'd253; 11'd321: q <= 8'd253; 11'd322: q <= 8'd252; 11'd323: q <= 8'd252; 11'd324: q <= 8'd252; 11'd325: q <= 8'd252; 11'd326: q <= 8'd252; 11'd327: q <= 8'd252;
      11'd328: q <= 8'd252; 11'd329: q <= 8'd252; 11'd330: q <= 8'd252; 11'd331: q <= 8'd252; 11'd332: q <= 8'd252; 11'd333: q <= 8'd252; 11'd334: q <= 8'd252; 11'd335: q <= 8'd252;
      11'd336: q <= 8'd252; 11'd337: q <= 8'd252; 11'd338: q <= 8'd252; 11'd339: q <= 8'd252; 11'd340: q <= 8'd252; 11'd341: q <= 8'd252; 11'd342: q <= 8'd252; 11'd343: q <= 8'd252;
      11'd344: q <= 8'd251; 11'd345: q <= 8'd251; 11'd346: q <= 8'd251; 11'd347: q <= 8'd251; 11'd348: q <= 8'd251; 11'd349: q <= 8'd251; 11'd350: q <= 8'd251; 11'd351: q <= 8'd251;
      11'd352: q <= 8'd251; 11'd353: q <= 8'd251; 11'd354: q <= 8'd251; 11'd355: q <= 8'd251; 11'd356: q <= 8'd251; 11'd357: q <= 8'd251; 11'd358: q <= 8'd251; 11'd359: q <= 8'd251;
      11'd360: q <= 8'd251; 11'd361: q <= 8'd251; 11'd362: q <= 8'd251; 11'd363: q <= 8'd251; 11'd364: q <= 8'd251; 11'd365: q <= 8'd251; 11'd366: q <= 8'd250; 11'd367: q <= 8'd250;
      11'd368: q <= 8'd250; 11'd369: q <= 8'd250; 11'd370: q <= 8'd250; 11'd371: q <= 8'd250; 11'd372: q <= 8'd250; 11'd373: q <= 8'd250; 11'd374: q <= 8'd250; 11'd375: q <= 8'd250;
      11'd376: q <= 8'd250; 11'd377: q <= 8'd250; 11'd378: q <= 8'd250; 11'd379: q <= 8'd250; 11'd380: q <= 8'd250; 11'd381: q <= 8'd250; 11'd382: q <= 8'd250; 11'd383: q <= 8'd250;
      11'd384: q <= 8'd250; 11'd385: q <= 8'd250; 11'd386: q <= 8'd250; 11'd387: q <= 8'd250; 11'd388: q <= 8'd249; 11'd389: q <= 8'd249; 11'd390: q <= 8'd249; 11'd391: q <= 8'd249;
      11'd392: q <= 8'd249; 11'd393: q <= 8'd249; 11'd394: q <= 8'd249; 11'd395: q <= 8'd249; 11'd396: q <= 8'd249; 11'd397: q <= 8'd249; 11'd398: q <= 8'd249; 11'd399: q <= 8'd249;
      11'd400: q <= 8'd249; 11'd401: q <= 8'd249; 11'd402: q <= 8'd249; 11'd403: q <= 8'd249; 11'd404: q <= 8'd249; 11'd405: q <= 8'd249; 11'd406: q <= 8'd249; 11'd407: q <= 8'd249;
      11'd408: q <= 8'd249; 11'd409: q <= 8'd249; 11'd410: q <= 8'd249; 11'd411: q <= 8'd248; 11'd412: q <= 8'd248; 11'd413: q <= 8'd248; 11'd414: q <= 8'd248; 11'd415: q <= 8'd248;
      11'd416: q <= 8'd248; 11'd417: q <= 8'd248; 11'd418: q <= 8'd248; 11'd419: q <= 8'd248; 11'd420: q <= 8'd248; 11'd421: q <= 8'd248; 11'd422: q <= 8'd248; 11'd423: q <= 8'd248;
      11'd424: q <= 8'd248; 11'd425: q <= 8'd248; 11'd426: q <= 8'd248; 11'd427: q <= 8'd248; 11'd428: q <= 8'd248; 11'd429: q <= 8'd248; 11'd430: q <= 8'd248; 11'd431: q <= 8'd248;
      11'd432: q <= 8'd248; 11'd433: q <= 8'd247; 11'd434: q <= 8'd247; 11'd435: q <= 8'd247; 11'd436: q <= 8'd247; 11'd437: q <= 8'd247; 11'd438: q <= 8'd247; 11'd439: q <= 8'd247;
      11'd440: q <= 8'd247; 11'd441: q <= 8'd247; 11'd442: q <= 8'd247; 11'd443: q <= 8'd247; 11'd444: q <= 8'd247; 11'd445: q <= 8'd247; 11'd446: q <= 8'd247; 11'd447: q <= 8'd247;
      11'd448: q <= 8'd247; 11'd449: q <= 8'd247; 11'd450: q <= 8'd247; 11'd451: q <= 8'd247; 11'd452: q <= 8'd247; 11'd453: q <= 8'd247; 11'd454: q <= 8'd247; 11'd455: q <= 8'd246;
      11'd456: q <= 8'd246; 11'd457: q <= 8'd246; 11'd458: q <= 8'd246; 11'd459: q <= 8'd246; 11'd460: q <= 8'd246; 11'd461: q <= 8'd246; 11'd462: q <= 8'd246; 11'd463: q <= 8'd246;
      11'd464: q <= 8'd246; 11'd465: q <= 8'd246; 11'd466: q <= 8'd246; 11'd467: q <= 8'd246; 11'd468: q <= 8'd246; 11'd469: q <= 8'd246; 11'd470: q <= 8'd246; 11'd471: q <= 8'd246;
      11'd472: q <= 8'd246; 11'd473: q <= 8'd246; 11'd474: q <= 8'd246; 11'd475: q <= 8'd246; 11'd476: q <= 8'd246; 11'd477: q <= 8'd246; 11'd478: q <= 8'd245; 11'd479: q <= 8'd245;
      11'd480: q <= 8'd245; 11'd481: q <= 8'd245; 11'd482: q <= 8'd245; 11'd483: q <= 8'd245; 11'd484: q <= 8'd245; 11'd485: q <= 8'd245; 11'd486: q <= 8'd245; 11'd487: q <= 8'd245;
      11'd488: q <= 8'd245; 11'd489: q <= 8'd245; 11'd490: q <= 8'd245; 11'd491: q <= 8'd245; 11'd492: q <= 8'd245; 11'd493: q <= 8'd245; 11'd494: q <= 8'd245; 11'd495: q <= 8'd245;
      11'd496: q <= 8'd245; 11'd497: q <= 8'd245; 11'd498: q <= 8'd245; 11'd499: q <= 8'd245; 11'd500: q <= 8'd245; 11'd501: q <= 8'd244; 11'd502: q <= 8'd244; 11'd503: q <= 8'd244;
      11'd504: q <= 8'd244; 11'd505: q <= 8'd244; 11'd506: q <= 8'd244; 11'd507: q <= 8'd244; 11'd508: q <= 8'd244; 11'd509: q <= 8'd244; 11'd510: q <= 8'd244; 11'd511: q <= 8'd244;
      11'd512: q <= 8'd0; 11'd513: q <= 8'd255; 11'd514: q <= 8'd255; 11'd515: q <= 8'd255; 11'd516: q <= 8'd255; 11'd517: q <= 8'd255; 11'd518: q <= 8'd255; 11'd519: q <= 8'd255;
      11'd520: q <= 8'd255; 11'd521: q <= 8'd255; 11'd522: q <= 8'd255; 11'd523: q <= 8'd254; 11'd524: q <= 8'd254; 11'd525: q <= 8'd254; 11'd526: q <= 8'd254; 11'd527: q <= 8'd254;
      11'd528: q <= 8'd254; 11'd529: q <= 8'd254; 11'd530: q <= 8'd254; 11'd531: q <= 8'd254; 11'd532: q <= 8'd254; 11'd533: q <= 8'd254; 11'd534: q <= 8'd253; 11'd535: q <= 8'd253;
      11'd536: q <= 8'd253; 11'd537: q <= 8'd253; 11'd538: q <= 8'd253; 11'd539: q <= 8'd253; 11'd540: q <= 8'd253; 11'd541: q <= 8'd253; 11'd542: q <= 8'd253; 11'd543: q <= 8'd253;
      11'd544: q <= 8'd253; 11'd545: q <= 8'd252; 11'd546: q <= 8'd252; 11'd547: q <= 8'd252; 11'd548: q <= 8'd252; 11'd549: q <= 8'd252; 11'd550: q <= 8'd252; 11'd551: q <= 8'd252;
      11'd552: q <= 8'd252; 11'd553: q <= 8'd252; 11'd554: q <= 8'd252; 11'd555: q <= 8'd252; 11'd556: q <= 8'd251; 11'd557: q <= 8'd251; 11'd558: q <= 8'd251; 11'd559: q <= 8'd251;
      11'd560: q <= 8'd251; 11'd561: q <= 8'd251; 11'd562: q <= 8'd251; 11'd563: q <= 8'd251; 11'd564: q <= 8'd251; 11'd565: q <= 8'd251; 11'd566: q <= 8'd251; 11'd567: q <= 8'd250;
      11'd568: q <= 8'd250; 11'd569: q <= 8'd250; 11'd570: q <= 8'd250; 11'd571: q <= 8'd250; 11'd572: q <= 8'd250; 11'd573: q <= 8'd250; 11'd574: q <= 8'd250; 11'd575: q <= 8'd250;
      11'd576: q <= 8'd250; 11'd577: q <= 8'd250; 11'd578: q <= 8'd249; 11'd579: q <= 8'd249; 11'd580: q <= 8'd249; 11'd581: q <= 8'd249; 11'd582: q <= 8'd249; 11'd583: q <= 8'd249;
      11'd584: q <= 8'd249; 11'd585: q <= 8'd249; 11'd586: q <= 8'd249; 11'd587: q <= 8'd249; 11'd588: q <= 8'd249; 11'd589: q <= 8'd249; 11'd590: q <= 8'd248; 11'd591: q <= 8'd248;
      11'd592: q <= 8'd248; 11'd593: q <= 8'd248; 11'd594: q <= 8'd248; 11'd595: q <= 8'd248; 11'd596: q <= 8'd248; 11'd597: q <= 8'd248; 11'd598: q <= 8'd248; 11'd599: q <= 8'd248;
      11'd600: q <= 8'd248; 11'd601: q <= 8'd247; 11'd602: q <= 8'd247; 11'd603: q <= 8'd247; 11'd604: q <= 8'd247; 11'd605: q <= 8'd247; 11'd606: q <= 8'd247; 11'd607: q <= 8'd247;
      11'd608: q <= 8'd247; 11'd609: q <= 8'd247; 11'd610: q <= 8'd247; 11'd611: q <= 8'd247; 11'd612: q <= 8'd246; 11'd613: q <= 8'd246; 11'd614: q <= 8'd246; 11'd615: q <= 8'd246;
      11'd616: q <= 8'd246; 11'd617: q <= 8'd246; 11'd618: q <= 8'd246; 11'd619: q <= 8'd246; 11'd620: q <= 8'd246; 11'd621: q <= 8'd246; 11'd622: q <= 8'd246; 11'd623: q <= 8'd245;
      11'd624: q <= 8'd245; 11'd625: q <= 8'd245; 11'd626: q <= 8'd245; 11'd627: q <= 8'd245; 11'd628: q <= 8'd245; 11'd629: q <= 8'd245; 11'd630: q <= 8'd245; 11'd631: q <= 8'd245;
      11'd632: q <= 8'd245; 11'd633: q <= 8'd245; 11'd634: q <= 8'd245; 11'd635: q <= 8'd244; 11'd636: q <= 8'd244; 11'd637: q <= 8'd244; 11'd638: q <= 8'd244; 11'd639: q <= 8'd244;
      11'd640: q <= 8'd244; 11'd641: q <= 8'd244; 11'd642: q <= 8'd244; 11'd643: q <= 8'd244; 11'd644: q <= 8'd244; 11'd645: q <= 8'd244; 11'd646: q <= 8'd243; 11'd647: q <= 8'd243;
      11'd648: q <= 8'd243; 11'd649: q <= 8'd243; 11'd650: q <= 8'd243; 11'd651: q <= 8'd243; 11'd652: q <= 8'd243; 11'd653: q <= 8'd243; 11'd654: q <= 8'd243; 11'd655: q <= 8'd243;
      11'd656: q <= 8'd243; 11'd657: q <= 8'd242; 11'd658: q <= 8'd242; 11'd659: q <= 8'd242; 11'd660: q <= 8'd242; 11'd661: q <= 8'd242; 11'd662: q <= 8'd242; 11'd663: q <= 8'd242;
      11'd664: q <= 8'd242; 11'd665: q <= 8'd242; 11'd666: q <= 8'd242; 11'd667: q <= 8'd242; 11'd668: q <= 8'd242; 11'd669: q <= 8'd241; 11'd670: q <= 8'd241; 11'd671: q <= 8'd241;
      11'd672: q <= 8'd241; 11'd673: q <= 8'd241; 11'd674: q <= 8'd241; 11'd675: q <= 8'd241; 11'd676: q <= 8'd241; 11'd677: q <= 8'd241; 11'd678: q <= 8'd241; 11'd679: q <= 8'd241;
      11'd680: q <= 8'd240; 11'd681: q <= 8'd240; 11'd682: q <= 8'd240; 11'd683: q <= 8'd240; 11'd684: q <= 8'd240; 11'd685: q <= 8'd240; 11'd686: q <= 8'd240; 11'd687: q <= 8'd240;
      11'd688: q <= 8'd240; 11'd689: q <= 8'd240; 11'd690: q <= 8'd240; 11'd691: q <= 8'd240; 11'd692: q <= 8'd239; 11'd693: q <= 8'd239; 11'd694: q <= 8'd239; 11'd695: q <= 8'd239;
      11'd696: q <= 8'd239; 11'd697: q <= 8'd239; 11'd698: q <= 8'd239; 11'd699: q <= 8'd239; 11'd700: q <= 8'd239; 11'd701: q <= 8'd239; 11'd702: q <= 8'd239; 11'd703: q <= 8'd238;
      11'd704: q <= 8'd238; 11'd705: q <= 8'd238; 11'd706: q <= 8'd238; 11'd707: q <= 8'd238; 11'd708: q <= 8'd238; 11'd709: q <= 8'd238; 11'd710: q <= 8'd238; 11'd711: q <= 8'd238;
      11'd712: q <= 8'd238; 11'd713: q <= 8'd238; 11'd714: q <= 8'd238; 11'd715: q <= 8'd237; 11'd716: q <= 8'd237; 11'd717: q <= 8'd237; 11'd718: q <= 8'd237; 11'd719: q <= 8'd237;
      11'd720: q <= 8'd237; 11'd721: q <= 8'd237; 11'd722: q <= 8'd237; 11'd723: q <= 8'd237; 11'd724: q <= 8'd237; 11'd725: q <= 8'd237; 11'd726: q <= 8'd237; 11'd727: q <= 8'd236;
      11'd728: q <= 8'd236; 11'd729: q <= 8'd236; 11'd730: q <= 8'd236; 11'd731: q <= 8'd236; 11'd732: q <= 8'd236; 11'd733: q <= 8'd236; 11'd734: q <= 8'd236; 11'd735: q <= 8'd236;
      11'd736: q <= 8'd236; 11'd737: q <= 8'd236; 11'd738: q <= 8'd236; 11'd739: q <= 8'd235; 11'd740: q <= 8'd235; 11'd741: q <= 8'd235; 11'd742: q <= 8'd235; 11'd743: q <= 8'd235;
      11'd744: q <= 8'd235; 11'd745: q <= 8'd235; 11'd746: q <= 8'd235; 11'd747: q <= 8'd235; 11'd748: q <= 8'd235; 11'd749: q <= 8'd235; 11'd750: q <= 8'd234; 11'd751: q <= 8'd234;
      11'd752: q <= 8'd234; 11'd753: q <= 8'd234; 11'd754: q <= 8'd234; 11'd755: q <= 8'd234; 11'd756: q <= 8'd234; 11'd757: q <= 8'd234; 11'd758: q <= 8'd234; 11'd759: q <= 8'd234;
      11'd760: q <= 8'd234; 11'd761: q <= 8'd234; 11'd762: q <= 8'd233; 11'd763: q <= 8'd233; 11'd764: q <= 8'd233; 11'd765: q <= 8'd233; 11'd766: q <= 8'd233; 11'd767: q <= 8'd233;
      11'd768: q <= 8'd0; 11'd769: q <= 8'd255; 11'd770: q <= 8'd255; 11'd771: q <= 8'd255; 11'd772: q <= 8'd255; 11'd773: q <= 8'd255; 11'd774: q <= 8'd254; 11'd775: q <= 8'd254;
      11'd776: q <= 8'd254; 11'd777: q <= 8'd254; 11'd778: q <= 8'd254; 11'd779: q <= 8'd254; 11'd780: q <= 8'd253; 11'd781: q <= 8'd253; 11'd782: q <= 8'd253; 11'd783: q <= 8'd253;
      11'd784: q <= 8'd253; 11'd785: q <= 8'd253; 11'd786: q <= 8'd252; 11'd787: q <= 8'd252; 11'd788: q <= 8'd252; 11'd789: q <= 8'd252; 11'd790: q <= 8'd252; 11'd791: q <= 8'd252;
      11'd792: q <= 8'd251; 11'd793: q <= 8'd251; 11'd794: q <= 8'd251; 11'd795: q <= 8'd251; 11'd796: q <= 8'd251; 11'd797: q <= 8'd251; 11'd798: q <= 8'd250; 11'd799: q <= 8'd250;
      11'd800: q <= 8'd250; 11'd801: q <= 8'd250; 11'd802: q <= 8'd250; 11'd803: q <= 8'd250; 11'd804: q <= 8'd249; 11'd805: q <= 8'd249; 11'd806: q <= 8'd249; 11'd807: q <= 8'd249;
      11'd808: q <= 8'd249; 11'd809: q <= 8'd249; 11'd810: q <= 8'd248; 11'd811: q <= 8'd248; 11'd812: q <= 8'd248; 11'd813: q <= 8'd248; 11'd814: q <= 8'd248; 11'd815: q <= 8'd248;
      11'd816: q <= 8'd247; 11'd817: q <= 8'd247; 11'd818: q <= 8'd247; 11'd819: q <= 8'd247; 11'd820: q <= 8'd247; 11'd821: q <= 8'd247; 11'd822: q <= 8'd246; 11'd823: q <= 8'd246;
      11'd824: q <= 8'd246; 11'd825: q <= 8'd246; 11'd826: q <= 8'd246; 11'd827: q <= 8'd246; 11'd828: q <= 8'd245; 11'd829: q <= 8'd245; 11'd830: q <= 8'd245; 11'd831: q <= 8'd245;
      11'd832: q <= 8'd245; 11'd833: q <= 8'd245; 11'd834: q <= 8'd244; 11'd835: q <= 8'd244; 11'd836: q <= 8'd244; 11'd837: q <= 8'd244; 11'd838: q <= 8'd244; 11'd839: q <= 8'd244;
      11'd840: q <= 8'd243; 11'd841: q <= 8'd243; 11'd842: q <= 8'd243; 11'd843: q <= 8'd243; 11'd844: q <= 8'd243; 11'd845: q <= 8'd243; 11'd846: q <= 8'd242; 11'd847: q <= 8'd242;
      11'd848: q <= 8'd242; 11'd849: q <= 8'd242; 11'd850: q <= 8'd242; 11'd851: q <= 8'd242; 11'd852: q <= 8'd241; 11'd853: q <= 8'd241; 11'd854: q <= 8'd241; 11'd855: q <= 8'd241;
      11'd856: q <= 8'd241; 11'd857: q <= 8'd241; 11'd858: q <= 8'd240; 11'd859: q <= 8'd240; 11'd860: q <= 8'd240; 11'd861: q <= 8'd240; 11'd862: q <= 8'd240; 11'd863: q <= 8'd240;
      11'd864: q <= 8'd239; 11'd865: q <= 8'd239; 11'd866: q <= 8'd239; 11'd867: q <= 8'd239; 11'd868: q <= 8'd239; 11'd869: q <= 8'd239; 11'd870: q <= 8'd238; 11'd871: q <= 8'd238;
      11'd872: q <= 8'd238; 11'd873: q <= 8'd238; 11'd874: q <= 8'd238; 11'd875: q <= 8'd238; 11'd876: q <= 8'd238; 11'd877: q <= 8'd237; 11'd878: q <= 8'd237; 11'd879: q <= 8'd237;
      11'd880: q <= 8'd237; 11'd881: q <= 8'd237; 11'd882: q <= 8'd237; 11'd883: q <= 8'd236; 11'd884: q <= 8'd236; 11'd885: q <= 8'd236; 11'd886: q <= 8'd236; 11'd887: q <= 8'd236;
      11'd888: q <= 8'd236; 11'd889: q <= 8'd235; 11'd890: q <= 8'd235; 11'd891: q <= 8'd235; 11'd892: q <= 8'd235; 11'd893: q <= 8'd235; 11'd894: q <= 8'd235; 11'd895: q <= 8'd234;
      11'd896: q <= 8'd234; 11'd897: q <= 8'd234; 11'd898: q <= 8'd234; 11'd899: q <= 8'd234; 11'd900: q <= 8'd234; 11'd901: q <= 8'd234; 11'd902: q <= 8'd233; 11'd903: q <= 8'd233;
      11'd904: q <= 8'd233; 11'd905: q <= 8'd233; 11'd906: q <= 8'd233; 11'd907: q <= 8'd233; 11'd908: q <= 8'd232; 11'd909: q <= 8'd232; 11'd910: q <= 8'd232; 11'd911: q <= 8'd232;
      11'd912: q <= 8'd232; 11'd913: q <= 8'd232; 11'd914: q <= 8'd231; 11'd915: q <= 8'd231; 11'd916: q <= 8'd231; 11'd917: q <= 8'd231; 11'd918: q <= 8'd231; 11'd919: q <= 8'd231;
      11'd920: q <= 8'd231; 11'd921: q <= 8'd230; 11'd922: q <= 8'd230; 11'd923: q <= 8'd230; 11'd924: q <= 8'd230; 11'd925: q <= 8'd230; 11'd926: q <= 8'd230; 11'd927: q <= 8'd229;
      11'd928: q <= 8'd229; 11'd929: q <= 8'd229; 11'd930: q <= 8'd229; 11'd931: q <= 8'd229; 11'd932: q <= 8'd229; 11'd933: q <= 8'd229; 11'd934: q <= 8'd228; 11'd935: q <= 8'd228;
      11'd936: q <= 8'd228; 11'd937: q <= 8'd228; 11'd938: q <= 8'd228; 11'd939: q <= 8'd228; 11'd940: q <= 8'd227; 11'd941: q <= 8'd227; 11'd942: q <= 8'd227; 11'd943: q <= 8'd227;
      11'd944: q <= 8'd227; 11'd945: q <= 8'd227; 11'd946: q <= 8'd227; 11'd947: q <= 8'd226; 11'd948: q <= 8'd226; 11'd949: q <= 8'd226; 11'd950: q <= 8'd226; 11'd951: q <= 8'd226;
      11'd952: q <= 8'd226; 11'd953: q <= 8'd225; 11'd954: q <= 8'd225; 11'd955: q <= 8'd225; 11'd956: q <= 8'd225; 11'd957: q <= 8'd225; 11'd958: q <= 8'd225; 11'd959: q <= 8'd225;
      11'd960: q <= 8'd224; 11'd961: q <= 8'd224; 11'd962: q <= 8'd224; 11'd963: q <= 8'd224; 11'd964: q <= 8'd224; 11'd965: q <= 8'd224; 11'd966: q <= 8'd223; 11'd967: q <= 8'd223;
      11'd968: q <= 8'd223; 11'd969: q <= 8'd223; 11'd970: q <= 8'd223; 11'd971: q <= 8'd223; 11'd972: q <= 8'd223; 11'd973: q <= 8'd222; 11'd974: q <= 8'd222; 11'd975: q <= 8'd222;
      11'd976: q <= 8'd222; 11'd977: q <= 8'd222; 11'd978: q <= 8'd222; 11'd979: q <= 8'd222; 11'd980: q <= 8'd221; 11'd981: q <= 8'd221; 11'd982: q <= 8'd221; 11'd983: q <= 8'd221;
      11'd984: q <= 8'd221; 11'd985: q <= 8'd221; 11'd986: q <= 8'd220; 11'd987: q <= 8'd220; 11'd988: q <= 8'd220; 11'd989: q <= 8'd220; 11'd990: q <= 8'd220; 11'd991: q <= 8'd220;
      11'd992: q <= 8'd220; 11'd993: q <= 8'd219; 11'd994: q <= 8'd219; 11'd995: q <= 8'd219; 11'd996: q <= 8'd219; 11'd997: q <= 8'd219; 11'd998: q <= 8'd219; 11'd999: q <= 8'd219;
      11'd1000: q <= 8'd218; 11'd1001: q <= 8'd218; 11'd1002: q <= 8'd218; 11'd1003: q <= 8'd218; 11'd1004: q <= 8'd218; 11'd1005: q <= 8'd218; 11'd1006: q <= 8'd218; 11'd1007: q <= 8'd217;
      11'd1008: q <= 8'd217; 11'd1009: q <= 8'd217; 11'd1010: q <= 8'd217; 11'd1011: q <= 8'd217; 11'd1012: q <= 8'd217; 11'd1013: q <= 8'd217; 11'd1014: q <= 8'd216; 11'd1015: q <= 8'd216;
      11'd1016: q <= 8'd216; 11'd1017: q <= 8'd216; 11'd1018: q <= 8'd216; 11'd1019: q <= 8'd216; 11'd1020: q <= 8'd215; 11'd1021: q <= 8'd215; 11'd1022: q <= 8'd215; 11'd1023: q <= 8'd215;
      11'd1024: q <= 8'd0; 11'd1025: q <= 8'd255; 11'd1026: q <= 8'd255; 11'd1027: q <= 8'd254; 11'd1028: q <= 8'd254; 11'd1029: q <= 8'd254; 11'd1030: q <= 8'd253; 11'd1031: q <= 8'd253;
      11'd1032: q <= 8'd253; 11'd1033: q <= 8'd252; 11'd1034: q <= 8'd252; 11'd1035: q <= 8'd252; 11'd1036: q <= 8'd251; 11'd1037: q <= 8'd251; 11'd1038: q <= 8'd251; 11'd1039: q <= 8'd250;
      11'd1040: q <= 8'd250; 11'd1041: q <= 8'd250; 11'd1042: q <= 8'd249; 11'd1043: q <= 8'd249; 11'd1044: q <= 8'd249; 11'd1045: q <= 8'd248; 11'd1046: q <= 8'd248; 11'd1047: q <= 8'd248;
      11'd1048: q <= 8'd247; 11'd1049: q <= 8'd247; 11'd1050: q <= 8'd247; 11'd1051: q <= 8'd246; 11'd1052: q <= 8'd246; 11'd1053: q <= 8'd246; 11'd1054: q <= 8'd245; 11'd1055: q <= 8'd245;
      11'd1056: q <= 8'd245; 11'd1057: q <= 8'd244; 11'd1058: q <= 8'd244; 11'd1059: q <= 8'd244; 11'd1060: q <= 8'd243; 11'd1061: q <= 8'd243; 11'd1062: q <= 8'd243; 11'd1063: q <= 8'd242;
      11'd1064: q <= 8'd242; 11'd1065: q <= 8'd242; 11'd1066: q <= 8'd241; 11'd1067: q <= 8'd241; 11'd1068: q <= 8'd241; 11'd1069: q <= 8'd240; 11'd1070: q <= 8'd240; 11'd1071: q <= 8'd240;
      11'd1072: q <= 8'd239; 11'd1073: q <= 8'd239; 11'd1074: q <= 8'd239; 11'd1075: q <= 8'd238; 11'd1076: q <= 8'd238; 11'd1077: q <= 8'd238; 11'd1078: q <= 8'd238; 11'd1079: q <= 8'd237;
      11'd1080: q <= 8'd237; 11'd1081: q <= 8'd237; 11'd1082: q <= 8'd236; 11'd1083: q <= 8'd236; 11'd1084: q <= 8'd236; 11'd1085: q <= 8'd235; 11'd1086: q <= 8'd235; 11'd1087: q <= 8'd235;
      11'd1088: q <= 8'd234; 11'd1089: q <= 8'd234; 11'd1090: q <= 8'd234; 11'd1091: q <= 8'd233; 11'd1092: q <= 8'd233; 11'd1093: q <= 8'd233; 11'd1094: q <= 8'd232; 11'd1095: q <= 8'd232;
      11'd1096: q <= 8'd232; 11'd1097: q <= 8'd231; 11'd1098: q <= 8'd231; 11'd1099: q <= 8'd231; 11'd1100: q <= 8'd231; 11'd1101: q <= 8'd230; 11'd1102: q <= 8'd230; 11'd1103: q <= 8'd230;
      11'd1104: q <= 8'd229; 11'd1105: q <= 8'd229; 11'd1106: q <= 8'd229; 11'd1107: q <= 8'd228; 11'd1108: q <= 8'd228; 11'd1109: q <= 8'd228; 11'd1110: q <= 8'd227; 11'd1111: q <= 8'd227;
      11'd1112: q <= 8'd227; 11'd1113: q <= 8'd227; 11'd1114: q <= 8'd226; 11'd1115: q <= 8'd226; 11'd1116: q <= 8'd226; 11'd1117: q <= 8'd225; 11'd1118: q <= 8'd225; 11'd1119: q <= 8'd225;
      11'd1120: q <= 8'd224; 11'd1121: q <= 8'd224; 11'd1122: q <= 8'd224; 11'd1123: q <= 8'd223; 11'd1124: q <= 8'd223; 11'd1125: q <= 8'd223; 11'd1126: q <= 8'd223; 11'd1127: q <= 8'd222;
      11'd1128: q <= 8'd222; 11'd1129: q <= 8'd222; 11'd1130: q <= 8'd221; 11'd1131: q <= 8'd221; 11'd1132: q <= 8'd221; 11'd1133: q <= 8'd220; 11'd1134: q <= 8'd220; 11'd1135: q <= 8'd220;
      11'd1136: q <= 8'd220; 11'd1137: q <= 8'd219; 11'd1138: q <= 8'd219; 11'd1139: q <= 8'd219; 11'd1140: q <= 8'd218; 11'd1141: q <= 8'd218; 11'd1142: q <= 8'd218; 11'd1143: q <= 8'd218;
      11'd1144: q <= 8'd217; 11'd1145: q <= 8'd217; 11'd1146: q <= 8'd217; 11'd1147: q <= 8'd216; 11'd1148: q <= 8'd216; 11'd1149: q <= 8'd216; 11'd1150: q <= 8'd215; 11'd1151: q <= 8'd215;
      11'd1152: q <= 8'd215; 11'd1153: q <= 8'd215; 11'd1154: q <= 8'd214; 11'd1155: q <= 8'd214; 11'd1156: q <= 8'd214; 11'd1157: q <= 8'd213; 11'd1158: q <= 8'd213; 11'd1159: q <= 8'd213;
      11'd1160: q <= 8'd213; 11'd1161: q <= 8'd212; 11'd1162: q <= 8'd212; 11'd1163: q <= 8'd212; 11'd1164: q <= 8'd211; 11'd1165: q <= 8'd211; 11'd1166: q <= 8'd211; 11'd1167: q <= 8'd211;
      11'd1168: q <= 8'd210; 11'd1169: q <= 8'd210; 11'd1170: q <= 8'd210; 11'd1171: q <= 8'd209; 11'd1172: q <= 8'd209; 11'd1173: q <= 8'd209; 11'd1174: q <= 8'd209; 11'd1175: q <= 8'd208;
      11'd1176: q <= 8'd208; 11'd1177: q <= 8'd208; 11'd1178: q <= 8'd207; 11'd1179: q <= 8'd207; 11'd1180: q <= 8'd207; 11'd1181: q <= 8'd207; 11'd1182: q <= 8'd206; 11'd1183: q <= 8'd206;
      11'd1184: q <= 8'd206; 11'd1185: q <= 8'd206; 11'd1186: q <= 8'd205; 11'd1187: q <= 8'd205; 11'd1188: q <= 8'd205; 11'd1189: q <= 8'd204; 11'd1190: q <= 8'd204; 11'd1191: q <= 8'd204;
      11'd1192: q <= 8'd204; 11'd1193: q <= 8'd203; 11'd1194: q <= 8'd203; 11'd1195: q <= 8'd203; 11'd1196: q <= 8'd202; 11'd1197: q <= 8'd202; 11'd1198: q <= 8'd202; 11'd1199: q <= 8'd202;
      11'd1200: q <= 8'd201; 11'd1201: q <= 8'd201; 11'd1202: q <= 8'd201; 11'd1203: q <= 8'd201; 11'd1204: q <= 8'd200; 11'd1205: q <= 8'd200; 11'd1206: q <= 8'd200; 11'd1207: q <= 8'd199;
      11'd1208: q <= 8'd199; 11'd1209: q <= 8'd199; 11'd1210: q <= 8'd199; 11'd1211: q <= 8'd198; 11'd1212: q <= 8'd198; 11'd1213: q <= 8'd198; 11'd1214: q <= 8'd198; 11'd1215: q <= 8'd197;
      11'd1216: q <= 8'd197; 11'd1217: q <= 8'd197; 11'd1218: q <= 8'd197; 11'd1219: q <= 8'd196; 11'd1220: q <= 8'd196; 11'd1221: q <= 8'd196; 11'd1222: q <= 8'd195; 11'd1223: q <= 8'd195;
      11'd1224: q <= 8'd195; 11'd1225: q <= 8'd195; 11'd1226: q <= 8'd194; 11'd1227: q <= 8'd194; 11'd1228: q <= 8'd194; 11'd1229: q <= 8'd194; 11'd1230: q <= 8'd193; 11'd1231: q <= 8'd193;
      11'd1232: q <= 8'd193; 11'd1233: q <= 8'd193; 11'd1234: q <= 8'd192; 11'd1235: q <= 8'd192; 11'd1236: q <= 8'd192; 11'd1237: q <= 8'd192; 11'd1238: q <= 8'd191; 11'd1239: q <= 8'd191;
      11'd1240: q <= 8'd191; 11'd1241: q <= 8'd191; 11'd1242: q <= 8'd190; 11'd1243: q <= 8'd190; 11'd1244: q <= 8'd190; 11'd1245: q <= 8'd189; 11'd1246: q <= 8'd189; 11'd1247: q <= 8'd189;
      11'd1248: q <= 8'd189; 11'd1249: q <= 8'd188; 11'd1250: q <= 8'd188; 11'd1251: q <= 8'd188; 11'd1252: q <= 8'd188; 11'd1253: q <= 8'd187; 11'd1254: q <= 8'd187; 11'd1255: q <= 8'd187;
      11'd1256: q <= 8'd187; 11'd1257: q <= 8'd186; 11'd1258: q <= 8'd186; 11'd1259: q <= 8'd186; 11'd1260: q <= 8'd186; 11'd1261: q <= 8'd185; 11'd1262: q <= 8'd185; 11'd1263: q <= 8'd185;
      11'd1264: q <= 8'd185; 11'd1265: q <= 8'd184; 11'd1266: q <= 8'd184; 11'd1267: q <= 8'd184; 11'd1268: q <= 8'd184; 11'd1269: q <= 8'd183; 11'd1270: q <= 8'd183; 11'd1271: q <= 8'd183;
      11'd1272: q <= 8'd183; 11'd1273: q <= 8'd182; 11'd1274: q <= 8'd182; 11'd1275: q <= 8'd182; 11'd1276: q <= 8'd182; 11'd1277: q <= 8'd181; 11'd1278: q <= 8'd181; 11'd1279: q <= 8'd181;
      11'd1280: q <= 8'd0; 11'd1281: q <= 8'd255; 11'd1282: q <= 8'd254; 11'd1283: q <= 8'd253; 11'd1284: q <= 8'd253; 11'd1285: q <= 8'd252; 11'd1286: q <= 8'd251; 11'd1287: q <= 8'd251;
      11'd1288: q <= 8'd250; 11'd1289: q <= 8'd249; 11'd1290: q <= 8'd249; 11'd1291: q <= 8'd248; 11'd1292: q <= 8'd247; 11'd1293: q <= 8'd247; 11'd1294: q <= 8'd246; 11'd1295: q <= 8'd245;
      11'd1296: q <= 8'd245; 11'd1297: q <= 8'd244; 11'd1298: q <= 8'd243; 11'd1299: q <= 8'd243; 11'd1300: q <= 8'd242; 11'd1301: q <= 8'd241; 11'd1302: q <= 8'd241; 11'd1303: q <= 8'd240;
      11'd1304: q <= 8'd239; 11'd1305: q <= 8'd239; 11'd1306: q <= 8'd238; 11'd1307: q <= 8'd238; 11'd1308: q <= 8'd237; 11'd1309: q <= 8'd236; 11'd1310: q <= 8'd236; 11'd1311: q <= 8'd235;
      11'd1312: q <= 8'd234; 11'd1313: q <= 8'd234; 11'd1314: q <= 8'd233; 11'd1315: q <= 8'd232; 11'd1316: q <= 8'd232; 11'd1317: q <= 8'd231; 11'd1318: q <= 8'd231; 11'd1319: q <= 8'd230;
      11'd1320: q <= 8'd229; 11'd1321: q <= 8'd229; 11'd1322: q <= 8'd228; 11'd1323: q <= 8'd227; 11'd1324: q <= 8'd227; 11'd1325: q <= 8'd226; 11'd1326: q <= 8'd226; 11'd1327: q <= 8'd225;
      11'd1328: q <= 8'd224; 11'd1329: q <= 8'd224; 11'd1330: q <= 8'd223; 11'd1331: q <= 8'd223; 11'd1332: q <= 8'd222; 11'd1333: q <= 8'd221; 11'd1334: q <= 8'd221; 11'd1335: q <= 8'd220;
      11'd1336: q <= 8'd220; 11'd1337: q <= 8'd219; 11'd1338: q <= 8'd218; 11'd1339: q <= 8'd218; 11'd1340: q <= 8'd217; 11'd1341: q <= 8'd217; 11'd1342: q <= 8'd216; 11'd1343: q <= 8'd215;
      11'd1344: q <= 8'd215; 11'd1345: q <= 8'd214; 11'd1346: q <= 8'd214; 11'd1347: q <= 8'd213; 11'd1348: q <= 8'd213; 11'd1349: q <= 8'd212; 11'd1350: q <= 8'd211; 11'd1351: q <= 8'd211;
      11'd1352: q <= 8'd210; 11'd1353: q <= 8'd210; 11'd1354: q <= 8'd209; 11'd1355: q <= 8'd209; 11'd1356: q <= 8'd208; 11'd1357: q <= 8'd207; 11'd1358: q <= 8'd207; 11'd1359: q <= 8'd206;
      11'd1360: q <= 8'd206; 11'd1361: q <= 8'd205; 11'd1362: q <= 8'd205; 11'd1363: q <= 8'd204; 11'd1364: q <= 8'd204; 11'd1365: q <= 8'd203; 11'd1366: q <= 8'd202; 11'd1367: q <= 8'd202;
      11'd1368: q <= 8'd201; 11'd1369: q <= 8'd201; 11'd1370: q <= 8'd200; 11'd1371: q <= 8'd200; 11'd1372: q <= 8'd199; 11'd1373: q <= 8'd199; 11'd1374: q <= 8'd198; 11'd1375: q <= 8'd198;
      11'd1376: q <= 8'd197; 11'd1377: q <= 8'd197; 11'd1378: q <= 8'd196; 11'd1379: q <= 8'd195; 11'd1380: q <= 8'd195; 11'd1381: q <= 8'd194; 11'd1382: q <= 8'd194; 11'd1383: q <= 8'd193;
      11'd1384: q <= 8'd193; 11'd1385: q <= 8'd192; 11'd1386: q <= 8'd192; 11'd1387: q <= 8'd191; 11'd1388: q <= 8'd191; 11'd1389: q <= 8'd190; 11'd1390: q <= 8'd190; 11'd1391: q <= 8'd189;
      11'd1392: q <= 8'd189; 11'd1393: q <= 8'd188; 11'd1394: q <= 8'd188; 11'd1395: q <= 8'd187; 11'd1396: q <= 8'd187; 11'd1397: q <= 8'd186; 11'd1398: q <= 8'd186; 11'd1399: q <= 8'd185;
      11'd1400: q <= 8'd185; 11'd1401: q <= 8'd184; 11'd1402: q <= 8'd184; 11'd1403: q <= 8'd183; 11'd1404: q <= 8'd183; 11'd1405: q <= 8'd182; 11'd1406: q <= 8'd182; 11'd1407: q <= 8'd181;
      11'd1408: q <= 8'd181; 11'd1409: q <= 8'd180; 11'd1410: q <= 8'd180; 11'd1411: q <= 8'd179; 11'd1412: q <= 8'd179; 11'd1413: q <= 8'd178; 11'd1414: q <= 8'd178; 11'd1415: q <= 8'd177;
      11'd1416: q <= 8'd177; 11'd1417: q <= 8'd176; 11'd1418: q <= 8'd176; 11'd1419: q <= 8'd175; 11'd1420: q <= 8'd175; 11'd1421: q <= 8'd174; 11'd1422: q <= 8'd174; 11'd1423: q <= 8'd174;
      11'd1424: q <= 8'd173; 11'd1425: q <= 8'd173; 11'd1426: q <= 8'd172; 11'd1427: q <= 8'd172; 11'd1428: q <= 8'd171; 11'd1429: q <= 8'd171; 11'd1430: q <= 8'd170; 11'd1431: q <= 8'd170;
      11'd1432: q <= 8'd169; 11'd1433: q <= 8'd169; 11'd1434: q <= 8'd168; 11'd1435: q <= 8'd168; 11'd1436: q <= 8'd168; 11'd1437: q <= 8'd167; 11'd1438: q <= 8'd167; 11'd1439: q <= 8'd166;
      11'd1440: q <= 8'd166; 11'd1441: q <= 8'd165; 11'd1442: q <= 8'd165; 11'd1443: q <= 8'd164; 11'd1444: q <= 8'd164; 11'd1445: q <= 8'd164; 11'd1446: q <= 8'd163; 11'd1447: q <= 8'd163;
      11'd1448: q <= 8'd162; 11'd1449: q <= 8'd162; 11'd1450: q <= 8'd161; 11'd1451: q <= 8'd161; 11'd1452: q <= 8'd160; 11'd1453: q <= 8'd160; 11'd1454: q <= 8'd160; 11'd1455: q <= 8'd159;
      11'd1456: q <= 8'd159; 11'd1457: q <= 8'd158; 11'd1458: q <= 8'd158; 11'd1459: q <= 8'd157; 11'd1460: q <= 8'd157; 11'd1461: q <= 8'd157; 11'd1462: q <= 8'd156; 11'd1463: q <= 8'd156;
      11'd1464: q <= 8'd155; 11'd1465: q <= 8'd155; 11'd1466: q <= 8'd154; 11'd1467: q <= 8'd154; 11'd1468: q <= 8'd154; 11'd1469: q <= 8'd153; 11'd1470: q <= 8'd153; 11'd1471: q <= 8'd152;
      11'd1472: q <= 8'd152; 11'd1473: q <= 8'd152; 11'd1474: q <= 8'd151; 11'd1475: q <= 8'd151; 11'd1476: q <= 8'd150; 11'd1477: q <= 8'd150; 11'd1478: q <= 8'd150; 11'd1479: q <= 8'd149;
      11'd1480: q <= 8'd149; 11'd1481: q <= 8'd148; 11'd1482: q <= 8'd148; 11'd1483: q <= 8'd148; 11'd1484: q <= 8'd147; 11'd1485: q <= 8'd147; 11'd1486: q <= 8'd146; 11'd1487: q <= 8'd146;
      11'd1488: q <= 8'd146; 11'd1489: q <= 8'd145; 11'd1490: q <= 8'd145; 11'd1491: q <= 8'd144; 11'd1492: q <= 8'd144; 11'd1493: q <= 8'd144; 11'd1494: q <= 8'd143; 11'd1495: q <= 8'd143;
      11'd1496: q <= 8'd142; 11'd1497: q <= 8'd142; 11'd1498: q <= 8'd142; 11'd1499: q <= 8'd141; 11'd1500: q <= 8'd141; 11'd1501: q <= 8'd141; 11'd1502: q <= 8'd140; 11'd1503: q <= 8'd140;
      11'd1504: q <= 8'd139; 11'd1505: q <= 8'd139; 11'd1506: q <= 8'd139; 11'd1507: q <= 8'd138; 11'd1508: q <= 8'd138; 11'd1509: q <= 8'd138; 11'd1510: q <= 8'd137; 11'd1511: q <= 8'd137;
      11'd1512: q <= 8'd136; 11'd1513: q <= 8'd136; 11'd1514: q <= 8'd136; 11'd1515: q <= 8'd135; 11'd1516: q <= 8'd135; 11'd1517: q <= 8'd135; 11'd1518: q <= 8'd134; 11'd1519: q <= 8'd134;
      11'd1520: q <= 8'd133; 11'd1521: q <= 8'd133; 11'd1522: q <= 8'd133; 11'd1523: q <= 8'd132; 11'd1524: q <= 8'd132; 11'd1525: q <= 8'd132; 11'd1526: q <= 8'd131; 11'd1527: q <= 8'd131;
      11'd1528: q <= 8'd131; 11'd1529: q <= 8'd130; 11'd1530: q <= 8'd130; 11'd1531: q <= 8'd130; 11'd1532: q <= 8'd129; 11'd1533: q <= 8'd129; 11'd1534: q <= 8'd128; 11'd1535: q <= 8'd128;
      11'd1536: q <= 8'd0; 11'd1537: q <= 8'd254; 11'd1538: q <= 8'd253; 11'd1539: q <= 8'd251; 11'd1540: q <= 8'd250; 11'd1541: q <= 8'd249; 11'd1542: q <= 8'd247; 11'd1543: q <= 8'd246;
      11'd1544: q <= 8'd245; 11'd1545: q <= 8'd243; 11'd1546: q <= 8'd242; 11'd1547: q <= 8'd241; 11'd1548: q <= 8'd239; 11'd1549: q <= 8'd238; 11'd1550: q <= 8'd237; 11'd1551: q <= 8'd236;
      11'd1552: q <= 8'd234; 11'd1553: q <= 8'd233; 11'd1554: q <= 8'd232; 11'd1555: q <= 8'd231; 11'd1556: q <= 8'd229; 11'd1557: q <= 8'd228; 11'd1558: q <= 8'd227; 11'd1559: q <= 8'd226;
      11'd1560: q <= 8'd224; 11'd1561: q <= 8'd223; 11'd1562: q <= 8'd222; 11'd1563: q <= 8'd221; 11'd1564: q <= 8'd220; 11'd1565: q <= 8'd218; 11'd1566: q <= 8'd217; 11'd1567: q <= 8'd216;
      11'd1568: q <= 8'd215; 11'd1569: q <= 8'd214; 11'd1570: q <= 8'd213; 11'd1571: q <= 8'd211; 11'd1572: q <= 8'd210; 11'd1573: q <= 8'd209; 11'd1574: q <= 8'd208; 11'd1575: q <= 8'd207;
      11'd1576: q <= 8'd206; 11'd1577: q <= 8'd205; 11'd1578: q <= 8'd204; 11'd1579: q <= 8'd202; 11'd1580: q <= 8'd201; 11'd1581: q <= 8'd200; 11'd1582: q <= 8'd199; 11'd1583: q <= 8'd198;
      11'd1584: q <= 8'd197; 11'd1585: q <= 8'd196; 11'd1586: q <= 8'd195; 11'd1587: q <= 8'd194; 11'd1588: q <= 8'd193; 11'd1589: q <= 8'd192; 11'd1590: q <= 8'd191; 11'd1591: q <= 8'd190;
      11'd1592: q <= 8'd189; 11'd1593: q <= 8'd188; 11'd1594: q <= 8'd187; 11'd1595: q <= 8'd186; 11'd1596: q <= 8'd185; 11'd1597: q <= 8'd184; 11'd1598: q <= 8'd183; 11'd1599: q <= 8'd182;
      11'd1600: q <= 8'd181; 11'd1601: q <= 8'd180; 11'd1602: q <= 8'd179; 11'd1603: q <= 8'd178; 11'd1604: q <= 8'd177; 11'd1605: q <= 8'd176; 11'd1606: q <= 8'd175; 11'd1607: q <= 8'd174;
      11'd1608: q <= 8'd173; 11'd1609: q <= 8'd172; 11'd1610: q <= 8'd171; 11'd1611: q <= 8'd170; 11'd1612: q <= 8'd169; 11'd1613: q <= 8'd168; 11'd1614: q <= 8'd168; 11'd1615: q <= 8'd167;
      11'd1616: q <= 8'd166; 11'd1617: q <= 8'd165; 11'd1618: q <= 8'd164; 11'd1619: q <= 8'd163; 11'd1620: q <= 8'd162; 11'd1621: q <= 8'd161; 11'd1622: q <= 8'd160; 11'd1623: q <= 8'd160;
      11'd1624: q <= 8'd159; 11'd1625: q <= 8'd158; 11'd1626: q <= 8'd157; 11'd1627: q <= 8'd156; 11'd1628: q <= 8'd155; 11'd1629: q <= 8'd154; 11'd1630: q <= 8'd154; 11'd1631: q <= 8'd153;
      11'd1632: q <= 8'd152; 11'd1633: q <= 8'd151; 11'd1634: q <= 8'd150; 11'd1635: q <= 8'd150; 11'd1636: q <= 8'd149; 11'd1637: q <= 8'd148; 11'd1638: q <= 8'd147; 11'd1639: q <= 8'd146;
      11'd1640: q <= 8'd146; 11'd1641: q <= 8'd145; 11'd1642: q <= 8'd144; 11'd1643: q <= 8'd143; 11'd1644: q <= 8'd142; 11'd1645: q <= 8'd142; 11'd1646: q <= 8'd141; 11'd1647: q <= 8'd140;
      11'd1648: q <= 8'd139; 11'd1649: q <= 8'd139; 11'd1650: q <= 8'd138; 11'd1651: q <= 8'd137; 11'd1652: q <= 8'd136; 11'd1653: q <= 8'd136; 11'd1654: q <= 8'd135; 11'd1655: q <= 8'd134;
      11'd1656: q <= 8'd133; 11'd1657: q <= 8'd133; 11'd1658: q <= 8'd132; 11'd1659: q <= 8'd131; 11'd1660: q <= 8'd131; 11'd1661: q <= 8'd130; 11'd1662: q <= 8'd129; 11'd1663: q <= 8'd128;
      11'd1664: q <= 8'd128; 11'd1665: q <= 8'd127; 11'd1666: q <= 8'd126; 11'd1667: q <= 8'd126; 11'd1668: q <= 8'd125; 11'd1669: q <= 8'd124; 11'd1670: q <= 8'd124; 11'd1671: q <= 8'd123;
      11'd1672: q <= 8'd122; 11'd1673: q <= 8'd122; 11'd1674: q <= 8'd121; 11'd1675: q <= 8'd120; 11'd1676: q <= 8'd120; 11'd1677: q <= 8'd119; 11'd1678: q <= 8'd118; 11'd1679: q <= 8'd118;
      11'd1680: q <= 8'd117; 11'd1681: q <= 8'd117; 11'd1682: q <= 8'd116; 11'd1683: q <= 8'd115; 11'd1684: q <= 8'd115; 11'd1685: q <= 8'd114; 11'd1686: q <= 8'd113; 11'd1687: q <= 8'd113;
      11'd1688: q <= 8'd112; 11'd1689: q <= 8'd112; 11'd1690: q <= 8'd111; 11'd1691: q <= 8'd110; 11'd1692: q <= 8'd110; 11'd1693: q <= 8'd109; 11'd1694: q <= 8'd109; 11'd1695: q <= 8'd108;
      11'd1696: q <= 8'd107; 11'd1697: q <= 8'd107; 11'd1698: q <= 8'd106; 11'd1699: q <= 8'd106; 11'd1700: q <= 8'd105; 11'd1701: q <= 8'd105; 11'd1702: q <= 8'd104; 11'd1703: q <= 8'd103;
      11'd1704: q <= 8'd103; 11'd1705: q <= 8'd102; 11'd1706: q <= 8'd102; 11'd1707: q <= 8'd101; 11'd1708: q <= 8'd101; 11'd1709: q <= 8'd100; 11'd1710: q <= 8'd100; 11'd1711: q <= 8'd99;
      11'd1712: q <= 8'd99; 11'd1713: q <= 8'd98; 11'd1714: q <= 8'd97; 11'd1715: q <= 8'd97; 11'd1716: q <= 8'd96; 11'd1717: q <= 8'd96; 11'd1718: q <= 8'd95; 11'd1719: q <= 8'd95;
      11'd1720: q <= 8'd94; 11'd1721: q <= 8'd94; 11'd1722: q <= 8'd93; 11'd1723: q <= 8'd93; 11'd1724: q <= 8'd92; 11'd1725: q <= 8'd92; 11'd1726: q <= 8'd91; 11'd1727: q <= 8'd91;
      11'd1728: q <= 8'd90; 11'd1729: q <= 8'd90; 11'd1730: q <= 8'd89; 11'd1731: q <= 8'd89; 11'd1732: q <= 8'd88; 11'd1733: q <= 8'd88; 11'd1734: q <= 8'd87; 11'd1735: q <= 8'd87;
      11'd1736: q <= 8'd86; 11'd1737: q <= 8'd86; 11'd1738: q <= 8'd86; 11'd1739: q <= 8'd85; 11'd1740: q <= 8'd85; 11'd1741: q <= 8'd84; 11'd1742: q <= 8'd84; 11'd1743: q <= 8'd83;
      11'd1744: q <= 8'd83; 11'd1745: q <= 8'd82; 11'd1746: q <= 8'd82; 11'd1747: q <= 8'd81; 11'd1748: q <= 8'd81; 11'd1749: q <= 8'd81; 11'd1750: q <= 8'd80; 11'd1751: q <= 8'd80;
      11'd1752: q <= 8'd79; 11'd1753: q <= 8'd79; 11'd1754: q <= 8'd78; 11'd1755: q <= 8'd78; 11'd1756: q <= 8'd78; 11'd1757: q <= 8'd77; 11'd1758: q <= 8'd77; 11'd1759: q <= 8'd76;
      11'd1760: q <= 8'd76; 11'd1761: q <= 8'd76; 11'd1762: q <= 8'd75; 11'd1763: q <= 8'd75; 11'd1764: q <= 8'd74; 11'd1765: q <= 8'd74; 11'd1766: q <= 8'd73; 11'd1767: q <= 8'd73;
      11'd1768: q <= 8'd73; 11'd1769: q <= 8'd72; 11'd1770: q <= 8'd72; 11'd1771: q <= 8'd72; 11'd1772: q <= 8'd71; 11'd1773: q <= 8'd71; 11'd1774: q <= 8'd70; 11'd1775: q <= 8'd70;
      11'd1776: q <= 8'd70; 11'd1777: q <= 8'd69; 11'd1778: q <= 8'd69; 11'd1779: q <= 8'd68; 11'd1780: q <= 8'd68; 11'd1781: q <= 8'd68; 11'd1782: q <= 8'd67; 11'd1783: q <= 8'd67;
      11'd1784: q <= 8'd67; 11'd1785: q <= 8'd66; 11'd1786: q <= 8'd66; 11'd1787: q <= 8'd66; 11'd1788: q <= 8'd65; 11'd1789: q <= 8'd65; 11'd1790: q <= 8'd65; 11'd1791: q <= 8'd64;
      11'd1792: q <= 8'd0; 11'd1793: q <= 8'd253; 11'd1794: q <= 8'd250; 11'd1795: q <= 8'd247; 11'd1796: q <= 8'd245; 11'd1797: q <= 8'd242; 11'd1798: q <= 8'd239; 11'd1799: q <= 8'd237;
      11'd1800: q <= 8'd234; 11'd1801: q <= 8'd232; 11'd1802: q <= 8'd229; 11'd1803: q <= 8'd227; 11'd1804: q <= 8'd224; 11'd1805: q <= 8'd222; 11'd1806: q <= 8'd220; 11'd1807: q <= 8'd217;
      11'd1808: q <= 8'd215; 11'd1809: q <= 8'd213; 11'd1810: q <= 8'd210; 11'd1811: q <= 8'd208; 11'd1812: q <= 8'd206; 11'd1813: q <= 8'd204; 11'd1814: q <= 8'd201; 11'd1815: q <= 8'd199;
      11'd1816: q <= 8'd197; 11'd1817: q <= 8'd195; 11'd1818: q <= 8'd193; 11'd1819: q <= 8'd191; 11'd1820: q <= 8'd189; 11'd1821: q <= 8'd187; 11'd1822: q <= 8'd185; 11'd1823: q <= 8'd183;
      11'd1824: q <= 8'd181; 11'd1825: q <= 8'd179; 11'd1826: q <= 8'd177; 11'd1827: q <= 8'd175; 11'd1828: q <= 8'd173; 11'd1829: q <= 8'd171; 11'd1830: q <= 8'd169; 11'd1831: q <= 8'd168;
      11'd1832: q <= 8'd166; 11'd1833: q <= 8'd164; 11'd1834: q <= 8'd162; 11'd1835: q <= 8'd160; 11'd1836: q <= 8'd159; 11'd1837: q <= 8'd157; 11'd1838: q <= 8'd155; 11'd1839: q <= 8'd154;
      11'd1840: q <= 8'd152; 11'd1841: q <= 8'd150; 11'd1842: q <= 8'd149; 11'd1843: q <= 8'd147; 11'd1844: q <= 8'd146; 11'd1845: q <= 8'd144; 11'd1846: q <= 8'd142; 11'd1847: q <= 8'd141;
      11'd1848: q <= 8'd139; 11'd1849: q <= 8'd138; 11'd1850: q <= 8'd136; 11'd1851: q <= 8'd135; 11'd1852: q <= 8'd133; 11'd1853: q <= 8'd132; 11'd1854: q <= 8'd131; 11'd1855: q <= 8'd129;
      11'd1856: q <= 8'd128; 11'd1857: q <= 8'd126; 11'd1858: q <= 8'd125; 11'd1859: q <= 8'd124; 11'd1860: q <= 8'd122; 11'd1861: q <= 8'd121; 11'd1862: q <= 8'd120; 11'd1863: q <= 8'd118;
      11'd1864: q <= 8'd117; 11'd1865: q <= 8'd116; 11'd1866: q <= 8'd115; 11'd1867: q <= 8'd113; 11'd1868: q <= 8'd112; 11'd1869: q <= 8'd111; 11'd1870: q <= 8'd110; 11'd1871: q <= 8'd109;
      11'd1872: q <= 8'd107; 11'd1873: q <= 8'd106; 11'd1874: q <= 8'd105; 11'd1875: q <= 8'd104; 11'd1876: q <= 8'd103; 11'd1877: q <= 8'd102; 11'd1878: q <= 8'd101; 11'd1879: q <= 8'd100;
      11'd1880: q <= 8'd99; 11'd1881: q <= 8'd97; 11'd1882: q <= 8'd96; 11'd1883: q <= 8'd95; 11'd1884: q <= 8'd94; 11'd1885: q <= 8'd93; 11'd1886: q <= 8'd92; 11'd1887: q <= 8'd91;
      11'd1888: q <= 8'd90; 11'd1889: q <= 8'd89; 11'd1890: q <= 8'd88; 11'd1891: q <= 8'd87; 11'd1892: q <= 8'd86; 11'd1893: q <= 8'd86; 11'd1894: q <= 8'd85; 11'd1895: q <= 8'd84;
      11'd1896: q <= 8'd83; 11'd1897: q <= 8'd82; 11'd1898: q <= 8'd81; 11'd1899: q <= 8'd80; 11'd1900: q <= 8'd79; 11'd1901: q <= 8'd78; 11'd1902: q <= 8'd78; 11'd1903: q <= 8'd77;
      11'd1904: q <= 8'd76; 11'd1905: q <= 8'd75; 11'd1906: q <= 8'd74; 11'd1907: q <= 8'd73; 11'd1908: q <= 8'd73; 11'd1909: q <= 8'd72; 11'd1910: q <= 8'd71; 11'd1911: q <= 8'd70;
      11'd1912: q <= 8'd70; 11'd1913: q <= 8'd69; 11'd1914: q <= 8'd68; 11'd1915: q <= 8'd67; 11'd1916: q <= 8'd67; 11'd1917: q <= 8'd66; 11'd1918: q <= 8'd65; 11'd1919: q <= 8'd65;
      11'd1920: q <= 8'd64; 11'd1921: q <= 8'd63; 11'd1922: q <= 8'd62; 11'd1923: q <= 8'd62; 11'd1924: q <= 8'd61; 11'd1925: q <= 8'd60; 11'd1926: q <= 8'd60; 11'd1927: q <= 8'd59;
      11'd1928: q <= 8'd58; 11'd1929: q <= 8'd58; 11'd1930: q <= 8'd57; 11'd1931: q <= 8'd57; 11'd1932: q <= 8'd56; 11'd1933: q <= 8'd55; 11'd1934: q <= 8'd55; 11'd1935: q <= 8'd54;
      11'd1936: q <= 8'd54; 11'd1937: q <= 8'd53; 11'd1938: q <= 8'd52; 11'd1939: q <= 8'd52; 11'd1940: q <= 8'd51; 11'd1941: q <= 8'd51; 11'd1942: q <= 8'd50; 11'd1943: q <= 8'd50;
      11'd1944: q <= 8'd49; 11'd1945: q <= 8'd49; 11'd1946: q <= 8'd48; 11'd1947: q <= 8'd48; 11'd1948: q <= 8'd47; 11'd1949: q <= 8'd47; 11'd1950: q <= 8'd46; 11'd1951: q <= 8'd46;
      11'd1952: q <= 8'd45; 11'd1953: q <= 8'd45; 11'd1954: q <= 8'd44; 11'd1955: q <= 8'd44; 11'd1956: q <= 8'd43; 11'd1957: q <= 8'd43; 11'd1958: q <= 8'd42; 11'd1959: q <= 8'd42;
      11'd1960: q <= 8'd41; 11'd1961: q <= 8'd41; 11'd1962: q <= 8'd40; 11'd1963: q <= 8'd40; 11'd1964: q <= 8'd39; 11'd1965: q <= 8'd39; 11'd1966: q <= 8'd39; 11'd1967: q <= 8'd38;
      11'd1968: q <= 8'd38; 11'd1969: q <= 8'd37; 11'd1970: q <= 8'd37; 11'd1971: q <= 8'd37; 11'd1972: q <= 8'd36; 11'd1973: q <= 8'd36; 11'd1974: q <= 8'd35; 11'd1975: q <= 8'd35;
      11'd1976: q <= 8'd35; 11'd1977: q <= 8'd34; 11'd1978: q <= 8'd34; 11'd1979: q <= 8'd34; 11'd1980: q <= 8'd33; 11'd1981: q <= 8'd33; 11'd1982: q <= 8'd32; 11'd1983: q <= 8'd32;
      11'd1984: q <= 8'd32; 11'd1985: q <= 8'd31; 11'd1986: q <= 8'd31; 11'd1987: q <= 8'd31; 11'd1988: q <= 8'd30; 11'd1989: q <= 8'd30; 11'd1990: q <= 8'd30; 11'd1991: q <= 8'd29;
      11'd1992: q <= 8'd29; 11'd1993: q <= 8'd29; 11'd1994: q <= 8'd28; 11'd1995: q <= 8'd28; 11'd1996: q <= 8'd28; 11'd1997: q <= 8'd28; 11'd1998: q <= 8'd27; 11'd1999: q <= 8'd27;
      11'd2000: q <= 8'd27; 11'd2001: q <= 8'd26; 11'd2002: q <= 8'd26; 11'd2003: q <= 8'd26; 11'd2004: q <= 8'd25; 11'd2005: q <= 8'd25; 11'd2006: q <= 8'd25; 11'd2007: q <= 8'd25;
      11'd2008: q <= 8'd24; 11'd2009: q <= 8'd24; 11'd2010: q <= 8'd24; 11'd2011: q <= 8'd24; 11'd2012: q <= 8'd23; 11'd2013: q <= 8'd23; 11'd2014: q <= 8'd23; 11'd2015: q <= 8'd23;
      11'd2016: q <= 8'd22; 11'd2017: q <= 8'd22; 11'd2018: q <= 8'd22; 11'd2019: q <= 8'd22; 11'd2020: q <= 8'd21; 11'd2021: q <= 8'd21; 11'd2022: q <= 8'd21; 11'd2023: q <= 8'd21;
      11'd2024: q <= 8'd20; 11'd2025: q <= 8'd20; 11'd2026: q <= 8'd20; 11'd2027: q <= 8'd20; 11'd2028: q <= 8'd20; 11'd2029: q <= 8'd19; 11'd2030: q <= 8'd19; 11'd2031: q <= 8'd19;
      11'd2032: q <= 8'd19; 11'd2033: q <= 8'd18; 11'd2034: q <= 8'd18; 11'd2035: q <= 8'd18; 11'd2036: q <= 8'd18; 11'd2037: q <= 8'd18; 11'd2038: q <= 8'd17; 11'd2039: q <= 8'd17;
      11'd2040: q <= 8'd17; 11'd2041: q <= 8'd17; 11'd2042: q <= 8'd17; 11'd2043: q <= 8'd17; 11'd2044: q <= 8'd16; 11'd2045: q <= 8'd16; 11'd2046: q <= 8'd16; 11'd2047: q <= 8'd16;
    endcase
  end
endmodule
