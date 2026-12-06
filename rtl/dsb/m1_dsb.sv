// SPDX-License-Identifier: GPL-3.0-or-later
//
// m1_dsb: the Model 1's music board (Sega's Digital Sound Board, Z80 version: Star Wars Arcade), after
// MAME's src/mame/shared/dsbz80.cpp (R. Belmont, Olivier Galibert; BSD-3-Clause).
//
// The board is a Z80 with a small program (from the game's files), a serial receiver for the sound
// board's commands and an MPEG audio decoder that plays from a ROM between addresses the Z80 sets.
// Here:
//   * the Z80 is the I/O board's (rtl/z80u/z80u.sv with DUAL): this module is its second program's
//     surroundings - memory, ports, clock enable, interrupt. The pins are looked at only while `ctx`
//     says the second program has its turn.
//   * its memory, 0000-7FFF program and 8000-FFFF RAM, is in the system's memory (Z80_BASE + address),
//     read a word at a time with the last word kept, written a byte at a time; the Z80 is held by its
//     enable while a word is fetched or a byte is on its way.
//   * the decoder is rtl/dsb/mpeg_l2.sv; its stream is in the system's memory too (MPEG_BASE).
//   * ports (the address's low byte): E0 trigger (0 stop, 1 play, 2 play and repeat), E2-E4 start and
//     E5-E7 end (byte addresses in the stream, high byte first; while playing they are the next piece's:
//     taken when the stream reaches its end), E8 volume (~value & 7F), E9 channels (0 both, 1 left on
//     both, 2 right on both), E2-E4 read: the position; F0 the received byte, F1 the receiver's status
//     (an i8251: bit 1 a byte is there, bits 0 and 2 the transmitter is free). A received byte requests
//     the Z80's interrupt until it is read.
//
// Sound: the decoder's 32,000 pairs a second (nothing in its queue: silence) as 48,000 values a second with
// the values between computed, times the volume / 128.
`default_nettype none

module m1_dsb #(
    parameter logic [25:2] Z80_BASE  = 24'h528000,     // byte 14A_0000
    parameter logic [25:2] MPEG_BASE = 24'hA00000,     // byte 280_0000
    parameter int          CEN_NUM = 32,               // the Z80's enables: 32/297 of the clock, shared
    parameter int          CEN_DEN = 297,              // with the I/O board's program (about 4 MHz each)
    parameter int          CLK_HZ = 74250000,
    parameter              TAB_FILE = "mpeg_tab.mem"
) (
    input  wire         clk,
    input  wire         rst,                // (also: the game has no music board)

    // the Z80's second program
    input  wire         ctx,
    input  wire  [15:0] a,
    input  wire  [7:0]  dout,
    input  wire         m1_n,
    input  wire         mreq_n,
    input  wire         iorq_n,
    input  wire         rd_n,
    input  wire         wr_n,
    output wire         cen1,
    output wire         int_n1,
    output wire  [7:0]  di1,

    // a byte from the sound board (a pulse)
    input  wire         rx_stb,
    input  wire  [7:0]  rx_data,

    // the system's memory: the request stays until m_ack (a read's word with it)
    output reg          m_req = 1'b0,
    output reg          m_we,
    output reg   [25:2] m_addr,
    output reg   [31:0] m_wdata,
    output reg   [3:0]  m_mask,
    input  wire         m_ack,
    input  wire  [31:0] m_rdata,

    output reg signed [15:0] au_l = 16'sd0,
    output reg signed [15:0] au_r = 16'sd0
);

  // ------------------------------------------------------------------ the Z80's strobes
  wire mem_rd = ctx && !mreq_n && !rd_n;
  wire mem_wr = ctx && !mreq_n && !wr_n;
  wire io_rd  = ctx && !iorq_n && !rd_n;
  wire io_wr  = ctx && !iorq_n && !wr_n;

  // the enable: CEN_NUM of CEN_DEN clocks, not while the memory is waited for
  localparam int CW = $clog2(2 * CEN_DEN + 1);
  reg  [CW-1:0] cacc = '0;
  reg           tick = 1'b0;
  wire [CW-1:0] cnxt = cacc + CW'(CEN_NUM);
  always @(posedge clk) begin
    if (rst) begin cacc <= '0; tick <= 1'b0; end
    else if (cnxt >= CW'(CEN_DEN)) begin tick <= 1'b1; cacc <= cnxt - CW'(CEN_DEN); end
    else begin tick <= 1'b0; cacc <= cnxt; end
  end

  // ------------------------------------------------------------------ memory
  reg         c_v = 1'b0;                 // the word kept
  reg  [15:2] c_a;
  reg  [31:0] c_w;
  wire        hit  = c_v && c_a == a[15:2];
  wire        miss = mem_rd && !hit;
  wire [7:0]  c_b  = c_w[8 * a[1:0] +: 8];

  // a write is done when its strobe ends, with the address and the byte it had (as m1_ioz80 does)
  reg         wr_d = 1'b0, wr_io;
  reg  [15:0] wa;
  reg  [7:0]  wd;
  reg         wp = 1'b0;                  // a RAM byte is on its way to the memory
  reg         io_w = 1'b0;                // a port write is done in this clock
  wire        wr_any = mem_wr || io_wr;

  // the decoder's reads
  wire        d_req;
  wire [20:0] d_addr;

  localparam logic [1:0] O_NONE = 2'd0, O_ZRD = 2'd1, O_ZWR = 2'd2, O_DRD = 2'd3;
  reg  [1:0]  own = O_NONE;
  reg  [15:2] ra;
  // (a read under way when the decoder is restarted is the old piece's: its word goes nowhere, or the new
  // piece's first word would be the old one's - review 2026-11-26)
  reg         d_void = 1'b0;
  reg         dec_go = 1'b0, dec_rst = 1'b1;
  wire        d_ack = m_ack && own == O_DRD && !d_void && !dec_rst;

  assign cen1 = tick && !miss && !wp && !rst;

  always @(posedge clk) begin
    io_w  <= 1'b0;
    wr_d  <= wr_any;
    if (wr_any) begin wa <= a; wd <= dout; wr_io <= io_wr; end
    if (!wr_any && wr_d) begin
      if (wr_io) io_w <= 1'b1;
      else if (wa[15]) wp <= 1'b1;        // (a write into the program's ROM goes nowhere)
    end

    if (own == O_NONE) begin
      if (wp) begin
        m_req <= 1'b1; m_we <= 1'b1; m_addr <= Z80_BASE + 24'(wa[15:2]);
        m_wdata <= {4{wd}}; m_mask <= 4'b0001 << wa[1:0]; own <= O_ZWR;
      end else if (miss) begin
        m_req <= 1'b1; m_we <= 1'b0; m_addr <= Z80_BASE + 24'(a[15:2]); m_mask <= 4'b1111;
        ra <= a[15:2]; own <= O_ZRD;
      end else if (d_req && !d_ack) begin
        m_req <= 1'b1; m_we <= 1'b0; m_addr <= MPEG_BASE + 24'(d_addr); m_mask <= 4'b1111;
        own <= O_DRD;
      end
    end else if (m_ack) begin
      m_req <= 1'b0;
      own   <= O_NONE;
      case (own)
        O_ZRD: begin c_w <= m_rdata; c_a <= ra; c_v <= 1'b1; end
        O_ZWR: begin
          wp <= 1'b0;
          if (c_v && c_a == wa[15:2]) c_w[8 * wa[1:0] +: 8] <= wd;
        end
        default: ;
      endcase
    end

    if (dec_rst && own == O_DRD && !m_ack) d_void <= 1'b1;
    if (m_ack) d_void <= 1'b0;
    if (rst) begin
      m_req <= 1'b0; own <= O_NONE; c_v <= 1'b0; wp <= 1'b0; wr_d <= 1'b0; io_w <= 1'b0; d_void <= 1'b0;
    end
  end

  // ------------------------------------------------------------------ the receiver
  reg  [7:0] rxd;
  reg        rxrdy = 1'b0;
  // A read of F0 takes the byte into rxq and ends the request with the read's strobe, as an i8251 does (it
  // was ended when the Z80's next cycle began: a byte that came in between was lost, and the interrupt
  // stood through the rest of the read - review 2026-11-26). f0_pend: this read's strobe was seen.
  reg        f0_pend = 1'b0;
  reg  [7:0] rxq;
  assign int_n1 = !rxrdy;

  // ------------------------------------------------------------------ the player (dsbz80.cpp)
  reg  [23:0] r_start, r_end;             // as the Z80 writes them
  reg  [23:0] mp_start, mp_end, lp_start, lp_end;
  reg  [1:0]  mp_state = 2'd0;            // 0 stopped, 1 playing, 2 playing and repeating
  reg  [6:0]  vol = 7'h7F;
  reg  [1:0]  pan = 2'd0;
  reg  [26:0] pos;                        // the stream position in bits

  wire        dec_busy, dec_done, dec_ok;
  wire [25:0] dec_end;
  reg         q_pop = 1'b0;
  wire [8:0]  q_count;                    // (mpeg_l2's queue of 256 pairs)
  wire [15:0] q_l, q_r;
  reg         waitd = 1'b0;               // a frame is being decoded

  mpeg_l2 #(.TAB_FILE(TAB_FILE)) decoder (
    .clk, .rst(dec_rst),
    .go(dec_go), .go_pos(pos[25:0]), .go_limit({mp_end[22:0], 3'b000}), .mute(1'b0),
    .busy(dec_busy), .done(dec_done), .ok(dec_ok), .end_pos(dec_end), .odd_kind(),
    .q_pop(q_pop), .q_flush(1'b0), .q_count(q_count), .q_l(q_l), .q_r(q_r),
    .rd_req(d_req), .rd_addr(d_addr), .rd_ack(d_ack), .rd_data(m_rdata)
  );

  wire [26:0] lp_bits = {lp_start, 3'b000};

  always @(posedge clk) begin
    dec_go  <= 1'b0;
    dec_rst <= 1'b0;
    if (io_rd && a[7:0] == 8'hF0 && !f0_pend) begin f0_pend <= 1'b1; rxq <= rxd; rxrdy <= 1'b0; end
    if (f0_pend && ctx && !mreq_n) f0_pend <= 1'b0;
    if (rx_stb) begin rxd <= rx_data; rxrdy <= 1'b1; end                       // (after the read: a new byte stays)

    // the decoder: frame after frame while playing (it waits by itself while its queue is full)
    if (mp_state != 2'd0 && !waitd && !dec_busy && !dec_go && !dec_rst) begin
      dec_go <= 1'b1; waitd <= 1'b1;
    end
    if (waitd && dec_done) begin
      waitd <= 1'b0;
      if (dec_ok) pos <= {1'b0, dec_end};
      else if (mp_state == 2'd2) begin
        if (pos == lp_bits) mp_state <= 2'd0;              // repeating what cannot be decoded
        pos <= lp_bits;
        if (lp_end != 24'd0) mp_end <= lp_end;
      end else mp_state <= 2'd0;
    end

    // the Z80's port writes
    if (io_w) begin
      case (wa[7:0])
        8'hE0: begin
          mp_state <= wd == 8'd0 ? 2'd0 : wd == 8'd2 ? 2'd2 : 2'd1;
          if (wd == 8'd1 || wd == 8'd2) pos <= {mp_start, 3'b000};
          if (wd == 8'd0 || wd == 8'd1 || wd == 8'd2) begin dec_rst <= 1'b1; waitd <= 1'b0; end
        end
        8'hE2: r_start[23:16] <= wd;
        8'hE3: r_start[15:8]  <= wd;
        8'hE4: begin
          r_start[7:0] <= wd;
          if (mp_state == 2'd0) mp_start <= {r_start[23:8], wd};
          else                  lp_start <= {r_start[23:8], wd};
        end
        8'hE5: r_end[23:16] <= wd;
        8'hE6: r_end[15:8]  <= wd;
        8'hE7: begin
          r_end[7:0] <= wd;
          if (mp_state == 2'd0) mp_end <= {r_end[23:8], wd};
          else                  lp_end <= {r_end[23:8], wd};
        end
        // THE VOLUME IS THE VALUE WRITTEN WITH BIT 7 CLEAR (2026-12-02; MAME takes every write: "MSB used but
        // unknown purpose"). The board's program (epr-16471, 0304-0322) sets a volume as three writes - the value
        // with bit 7 clear, a wait of 74 us, 80, a wait, C5 - its fades (0208-022F) write values with bit 7 clear
        // alone, and its main loop writes C4 every 10 ms: bit 7 marks a write that is NOT a volume. Taken as
        // volumes they made every step of a fade a click (the value for 74 us, then full volume for 74 us, then
        // 58 of 127 again) and no fade at all - the user's stutter before the music changes - and every piece
        // played at 58/59 whatever its own volume. MAME makes its sound in pieces of a frame and hears little of it.
        8'hE8: if (!wd[7]) vol <= ~wd[6:0];
        8'hE9: pan <= wd[1:0];
        default: ;
      endcase
    end

    if (rst) begin
      mp_state <= 2'd0; vol <= 7'h7F; pan <= 2'd0; rxrdy <= 1'b0; f0_pend <= 1'b0; waitd <= 1'b0; dec_rst <= 1'b1;
      r_start <= '0; r_end <= '0; mp_start <= '0; mp_end <= '0; lp_start <= '0; lp_end <= '0; pos <= '0;
    end
  end

  // what the Z80 reads (the position in bytes: bits 26:3)
  reg [7:0] io_q;
  always @(*) begin
    case (a[7:0])
      8'hE2:   io_q = pos[26:19];
      8'hE3:   io_q = pos[18:11];
      8'hE4:   io_q = pos[10:3];
      8'hF0:   io_q = f0_pend ? rxq : rxd;
      8'hF1:   io_q = {5'b00000, 1'b1, rxrdy, 1'b1};
      default: io_q = 8'hFF;
    endcase
  end
  // The strobes are low only at the beginning of a cycle (tv80s's timing) and the byte is taken at the end
  // of T2: what is on the bus follows the kind of the last cycle begun (as rtl/m1's I/O board does it) -
  // a port, an interrupt acknowledge (FF: the vector of a bus nothing drives), else memory.
  wire       inta_raw = ctx && !iorq_n && rd_n && wr_n;
  reg        in_hold = 1'b0, inta_hold = 1'b0;
  always @(posedge clk) begin
    if (rst || (ctx && !mreq_n)) begin in_hold <= 1'b0; inta_hold <= 1'b0; end
    else if (io_rd)    in_hold   <= 1'b1;
    else if (inta_raw) inta_hold <= 1'b1;
  end
  assign di1 = (inta_raw || inta_hold) ? 8'hFF : (io_rd || in_hold) ? io_q : c_b;

  // ------------------------------------------------------------------ the sound
  // The decoder's 32,000 pairs a second become the Pocket's 48,000 here, with the values between computed
  // (2026-11-24: taken as they were, every tone f came with a second one at 16 kHz - f only some 20 dB
  // below it, and the music sounded scratchy). Three output values to two pairs: one at a pair, one a third
  // and one two thirds of the way to the next, through four pairs each (Catmull-Rom's weights, in 1/1024).
  // The last four pairs are in a small memory; one multiplier does the eight products of a value and then
  // the volume (times vol / 128). Nothing in the queue: silence goes into the memory.
  localparam int SW = $clog2(CLK_HZ / 1000 + 49);
  reg  [SW-1:0] sacc = '0;
  wire [SW-1:0] snxt = sacc + SW'(48);
  wire signed [15:0] p_l = pan == 2'd3 ? 16'sd0 : pan == 2'd2 ? q_r : q_l;      // (3: MAME plays nothing)
  wire signed [15:0] p_r = pan == 2'd3 ? 16'sd0 : pan == 2'd1 ? q_l : q_r;

  (* ramstyle = "no_rw_check" *) reg signed [15:0] hist [0:7];     // {place, channel}: four pairs
  reg  [2:0]  h_ra;
  reg  signed [15:0] h_q;
  reg         h_we = 1'b0;
  reg  [2:0]  h_wa;
  reg  signed [15:0] h_wd;
  integer hi;
  initial for (hi = 0; hi < 8; hi = hi + 1) hist[hi] = 16'sd0;
  always @(posedge clk) begin
    if (h_we) hist[h_wa] <= h_wd;
    h_q <= hist[h_ra];
  end

  reg  [1:0]  hp = 2'd0;                  // the oldest pair's place
  reg  [1:0]  ph = 2'd0;                  // which of the three values
  reg  [4:0]  rs = 5'd31;                 // the step of a value (31: none in work)
  reg         o_new = 1'b0;               // au_l, au_r are new (for the test)
  reg  signed [15:0] au_lt;              // the left value until the right one is there
  reg         take = 1'b0;                // the queue had a pair for this value's step

  // the weight of tap k (the oldest first) for the value ph
  function automatic signed [11:0] wgt(input [1:0] phase, input [1:0] k);
    case ({phase, k})
      4'b00_01: wgt = 12'sd1024;
      4'b01_00: wgt = -12'sd38;  4'b01_01: wgt = 12'sd341;  4'b01_10: wgt = 12'sd797;  4'b01_11: wgt = -12'sd76;
      4'b10_00: wgt = -12'sd76;  4'b10_01: wgt = 12'sd797;  4'b10_10: wgt = 12'sd341;  4'b10_11: wgt = -12'sd38;
      default:  wgt = 12'sd0;
    endcase
  endfunction

  reg  signed [15:0] ma;
  reg  signed [11:0] mb;
  reg  signed [27:0] mp;
  reg  signed [29:0] acc;
  wire signed [29:0] rnd = acc + 30'sd512;
  wire signed [19:0] mid = rnd[29:10];
  wire signed [15:0] mids = mid > 20'sd32767 ? 16'sd32767 : mid < -20'sd32768 ? -16'sd32768 : mid[15:0];
  // a channel's ten steps (c the step within it; the left channel is steps 0-9, the right 10-19): 0-3 the
  // taps' addresses; their words a clock later (1-4) into the multiplier's inputs with their weights; the
  // products two clocks after that (3-6) into the sum; 7 the sum and the volume into the multiplier; 9 the
  // product into the output
  wire        ch = rs >= 5'd10 && rs < 5'd20;
  wire [3:0]  c  = ch ? 4'(rs - 5'd10) : rs[3:0];
  always @(*) h_ra = {hp + c[1:0], ch};
  always @(posedge clk) begin
    q_pop <= 1'b0;
    o_new <= 1'b0;
    h_we  <= 1'b0;
    if (snxt >= SW'(CLK_HZ / 1000)) begin                  // 48 of every CLK_HZ / 1000 clocks: 48 kHz
      sacc <= snxt - SW'(CLK_HZ / 1000);
      rs   <= 5'd0;
    end else sacc <= snxt;

    mp <= ma * mb;
    if (rs < 5'd20) begin
      rs <= rs + 5'd1;
      if (c >= 4'd1 && c <= 4'd4) begin ma <= h_q; mb <= wgt(ph, c[1:0] - 2'd1); end
      if (c == 4'd7)              begin ma <= mids; mb <= {5'd0, vol}; end
      if (c == 4'd3) acc <= 30'(mp);
      else if (c >= 4'd4 && c <= 4'd6) acc <= acc + 30'(mp);
      if (c == 4'd9) begin
        // (both channels in the same clock: the mix takes them together - review 2026-11-26)
        if (ch) begin au_r <= mp[22:7]; au_l <= au_lt; o_new <= 1'b1; end
        else    au_lt <= mp[22:7];
      end
    end else if (rs == 5'd20) begin
      // the value is out: after the second and the third of three the next pair comes in (over the oldest)
      rs <= ph == 2'd0 ? 5'd31 : 5'd21;
      ph <= ph == 2'd2 ? 2'd0 : ph + 2'd1;
      take <= q_count != 9'd0 && !q_pop;
      if (ph != 2'd0) begin
        h_we <= 1'b1; h_wa <= {hp, 1'b0}; h_wd <= (q_count != 9'd0 && !q_pop) ? p_l : 16'sd0;
      end
    end else if (rs == 5'd21) begin
      h_we <= 1'b1; h_wa <= {hp, 1'b1}; h_wd <= take ? p_r : 16'sd0;
      q_pop <= take;
      hp <= hp + 2'd1;
      rs <= 5'd31;
    end
    if (rst) begin au_l <= 16'sd0; au_r <= 16'sd0; rs <= 5'd31; ph <= 2'd0; end
  end

endmodule

`default_nettype wire
