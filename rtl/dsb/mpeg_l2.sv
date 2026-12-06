// SPDX-License-Identifier: GPL-3.0-or-later
//
// mpeg_l2: the MPEG-1 Layer II decoder of the Model 1's music board (Sega's Digital Sound Board,
// Star Wars Arcade), as MAME decodes it (src/devices/sound/mpeg_audio.cpp, mame0289), in the
// fixed point of tools/mpeg_hw.py, which is this circuit's specification bit for bit (and is
// within one step of MAME's doubles). Built is what the game's data uses: Layer II, stereo or
// dual channel, 32/44.1/48 kHz at the bit rates of MAME's parameter table 0 (27 bands); a frame
// of another kind ends the decode as a failure and sets odd_kind.
//
// One frame a `go`: from go_pos (a bit address in the stream) the frame is searched as MAME's
// decode_buffer does (twelve 1 bits, then 110; failure if the limit comes first), decoded, and
// `done` pulses with ok and end_pos (where its data ended: MAME's new position). Everything is
// done one step at a time, which is what keeps it small: the bits are read one a clock; a
// granule's samples are read again from the stream for each channel and each of its three
// sample sets (six passes over the granule's bits, only the wanted value dequantised); one
// multiplier each for the two dequantisation products, the 32 x 27 matrix and the window. A
// frame takes about 150,000 clocks of the 2.7 million its 36 ms of sound last at 74.25 MHz.
//
// Out: the samples as left/right pairs in a queue of 2**QW (256: 8 ms at 32 kHz); the decoder waits when
// it is full. With `mute` the samples are made (the window's history moves on, as in MAME, which
// decodes whole frames) but not queued.
//
// A frame whose data would end beyond the limit fails before any sample is made; MAME decodes it
// up to the limit first (moving its window history on, with no sample heard), a difference of
// the history only, at the end of a stream that is cut in a frame.
module mpeg_l2 #(
    parameter TAB_FILE = "mpeg_tab.mem",
    parameter int QW = 8                  // the output queue holds 2**QW pairs
) (
    input  logic        clk,
    input  logic        rst,

    input  logic        go,
    input  logic [25:0] go_pos,
    input  logic [25:0] go_limit,
    input  logic        mute,
    output logic        busy,
    output logic        done,
    output logic        ok,
    output logic [25:0] end_pos,      // (the position, held while idle)
    output logic        odd_kind,

    input  logic        q_pop,
    input  logic        q_flush,
    output logic [QW:0] q_count,
    output logic [15:0] q_l,
    output logic [15:0] q_r,

    // the stream: 32-bit words, byte 0 in bits 7:0 (the bytes in the stream's order)
    output logic        rd_req,
    output logic [20:0] rd_addr,      // (the position's word: it stays while the read waits)
    input  logic        rd_ack,
    input  logic [31:0] rd_data
);
  import mpeg_l2_pkg::*;

  // ------------------------------------------------------------------ the bit reader
  logic [25:0] pos, lim, gpos;
  logic [20:0] wtag;
  logic        wval;
  logic [31:0] wbuf;
  wire         hit  = wval && wtag == pos[25:5];
  wire         bitv = wbuf[{pos[4:3], ~pos[2:0]}];
  wire signed [26:0] room = $signed({1'b0, lim}) - $signed({1'b0, pos});    // MAME's limit - pos

  // ------------------------------------------------------------------ the frame's side information
  // per {channel, band}: {band parameter 5, scfsi 2, scale factors 3 x 6}
  // (a block RAM, 2026-11-23: the entry of {ch, band} is there a clock after they change; the sequence
  // waits that clock: `stale`)
  (* ramstyle = "M10K, no_rw_check" *) logic [24:0] side [0:63];
  logic        ch, tc;                    // channel of the entry, channel being made
  logic [4:0]  band;
  logic [24:0] side_q;
  logic [5:0]  cb_q;
  wire         stale = cb_q != {ch, band};
  wire  [4:0]  sp     = side_q[24:20];
  logic        side_we;
  logic [5:0]  side_wa;                   // (the entry's address: ch and band move on meanwhile)
  logic [24:0] side_wd;
  always_ff @(posedge clk) begin
    if (side_we) side[side_wa] <= side_wd;
    side_q <= side[{ch, band}];
    cb_q   <= {ch, band};
  end

  // a band parameter's bits a value, bits a triplet, grouping
  function automatic logic [4:0] vbits(input logic [4:0] p);
    case (p)
      5'd1: vbits = 5'd2;
      5'd2: vbits = 5'd3;
      5'd3: vbits = 5'd3;
      5'd4: vbits = 5'd4;
      default: vbits = p - 5'd1;
    endcase
  endfunction
  function automatic logic [5:0] tbits(input logic [4:0] p);
    case (p)
      5'd0: tbits = 6'd0;
      5'd1: tbits = 6'd5;
      5'd2: tbits = 6'd7;
      5'd3: tbits = 6'd9;
      5'd4: tbits = 6'd10;
      default: tbits = {1'b0, p - 5'd1} + {p - 5'd1, 1'b0};
    endcase
  endfunction
  wire grouped = (sp == 5'd1 || sp == 5'd2 || sp == 5'd4);
  wire [3:0] modulo = (sp == 5'd1) ? 4'd3 : (sp == 5'd2) ? 4'd5 : 4'd9;

  // table 0: a band's index bits and the parameter an index gives
  wire [2:0] ibits = (band < 5'd11) ? 3'd4 : (band < 5'd23) ? 3'd3 : 3'd2;
  function automatic logic [4:0] bparam(input logic [4:0] b, input logic [3:0] code);
    if (b < 5'd3)       bparam = (code < 4'd2) ? {1'b0, code} : (code == 4'd2) ? 5'd3 : {1'b0, code} + 5'd2;
    else if (b < 5'd11) bparam = (code == 4'd15) ? 5'd17 : {1'b0, code};
    else if (b < 5'd23) bparam = (code == 4'd7) ? 5'd17 : {1'b0, code};
    else                bparam = (code == 4'd3) ? 5'd17 : {1'b0, code};
  endfunction

  // ------------------------------------------------------------------ the subband samples of a pass
  (* ramstyle = "M10K, no_rw_check" *) logic signed [26:0] smem [0:31];
  logic        sm_we;
  logic [4:0]  sm_wa;
  logic signed [26:0] sm_wd;
  logic [4:0]  j;
  logic signed [26:0] sm_q;               // (a block RAM: the word of j a clock later)
  always_ff @(posedge clk) begin
    if (sm_we) smem[sm_wa] <= sm_wd;
    sm_q <= smem[j];
  end
  logic        id_v, id_fst, id_sub;      // the matrix term whose sample arrives now

  // ------------------------------------------------------------------ the window history
  // per channel 16 blocks of 32 values (Q8.19), the newest at cur[channel]
  logic signed [26:0] vring [0:1023];
  logic        vr_we;
  logic [9:0]  vr_wa, vr_ra;
  logic signed [26:0] vr_wd, vr_q;
  always_ff @(posedge clk) begin
    if (vr_we) vring[vr_wa] <= vr_wd;
    vr_q <= vring[vr_ra];
  end
  logic [3:0] cur [0:1];                  // not reset: MAME's decoder keeps its history
  initial begin cur[0] = 4'd0; cur[1] = 4'd0; end

  // every constant table (tools/mpeg_hw.py rtl, mpeg_tab.mem): 0-511 the window, 512 + k cos(k pi / 64),
  // 576 + k the scale factors, 640 + p the dequantisation's scale of band parameter p
  logic signed [26:0] trom [0:1023];
  initial $readmemh(TAB_FILE, trom);
  logic [9:0]  t_ra;
  logic signed [26:0] t_q;
  always_ff @(posedge clk) t_q <= trom[t_ra];

  // ------------------------------------------------------------------ the output queue
  // (a block RAM since 2026-12-01 - an MLAB is a whole LAB each 20 bits, and the Pocket build is short of
  // LABs: the head is read a clock ahead; q_count, for the taker, counts a pair a clock after its push,
  // when the RAM has it; f_cnt, for the decoder's own room, counts it at once as before)
  // 256 PAIRS, 8 ms (2026-12-02; 32, one millisecond, until then). The decoder reads its stream through the
  // last place but one in the SDRAM's order, behind the coprocessor and the V60: in the heaviest scene (Star
  // Wars' jump to light speed with music) the user heard short dropouts, and a millisecond of sound in hand is
  // little when a read has to wait. The block RAM had the room (one block holds 256 words of 32 bits), so the
  // deeper queue costs a few bits of pointers. The decoder runs that much further ahead of what is heard; a
  // stop or a new start empties the queue (rst), so nothing old is played.
  (* ramstyle = "M10K, no_rw_check" *) logic [31:0] fifo [0:(1 << QW) - 1];
  logic [QW-1:0] f_wp, f_rp;
  logic        f_push, f_push_d;
  logic [31:0] f_wd;
  logic [QW:0] f_cnt;
  wire         f_pop  = q_pop && q_count != 0;
  wire  [QW-1:0] f_rp_n = f_pop ? f_rp + 1'd1 : f_rp;
  always_ff @(posedge clk) begin
    if (f_push) fifo[f_wp] <= f_wd;
    {q_l, q_r} <= fifo[f_rp_n];
    if (rst || q_flush) begin
      f_wp <= '0; f_rp <= '0; q_count <= '0; f_cnt <= '0; f_push_d <= 1'b0;
    end else begin
      if (f_push) f_wp <= f_wp + 1'd1;
      f_rp     <= f_rp_n;
      f_push_d <= f_push;
      f_cnt    <= f_cnt + (QW + 1)'(f_push) - (QW + 1)'(f_pop);
      q_count  <= q_count + (QW + 1)'(f_push_d) - (QW + 1)'(f_pop);
    end
  end

  // ------------------------------------------------------------------ the one multiplier
  // (2026-11-23, for room: one 27 x 27 multiplier and one sum for the three uses, which never overlap;
  // the results are the same bits as with the four multipliers of before)
  //   dequantisation: P = n * SCALE >> 15, S = P * SF >> 25 (cut off): two products in a row
  //   the matrix: V[i] = sum S[j] COS(i (2j + 1)), 27 terms (bands 27..31 are 0)
  //   the window: out[i] = sum of V * W, 16 terms (8 for i = 16); the terms' signs are in the window
  //   table (tools/mpeg_hw.py rtl)
  // ma and the table's word t_q (its address set two clocks before) are the operands; mp their product a
  // clock later; macc the sum (mv, mfst, msub: a product is added or subtracted, or starts the sum, in the
  // clock after mp has it)
  logic signed [26:0] ma;
  logic signed [53:0] mp;
  logic signed [58:0] macc;
  // (a sum of the window starts at 2^21, the rounding of its result: mrnd)
  logic [1:0]  mv, mfst, msub, mrnd;      // [0] operands are in, [1] the product is in
  wire signed [58:0] mpx   = 59'(mp);
  wire signed [58:0] mbase = !mfst[1] ? macc : mrnd[1] ? 59'sd2097152 : 59'sd0;
  always_ff @(posedge clk) begin
    mp <= ma * t_q;
    if (mv[1]) macc <= msub[1] ? mbase - mpx : mbase + mpx;
  end
  logic [5:0]  dq_k;
  logic [6:0]  cm;                        // i (2j + 1) mod 128
  function automatic logic [5:0] ckf(input logic [6:0] m);
    ckf = (m <= 7'd32) ? m[5:0] : (m <= 7'd64) ? 6'(7'd64 - m) : (m <= 7'd96) ? 6'(m - 7'd64) : 6'(7'd128 - m);
  endfunction
  wire         cneg = (cm > 7'd32) && (cm <= 7'd96);
  logic [1:0]  sv, sfst;                  // the window's terms: [0] address, [1] data
  logic [8:0]  w_hold;                    // the window term's table address, a clock after its history address
  // trunc0(out * 32768 + 0.5), clamped
  wire signed [50:0] sy  = macc[50:0];
  wire signed [28:0] sq0 = 29'(sy >>> 22);
  wire signed [28:0] sq  = sq0 + ((sy < 0 && sy[21:0] != 0) ? 29'sd1 : 29'sd0);
  wire        [15:0] sout = (sq > 29'sd32767) ? 16'h7FFF : (sq < -29'sd32768) ? 16'h8000 : sq[15:0];

  // ------------------------------------------------------------------ the sequence
  typedef enum logic [5:0] {
    S_IDLE, S_RD, S_SC0, S_SC1, S_SC2, S_HD1, S_HD2, S_AL, S_AL1, S_FS, S_FS1, S_SF, S_SF1, S_SF2,
    S_LEN, S_GR, S_P0, S_PB, S_PV, S_PG, S_DIG, S_ALN, S_M1, S_M2, S_M3, S_M4, S_ID0, S_ID1, S_ID2,
    S_SY0, S_SY1, S_SY2, S_SY3, S_FAIL, S_OK, S_M5
  } st_t;
  st_t         st, ret;
  logic [4:0]  rcnt;
  logic        rchk;
  logic [16:0] acc;                       // bits as read, the newest in bit 0
  logic [11:0] gbits;                     // a granule's sample bits
  logic [3:0]  gi;                        // granule 0..11 (upper set gi / 4)
  logic [1:0]  l;                         // sample set 0..2 of the granule
  logic [1:0]  nv, kv;                    // scale factors to read, read
  logic [5:0]  v0, v1;
  logic [9:0]  dr, dq;                    // digit extraction
  logic [1:0]  dl;
  logic [15:0] x, d;
  logic [3:0]  sh;
  logic [4:0]  i;
  logic [4:0]  nt;                        // window term
  logic        c;                         // window channel
  logic [15:0] lsmp;
  logic [5:0]  jc;                        // matrix clock counter

  wire  [1:0]  u = gi[3:2];
  wire  [5:0]  scf = (u == 2'd0) ? side_q[17:12] : (u == 2'd1) ? side_q[11:6] : side_q[5:0];
  wire  [4:0]  bits = vbits(sp);

  // the window term nt of output i: V(r) with r = (32 - i or i) + 64 t, W[(i or 32 + i) + 64 t]
  wire  [2:0]  tt  = nt[3:1];
  wire         wh  = nt[0];
  wire  [8:0]  r_a = 9'(i) + {tt, 6'd0};                 // i + 64 t
  wire  [8:0]  r_b = 9'(6'd32 - 6'(i)) + {tt, 6'd0};     // 32 - i + 64 t
  wire  [8:0]  rr  = (i < 5'd16) ? (wh ? r_b : r_a) : (i == 5'd16) ? r_b : (wh ? r_a : r_b);
  wire  [8:0]  wi_ = wh ? 9'(9'(i) + 9'd32 + {tt, 6'd0}) : r_a;
  wire  [8:0]  e   = 9'd16 + rr;
  wire  [3:0]  vblk = cur[c] + e[8:5];

  logic        kind_ok;

  // the position moves by one adder: a bit read, MAME's three bits back, a triplet passed over,
  // the values before and after the wanted one
  logic signed [6:0] pinc;
  wire  [25:0] pnext = pos + 26'(pinc);
  always_comb
    case (st)
      S_RD:    pinc = 7'sd1;
      S_SC2:   pinc = -7'sd3;
      S_PB:    pinc = (sp == 5'd0 || ch != tc) ? $signed({1'b0, tbits(sp)})
                    : grouped ? 7'sd0 : (l == 2'd0) ? 7'sd0 : (l == 2'd1) ? $signed({2'b0, bits}) : $signed({1'b0, bits, 1'b0});
      S_PV:    pinc = (l == 2'd2) ? 7'sd0 : (l == 2'd1) ? $signed({2'b0, bits}) : $signed({1'b0, bits, 1'b0});
      default: pinc = 7'sd0;
    endcase

  always_ff @(posedge clk) begin
    done <= 1'b0;
    side_we <= 1'b0;
    sm_we <= 1'b0;
    vr_we <= 1'b0;
    f_push <= 1'b0;
    mv <= {mv[0], 1'b0};
    mfst <= {mfst[0], 1'b0};
    msub <= {msub[0], 1'b0};
    mrnd <= {mrnd[0], 1'b0};
    sv <= {sv[0], 1'b0};
    sfst <= {sfst[0], 1'b0};
    id_v <= 1'b0;
    if (id_v) begin                               // a matrix term: its sample is there
      ma <= sm_q;
      mv[0] <= 1'b1; mfst[0] <= id_fst; msub[0] <= id_sub;
    end
    if (sv[0]) t_ra <= {1'b0, w_hold};            // a window term: its table word a clock after its history word
    if (sv[1]) begin                              // the history word is there: the operand
      ma <= vr_q;
      mv[0] <= 1'b1; mfst[0] <= sfst[1]; mrnd[0] <= 1'b1;
    end
    if (rd_ack) begin
      rd_req <= 1'b0;
      wbuf <= rd_data;
      wtag <= pos[25:5];
      wval <= 1'b1;
    end

    if (!stale) case (st)
      S_IDLE:
        if (go) begin
          pos <= go_pos;
          lim <= go_limit;
          st <= S_SC0;
        end

      // read rcnt bits into acc, one a clock; a checked read fails at the limit
      S_RD:
        if (rcnt == 5'd0) st <= ret;
        else if (hit) begin
          if (rchk && (room[26] || room == 27'sd0)) st <= S_FAIL;
          else begin
            acc <= {acc[15:0], bitv};
            pos <= pnext;
            rcnt <= rcnt - 1'd1;
          end
        end else if (!rd_req && !rd_ack) rd_req <= 1'b1;

      // ---- MAME's search for the frame
      S_SC0:
        if (room < 27'sd16) st <= S_FAIL;
        else begin acc <= '0; rcnt <= 5'd12; rchk <= 1'b0; ret <= S_SC1; st <= S_RD; end
      S_SC1:
        if (acc[11:0] != 12'hFFF && !room[26] && room != 27'sd0) begin
          rcnt <= 5'd1; rchk <= 1'b0; ret <= S_SC1; st <= S_RD;
        end else if (room < 27'sd4) st <= S_FAIL;
        else begin rcnt <= 5'd3; rchk <= 1'b0; ret <= S_SC2; st <= S_RD; end
      S_SC2:
        if (acc[2:0] == 3'b110) begin
          acc <= '0; rcnt <= 5'd17; rchk <= 1'b1; ret <= S_HD1; st <= S_RD;
        end else begin
          pos <= pnext;
          acc <= 17'h00FFF;
          rcnt <= 5'd1; rchk <= 1'b0; ret <= S_SC1; st <= S_RD;
        end

      // ---- the header: protection 1, bit rate 4, sampling rate 2, padding 1, private 1, mode 2,
      // mode extension 2, copyright 1, original 1, emphasis 2; then the CRC unless protected
      S_HD1: begin
        // parameter table 0 for two channels (MAME's s_layer2_param_index[1]), stereo or dual
        kind_ok <= (acc[7:6] == 2'd0 || acc[7:6] == 2'd2) &&
                   ((acc[11:10] == 2'd0 && acc[15:12] >= 4'd7 && acc[15:12] <= 4'd9) ||
                    (acc[11:10] == 2'd1 && (acc[15:12] == 4'd0 || (acc[15:12] >= 4'd7 && acc[15:12] <= 4'd14))) ||
                    (acc[11:10] == 2'd2 && acc[15:12] >= 4'd7 && acc[15:12] <= 4'd9));
        if (!acc[16]) begin acc <= '0; rcnt <= 5'd16; rchk <= 1'b1; ret <= S_HD2; st <= S_RD; end
        else st <= S_HD2;
      end
      S_HD2:
        if (kind_ok) begin
          band <= '0; ch <= 1'b0; gbits <= '0;
          st <= S_AL;
        end else begin
          odd_kind <= 1'b1;
          st <= S_FAIL;
        end

      // ---- band parameters (bands 0..26, both channels)
      S_AL: begin acc <= '0; rcnt <= 5'(ibits); rchk <= 1'b1; ret <= S_AL1; st <= S_RD; end
      S_AL1: begin
        side_we <= 1'b1; side_wa <= {ch, band};
        side_wd <= {bparam(band, acc[3:0]), 20'd0};
        gbits <= gbits + 12'(tbits(bparam(band, acc[3:0])));
        ch <= !ch;
        if (ch) begin
          band <= band + 1'd1;
          if (band == 5'd26) begin band <= '0; st <= S_FS; end
          else st <= S_AL;
        end else st <= S_AL;
      end

      // ---- scale factor selection
      S_FS:
        if (sp != 5'd0) begin acc <= '0; rcnt <= 5'd2; rchk <= 1'b1; ret <= S_FS1; st <= S_RD; end
        else st <= S_FS1;
      S_FS1: begin
        if (sp != 5'd0) begin side_we <= 1'b1; side_wa <= {ch, band}; side_wd <= {sp, acc[1:0], 18'd0}; end
        ch <= !ch;
        if (ch) begin
          band <= band + 1'd1;
          if (band == 5'd26) begin band <= '0; st <= S_SF; end
          else st <= S_FS;
        end else st <= S_FS;
      end

      // ---- scale factors: 3, 2, 1 or 2 of them as the selection says
      S_SF:
        if (sp != 5'd0) begin
          nv <= (side_q[19:18] == 2'd0) ? 2'd3 : (side_q[19:18] == 2'd2) ? 2'd1 : 2'd2;
          kv <= '0;
          acc <= '0; rcnt <= 5'd6; rchk <= 1'b1; ret <= S_SF1; st <= S_RD;
        end else st <= S_SF2;
      S_SF1: begin
        if (kv == 2'd0) v0 <= acc[5:0];
        if (kv == 2'd1) v1 <= acc[5:0];
        kv <= kv + 1'd1;
        if (kv + 1'd1 != nv) begin acc <= '0; rcnt <= 5'd6; rchk <= 1'b1; ret <= S_SF1; st <= S_RD; end
        else st <= S_SF2;
      end
      S_SF2: begin
        if (sp != 5'd0) begin
          side_we <= 1'b1; side_wa <= {ch, band};
          case (side_q[19:18])
            2'd0: side_wd <= {sp, 2'd0, v0, v1, acc[5:0]};
            2'd1: side_wd <= {sp, 2'd1, v0, v0, acc[5:0]};
            2'd2: side_wd <= {sp, 2'd2, acc[5:0], acc[5:0], acc[5:0]};
            default: side_wd <= {sp, 2'd3, v0, acc[5:0], acc[5:0]};
          endcase
        end
        ch <= !ch;
        if (ch) begin
          band <= band + 1'd1;
          if (band == 5'd26) begin band <= '0; st <= S_LEN; end
          else st <= S_SF;
        end else st <= S_SF;
      end

      // ---- the frame's samples must end before the limit
      S_LEN:
        if ($signed({12'd0, gbits, 3'd0}) + $signed({13'd0, gbits, 2'd0}) > room) st <= S_FAIL;
        else begin gi <= '0; st <= S_GR; end

      // ---- a granule: for l = 0..2, a pass and the matrix for each channel, then the window
      S_GR: begin gpos <= pos; l <= '0; tc <= 1'b0; st <= S_P0; end
      S_P0: begin pos <= gpos; band <= '0; ch <= 1'b0; st <= S_PB; end
      S_PB:
        if (band == 5'd27) begin i <= '0; st <= S_ID0; end
        else if (sp == 5'd0 || ch != tc) begin
          if (sp == 5'd0 && ch == tc) begin sm_we <= 1'b1; sm_wa <= band; sm_wd <= '0; end
          pos <= pnext;
          ch <= !ch;
          if (ch) band <= band + 1'd1;
        end else if (grouped) begin
          acc <= '0; rcnt <= 5'(tbits(sp)); rchk <= 1'b0; ret <= S_PG; st <= S_RD;
        end else begin
          pos <= pnext;
          acc <= '0; rcnt <= bits; rchk <= 1'b0; ret <= S_PV; st <= S_RD;
        end
      S_PV: begin                                 // a plain value: skip the rest of the triplet
        x <= acc[15:0];
        d <= 16'd1;
        pos <= pnext;
        sh <= 4'(5'd16 - bits);
        st <= S_ALN;
      end
      S_PG: begin                                 // a grouped triplet: its digit l
        dr <= acc[9:0]; dq <= '0; dl <= l;
        st <= S_DIG;
      end
      S_DIG:
        if (dr >= 10'(modulo)) begin dr <= dr - 10'(modulo); dq <= dq + 1'd1; end
        else if (dl == 2'd0) begin
          x <= 16'(dr);
          d <= (sp == 5'd1) ? 16'd1 : (sp == 5'd2) ? 16'd2 : 16'd4;   // s / 2
          sh <= 4'(5'd16 - bits);
          st <= S_ALN;
        end else begin dr <= dq; dq <= '0; dl <= dl - 1'd1; end
      S_ALN:                                      // value and offset up to 16 bits
        if (sh != 4'd0) begin x <= {x[14:0], 1'b0}; d <= {d[14:0], 1'b0}; sh <= sh - 1'd1; end
        else begin
          ma <= 27'($signed({1'b0, x}) - 17'sd32768 + $signed({1'b0, d}));
          t_ra <= 10'd640 + 10'(sp);
          dq_k <= scf;
          st <= S_M1;
        end
      S_M1: begin t_ra <= 10'd576 + 10'(dq_k); st <= S_M2; end
      S_M2: st <= S_M3;                           // the scale is there: n * scale
      S_M3: begin ma <= mp[41:15]; st <= S_M4; end   // (the scale factor is there and stays)
      S_M4: st <= S_M5;                           // P * scale factor
      S_M5: begin
        sm_we <= 1'b1; sm_wa <= band; sm_wd <= 27'(mp >>> 25);
        ch <= !ch;
        if (ch) band <= band + 1'd1;
        st <= S_PB;
      end

      // ---- the matrix for channel tc: 32 values into the history
      S_ID0: begin j <= '0; jc <= '0; cm <= 7'(i); st <= S_ID1; end
      S_ID1: begin
        if (jc < 6'd27) begin
          t_ra <= 10'd512 + 10'(ckf(cm));         // the term's cosine and (address j) its sample
          id_v <= 1'b1;
          id_sub <= cneg;
          id_fst <= (jc == 6'd0);
          cm <= cm + {i, 1'b0};
          j <= j + 1'd1;
        end
        jc <= jc + 1'd1;
        if (jc == 6'd30) st <= S_ID2;
      end
      S_ID2: begin
        vr_we <= 1'b1;
        vr_wa <= {tc, cur[tc], i};
        vr_wd <= 27'(macc >>> 29);
        i <= i + 1'd1;
        if (i == 5'd31) begin
          if (!tc) begin tc <= 1'b1; st <= S_P0; end
          else begin i <= '0; c <= 1'b0; st <= S_SY0; end
        end else st <= S_ID0;
      end

      // ---- the window, both channels: output i of channel 0, then of channel 1, then the pair
      S_SY0:
        if (mute || !f_cnt[QW]) begin nt <= (i == 5'd16) ? 5'd1 : 5'd0; st <= S_SY1; end
      S_SY1: begin
        vr_ra <= {c, vblk, e[4:0]};
        w_hold <= wi_;
        sv[0] <= 1'b1;
        sfst[0] <= (nt == 5'd0) || (i == 5'd16 && nt == 5'd1);
        nt <= nt + ((i == 5'd16) ? 5'd2 : 5'd1);
        if (nt + ((i == 5'd16) ? 5'd2 : 5'd1) >= 5'd16) begin jc <= '0; st <= S_SY2; end
      end
      S_SY2: begin                                // the last sum is in after 5 clocks
        jc <= jc + 1'd1;
        if (jc == 6'd4) st <= S_SY3;
      end
      S_SY3: begin
        if (!c) begin
          lsmp <= sout;
          c <= 1'b1;
          st <= S_SY0;
        end else begin
          if (!mute) begin f_push <= 1'b1; f_wd <= {lsmp, sout}; end
          c <= 1'b0;
          i <= i + 1'd1;
          if (i == 5'd31) begin
            cur[0] <= cur[0] - 1'd1;
            cur[1] <= cur[1] - 1'd1;
            if (l == 2'd2) begin
              gi <= gi + 1'd1;
              if (gi == 4'd11) st <= S_OK;
              else st <= S_GR;
            end else begin
              l <= l + 1'd1; tc <= 1'b0;
              st <= S_P0;
            end
          end else st <= S_SY0;
        end
      end

      S_FAIL: begin done <= 1'b1; ok <= 1'b0; st <= S_IDLE; end
      S_OK:   begin done <= 1'b1; ok <= 1'b1; st <= S_IDLE; end
      default: st <= S_IDLE;
    endcase

    if (rst) begin
      st <= S_IDLE;
      rd_req <= 1'b0;
      wval <= 1'b0;
      odd_kind <= 1'b0;
      done <= 1'b0;
      ok <= 1'b0;
    end
  end
  assign busy = (st != S_IDLE);
  assign end_pos = pos;
  assign rd_addr = pos[25:5];
endmodule
