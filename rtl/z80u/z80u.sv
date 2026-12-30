// SPDX-License-Identifier: GPL-3.0-or-later
//
// z80u: a small Z80 for the Model 1 I/O board, as a microprogrammed machine.
//
// What it is for: the I/O board's Z80 (tv80s, about 830 ALM in the core) is far larger than the
// work it does. z80u has tv80s's ports and behaves as tv80s does at them, clock for clock, so
// that m1_ioz80's glue - which is tuned to tv80s's strobe timing - needs no change
// (tools/z80u_board.py writes the board with z80u, rtl/m1/m1_ioz80_u.sv).
//
// What "as tv80s" means (sim/z80u/tb_z80x2.sv compares the two on every clock):
//   - m1_n, mreq_n, iorq_n, rd_n, wr_n, halt_n and A are equal on every clock;
//   - dout is equal in every write cycle from the clock tv80s sets it (the enable that ends T1)
//     to the end of the cycle, which covers the clock m1_ioz80 takes it on. Outside write
//     cycles tv80s shows whatever its B bus held (the source register of the last opcode); z80u
//     keeps the last byte written.
//   - the reference is tv80s (Mode 0, T2Write 1, IOWait 1, no refresh), not a real Z80: flags,
//     T-states and bus cycles are tv80's, including RRD's stray read cycle, LD A,R reading 0
//     with LD A,I's flags, the block I/O instructions' flags, IM 2 on ED 77.
//
// How it works. The registers live in one 16 x 16 LUT RAM (BC DE HL IX, BC' DE' HL' IY, A and
// A' in the low bytes of two words, PC, SP, WZ, I) with one registered read address; F and F'
// are flip-flops. There is one 16-bit adder (register + 0, +-1, -2 or a signed byte) and one
// 8-bit ALU working on a register byte and the temporary T. A microprogram
// (tools/z80u_ucode.py, plain logic in z80u_urom.sv, no block RAM) does one small step per
// clock:
//   - a word marked W waits for the clock enable and acts ON that edge, so the W words are the
//     T-state boundaries (one with `skip` lets one enable pass first and so stands for two
//     T-states): everything the pins show changes in W words only (A, dout, m1_n; the strobes
//     follow one clock later, as tv80s registers them);
//   - the words between two W words run on the clocks between two enables. There are at most
//     three of them, so
//
//         THE CLOCK ENABLE MUST NOT COME MORE OFTEN THAN EVERY EIGHTH CLOCK
//
//     for the machine to be equal to tv80s. The I/O board's 16/297 (4 MHz of 74.25) is one in 18.6,
//     with a second program one in 9.3. If an enable comes before the current word can take it, `late`
//     is raised (and stays) and the enable is lost: the T-state is longer, nothing else (the second
//     board, Wing War's, has its enables at 1/2 and runs like that, still faster than the real one). Fewer
//     enables (m1_ioz80 holds cen low to wait for the firmware fetch) are never a problem.
//   - a word that writes the ALU's result into a register byte takes two clocks (`ph`, 2026-12-30;
//     until then one, and enables could come every fourth clock): the result is registered in its
//     first clock (p_q) and written in its second. From the microprogram's ROM through the ALU into
//     the register file in one clock was the path most builds of the core failed timing on.
//
// An instruction: the words at FETCH are T1 to T3 of every M1 cycle (PC + 1, the opcode at the
// end of T2). At the end of T3 the sequencer goes to the opcode's entry (z80u_disp, registered)
// or first to a routine that many instructions share: the rest of M1 with HL as the address,
// the read of one or two immediate bytes, the displacement of (IX+d). The last word of an
// instruction puts PC on A and goes to FETCH, or to the interrupt acknowledge.
//
// Three things are a clock later than the word that causes them, for the clock rate: the
// microword itself is registered (read while the word before it executes), the flags of an ALU
// word are made in the clock after it, and the conditions of jumps come from a register. The
// microprogram is written for that (no word reads F right after an ALU word), and for the
// register file: a LUT RAM's output is not defined in the clock after a write to the address
// it reads, and no bypass is built, so no word reads a register in the clock after a word
// wrote it (checked in simulation: `rwhaz`).
//
// Fields of a microword (28 bits, see tools/z80u_ucode.py):
//   ra   new read address of the register file (and which byte of the word T and the ALU use);
//        by name, or from the opcode's register fields. HL is IX or IY after DD/FD until the
//        displacement has been read; DE and HL may be swapped (EX DE,HL flips a bit per
//        register set, as the real chip does, EXX and EX AF,AF' likewise).
//   ts   T <- the addressed register byte, the data bus (the read at the end of T2), F, 0, or
//        the RST vector
//   wr   register byte <- ALU, dout <- ALU, flags only, or addressed word / PC / SP / WZ <-
//        the adder
//   aux  the ALU's operation, or the adder's constant, or T's special source
//   wt   W; W and A <- the addressed register word; W and IR <- data bus; skip
//   nk   (W words) the T-state that starts here is a T1 with these strobes
//   spc  (other words) EXX, EX DE,HL, EX AF, HALT, DI, RETN, IM
//   seq  next, jump, jump or end on a condition (the opcode says which), end of instruction,
//        dispatch, return to the opcode's entry
//
// Timing rules of the pins, all tv80s's: an opcode fetch is T1..T4 and more, memory cycles are
// three T-states and more, I/O cycles have T1 twice and an interrupt acknowledge three times
// (tv80's automatic waits lengthen T1, not T2). /RD, /WR, /MREQ and /IORQ are low from one clock
// after T1 begins to one clock after it ends. Data is taken on the enable that ends T2, and
// only there (tb_z80x2 +glitch=1).
//
// Reset: reset_n is asynchronous for the pins and the state flip-flops as in tv80s; the
// register file's reset values (A, A', SP all ones, PC and I zero, as tv80's) are written by
// the microprogram while reset_n is low, which takes 16 clocks: reset_n must be low that
// long with the clock running, or the first enable must leave that time after it (m1_ioz80
// holds the enable for much longer). BC, DE, HL, IX, IY keep their contents, as tv80's.
//
// Not built, or not as tv80s:
//   - NMI (nmi_n is ignored), /WAIT (wait_n is ignored: m1_ioz80 stalls with cen), /BUSRQ
//     (ignored, busak_n is high), refresh (rfsh_n is high, R reads 0, as tv80s here);
//   - DD/FD CB d with a register operand (the undocumented copies; tv80 does not run them
//     properly either);
//   - DD/FD in front of INC DE or DEC DE: tv80 steps BC instead (a fault of its register
//     addressing); z80u steps DE, as the Z80 does;
//   - IM 0 with a 00 on the bus (tv80 then runs its IM 2 sequence without the vector).
//   An IM 0 acknowledge runs the opcode on the bus, as tv80 does; only RST and one-byte
//   instructions are verified.
//   The undocumented opcodes tv80 runs are run the same way: IXH/IXL/IYH/IYL, SLL, the ED
//   copies of NEG, RETN and IM, IN (C) without a register, OUT (C),0, ED opcodes without a
//   meaning as two NOPs, DD/FD in front of anything.

`timescale 1ns/1ps

// TWO PROGRAMS (DUAL = 1, 2026-11-23: the music board's Z80 program runs on the I/O board's Z80). The
// programs take turns, one instruction each: at the end of an instruction (never after a prefix or EI,
// whose effect reaches into the next opcode) the sequencer runs the words at CTX instead of starting the
// next M1 cycle: the context flips (`ctx`: the register file's other half, the other program's F, F',
// register set selects, interrupt flip-flops and mode, HALT), then PC of the other program goes to A and
// its instruction begins as after any end. The clock enable, the data bus and /INT are the current
// context's (cen/di/int_n for 0, cen1/di1/int_n1 for 1); the board outside must look at the strobes only
// while `ctx` is its own. The enable that ends an instruction's last T-state is one T-state of idle bus
// (strobes high) for that program before the switch; the reset values are written for both contexts
// (reset_n low for 34 clocks or more). With DUAL = 0 nothing of this exists: the machine of before.
module z80u #(
  parameter bit DUAL = 1'b0
) (
  input  logic        reset_n,
  input  logic        clk,
  input  logic        cen,
  input  logic        wait_n,      // ignored
  input  logic        int_n,
  input  logic        nmi_n,       // ignored
  input  logic        busrq_n,     // ignored
  output logic        m1_n,
  output logic        mreq_n,
  output logic        iorq_n,
  output logic        rd_n,
  output logic        wr_n,
  output logic        rfsh_n,
  output logic        halt_n,
  output logic        busak_n,
  output logic [15:0] A,
  input  logic  [7:0] di,
  output logic  [7:0] dout,
  output logic        late,        // simulation and debug: an enable came too early
  // the second program (DUAL)
  input  logic        dual_on,     // the second program exists (else the first runs alone, as with DUAL = 0)
  input  logic        cen1,
  input  logic        int_n1,
  input  logic  [7:0] di1,
  output logic        ctx          // the program whose turn it is
);
  import z80u_upkg::*;

  assign rfsh_n  = 1'b1;
  assign busak_n = 1'b1;

  // ------------------------------------------------------------------ the microword
  // The word is registered: it is read from the microprogram while the word before it
  // executes, so the program's logic and the data path each have a clock of their own.
  logic [UAW-1:0] upc = '1, upc_d;   // power-up: outside the reset words, so reset starts them
  // the microword of the next address, registered in the ROM (z80u_urom_r: a block ROM, 2026-11-22)
  logic [27:0]    uw;
  logic           adv;               // the next word is taken
  z80u_urom_r urom (.clk, .en(adv), .a(upc_d), .q(uw));
  wire [4:0] f_ra  = uw[4:0];
  wire [1:0] f_ts  = uw[6:5];
  wire [2:0] f_wr  = uw[9:7];
  wire [3:0] f_aux = uw[13:10];
  wire [1:0] f_wt  = uw[15:14];
  wire       f_skp = uw[16];
  wire [2:0] f_ns  = uw[19:17];
  wire [2:0] f_seq = uw[22:20];
  wire [4:0] f_t   = uw[27:23];

  // ------------------------------------------------------------------ state
  logic  [7:0] IR, T, F, Fp;
  logic        skp;                // a W word with skip has seen its first enable
  logic  [1:0] iset;               // 0 none, 1 CB, 2 ED
  logic  [1:0] xy;                 // 0 HL, 1 IX, 2 IY
  logic        xy_ind;             // the displacement has been read
  logic        alt = 1'b0, af_alt = 1'b0;
  logic  [1:0] exdh = 2'b00;       // DE and HL swapped, per register set
  logic        iff1, iff2, halt, intcyc, int_s, zf;
  logic  [1:0] im;
  logic  [2:0] bst;                // the current T-state's strobes
  logic  [3:0] ra;
  logic        bs, self, nowr;     // low byte; F stands for the byte; register code 6

  wire isw = (f_wt != WT_IMM);
  wire rst = !reset_n;
  // the current context's enable, data bus and /INT
  logic       ctx_r = 1'b0, swd = 1'b0, rp = 1'b0;
  assign ctx = ctx_r;
  wire        cen_x   = (DUAL && ctx_r) ? cen1 : cen;
  wire  [7:0] di_x    = (DUAL && ctx_r) ? di1 : di;
  wire        int_n_x = (DUAL && ctx_r) ? int_n1 : int_n;
  // a word that writes an ALU result into a register byte: not in its first clock (p_q is not there yet)
  logic       ph = 1'b0;
  wire wrb = (f_wr == WR_RFB);
  wire rdy = !wrb || ph;
  wire cen_w = cen_x && isw && rdy;    // the enable, where the word can take it
  wire fire = cen_w && (!f_skp || skp);
  wire en  = rst ? (upc < U_RWAIT && rdy) : isw ? fire : rdy;
  assign adv = rst ? rdy : en;
  always_ff @(posedge clk) ph <= !adv;

  // ------------------------------------------------------------------ what the opcode says
  wire is36   = (iset == 2'd0) && (IR == 8'h36);
  wire iscb   = (iset == 2'd0) && (IR == 8'hCB);
  wire xyimm  = is36 || iscb;
  wire memwr  = (iset == 2'd0) && (IR[7:3] == 5'b01110 || IR == 8'h36);
  wire pfx    = (iset == 2'd0) && (IR == 8'hCB || IR == 8'hED || IR == 8'hDD || IR == 8'hFD);
  wire is_ei  = (iset == 2'd0) && (IR == 8'hFB);
  wire xyact  = (xy != 2'd0) && !xy_ind;

  logic cc;
  always_comb begin
    case (IR[5:4])
      2'd0: cc = F[6];
      2'd1: cc = F[0];
      2'd2: cc = F[2];
      default: cc = F[7];
    endcase
    cc = cc ~^ IR[3];              // IR[3] = 0 asks for the flag clear
  end
  // The condition is registered: the flags it reads are older than two clocks wherever the
  // microprogram asks for it.
  logic cond, cond_c;
  always_ff @(posedge clk) cond <= cond_c;
  always_comb begin
    if (iset[1])                   // block instructions: repeat?
      cond_c = IR[4] && (IR[1] ? !F[6] : IR[0] ? (!F[6] && !zf) : !zf);
    else if (IR[7])                // JP, CALL, RET with or without a condition
      cond_c = IR[0] || cc;
    else if (IR[5])                // JR cc
      cond_c = (IR[4] ? F[0] : F[6]) ~^ IR[3];
    else                           // JR, DJNZ
      cond_c = IR[3] || !zf;
  end

  // ------------------------------------------------------------------ register file
  (* ramstyle = "MLAB, no_rw_check" *) logic [15:0] rf [0:(DUAL ? 31 : 15)];
  logic [15:0] rf_q;
  wire  [4:0]  rf_ra = {ctx_r, ra};
  assign rf_q = rf[DUAL ? rf_ra : 5'(ra)];
  wire [7:0] rfb = bs ? rf_q[7:0] : rf_q[15:8];

  // the new read address
  logic [3:0] n_ra;
  logic       n_bs, n_self, n_nowr;
  logic [1:0] pr;                  // a register pair by number
  logic       pr_on, pr3_sp;
  always_comb begin
    n_ra = 4'd10; n_bs = 1'b0; n_self = 1'b0; n_nowr = 1'b0;
    pr = 2'd0; pr_on = 1'b0; pr3_sp = 1'b0;
    case (f_ra)
      RA_PCH:  begin n_ra = 4'd10; end
      RA_PCL:  begin n_ra = 4'd10; n_bs = 1'b1; end
      RA_SP:   begin n_ra = 4'd11; end
      RA_WZH:  begin n_ra = 4'd12; end
      RA_WZL:  begin n_ra = 4'd12; n_bs = 1'b1; end
      RA_AF:   begin pr = 2'd3; pr_on = 1'b1; n_bs = 1'b1; end
      RA_AFH:  begin pr = 2'd3; pr_on = 1'b1; end
      RA_SSS:  begin pr = IR[2:1]; pr_on = 1'b1; n_bs = IR[0]; end
      RA_DDD:  begin pr = IR[5:4]; pr_on = 1'b1; n_bs = IR[3]; n_nowr = (IR[5:3] == 3'd6); end
      RA_RPH:  begin pr = IR[5:4]; pr_on = 1'b1; pr3_sp = 1'b1; end
      RA_RPL:  begin pr = IR[5:4]; pr_on = 1'b1; pr3_sp = 1'b1; n_bs = 1'b1; end
      RA_RP2H: begin pr = IR[5:4]; pr_on = 1'b1; n_bs = (IR[5:4] == 2'd3); end
      RA_RP2L: begin pr = IR[5:4]; pr_on = 1'b1; n_bs = 1'b1; n_self = (IR[5:4] == 2'd3); end
      RA_HLH:  begin pr = 2'd2; pr_on = 1'b1; end
      RA_HLL:  begin pr = 2'd2; pr_on = 1'b1; n_bs = 1'b1; end
      RA_BCH:  begin pr = 2'd0; pr_on = 1'b1; end
      RA_DE:   begin pr = 2'd1; pr_on = 1'b1; end
      RA_IREG: begin n_ra = 4'd13; n_bs = 1'b1; end
      default: ;
    endcase
    if (pr_on) begin
      case (pr)
        2'd0: n_ra = {1'b0, alt, 2'd0};
        2'd1: n_ra = {1'b0, alt, exdh[alt], !exdh[alt]};
        2'd2: n_ra = xyact ? {1'b0, xy[1], 2'd3} : {1'b0, alt, !exdh[alt], exdh[alt]};
        default: n_ra = pr3_sp ? 4'd11 : {3'b100, af_alt};
      endcase
    end
  end

  // ------------------------------------------------------------------ adder
  wire wr16 = f_wr[2];
  logic [15:0] kx;
  always_comb begin
    kx = 16'd0;
    if (wr16) begin
      case (f_aux[2:0])
        K_INC:   kx = 16'd1;
        K_DEC:   kx = 16'hffff;
        K_SX:    kx = {{8{T[7]}}, T};
        K_PM:    kx = IR[3] ? 16'hffff : 16'd1;
        K_FINC:  kx = {15'd0, !halt};
        K_XYI:   kx = {15'd0, xyimm};
        K_DEC2:  kx = 16'hfffe;
        default: kx = 16'd0;
      endcase
    end
  end
  wire [15:0] sum = rf_q + kx;

  // ------------------------------------------------------------------ ALU
  // The result is registered (p_q) and used in the word's second clock; the flags are made from it in the clock after
  // (p_*), so the microprogram never reads F in the word that follows an ALU word.
  logic [7:0] q, fn, p_q;
  logic       inh, both, qz, hf, cf, vf, a_sub;
  logic       p_v, p_hf, p_cf, p_vf, p_sub;
  logic [3:0] p_alu;
  wire  [3:0] alu = f_aux;
  z80u_alu   u_alu (.alu, .IR, .iset, .rfb, .T, .F, .q, .hf, .cf, .vf, .a_sub, .inh, .both);
  z80u_flags u_flg (.alu(p_alu), .IR, .iset, .q(p_q), .hf(p_hf), .cf(p_cf), .vf(p_vf),
                    .a_sub(p_sub), .T, .F, .zf, .iff2, .fn, .qz);

  // ------------------------------------------------------------------ register file write
  wire        we   = en && (wr16 || (wrb && !self && !nowr && !inh));
  wire [3:0]  wa   = (f_wr == WR_PC) ? 4'd10 : (f_wr == WR_SP) ? 4'd11 : (f_wr == WR_WZ) ? 4'd12 : ra;
  wire [15:0] wd   = {(wrb && (!bs || both)) ? p_q : sum[15:8], (wrb && (bs || both)) ? p_q : sum[7:0]};
  wire  [4:0]  rf_wa = {ctx_r, wa};
  always_ff @(posedge clk) if (we) rf[DUAL ? rf_wa : 5'(wa)] <= wd;

  // The LUT RAM gives a word written in one clock from the next clock but one on (no bypass
  // is built): the microprogram never reads a register in the clock after it wrote it.
  // synthesis translate_off
  logic       h_we = 1'b0, rwhaz = 1'b0;
  logic [3:0] h_wa;
  wire        h_rd = wr16 || (wrb && !both && !self) || (f_ts == TS_RFB && !self && !nowr) ||
                     (f_wt == WT_WA);
  always_ff @(posedge clk) begin
    h_we <= we; h_wa <= wa;
    if (reset_n && en && h_rd && h_we && h_wa == ra && !rwhaz) begin
      rwhaz <= 1'b1;
      $display("z80u: register %0d read in the clock after its write (microprogram word %0d)", ra, upc);
    end
  end
  // synthesis translate_on

  // ------------------------------------------------------------------ sequencer
  // The entry table and what the sequencer decides from it are registered: they are used at
  // the end of T3 at the earliest, an enable after the opcode came.
  logic [1:0]     d_pre, d_pre_c;
  logic [UAW-1:0] d_ent, d_ent_c, d_first, t_adr, upc_n;
  logic           int_take;
  z80u_disp disp (.iset, .ir(IR), .pre(d_pre_c), .ent(d_ent_c));
  z80u_tgt  tgt  (.t(f_t), .a(t_adr));
  always_ff @(posedge clk) begin
    d_pre <= d_pre_c; d_ent <= d_ent_c;
    if (xyact && (d_pre_c == 2'd1 || iscb)) d_first <= U_XYD;
    else if (d_pre_c == 2'd1)               d_first <= is36 ? U_IMM36 : U_MEMHL;
    else if (d_pre_c[1])                    d_first <= U_IMM;
    else                                    d_first <= d_ent_c;
    int_take <= iff1 && int_s && !pfx && !is_ei;
  end

  wire end_now = isw && (f_seq == SEQ_END || (f_seq == SEQ_CE && !cond));
  // (DUAL) this end hands over to the other program; the context flips in the word at U_CTX
  wire end_sw  = DUAL && dual_on && end_now && !pfx && !is_ei && !swd;
  wire ctx_tgl = DUAL && !rst && en && upc == U_CTX;
  // the other context's flip-flops
  logic [7:0] s_F = 8'hff, s_Fp;
  logic       s_alt = 1'b0, s_af_alt = 1'b0, s_iff1 = 1'b0, s_iff2 = 1'b0, s_halt = 1'b0;
  logic [1:0] s_exdh = 2'b00, s_im = 2'd0;

  always_comb begin
    upc_n = upc + 1'b1;
    case (f_seq)
      SEQ_JMP:  upc_n = t_adr;
      SEQ_CJ:   if (!cond) upc_n = t_adr;
      SEQ_RET:  upc_n = d_ent;
      SEQ_RET1: if (!d_pre[0]) upc_n = d_ent;
      SEQ_DISP: upc_n = (intcyc && im == 2'd2) ? U_INT2 : d_first;
      default: ;
    endcase
    if (end_now) upc_n = end_sw ? U_CTX : int_take ? U_INTA : U_FETCH;
  end

  // In reset: once through the reset words, then wait at their end (the T0 word).
  // (DUAL: the reset words run twice, for context 0 and then for context 1; rp: the first pass is over)
  assign upc_d = rst ? ((upc < U_RWAIT) ? upc + 1'b1 :
                        (upc == U_RWAIT) ? ((DUAL && !rp) ? U_RESET : U_RWAIT) : U_RESET) : upc_n;
  always_ff @(posedge clk) if (adv) begin
    upc <= upc_d;
  end
  always_ff @(posedge clk) begin
    if (rst) begin
      swd <= 1'b0;
      if (upc > U_RWAIT) begin ctx_r <= 1'b0; rp <= 1'b0; end
      else if (upc == U_RWAIT && DUAL) begin ctx_r <= !rp; rp <= 1'b1; end
    end else begin
      if (ctx_tgl) begin ctx_r <= !ctx_r; swd <= 1'b1; end
      if (en && end_now && !end_sw) swd <= 1'b0;
    end
  end

  // ------------------------------------------------------------------ data path registers
  always_ff @(posedge clk) begin
    if (rst) begin alt <= 1'b0; s_alt <= 1'b0; s_Fp <= 8'hff; end   // tv80 resets its register set select (F' is FF after reset)
    if (ctx_tgl) begin
      alt <= s_alt; af_alt <= s_af_alt; exdh <= s_exdh; Fp <= s_Fp;
      s_alt <= alt; s_af_alt <= af_alt; s_exdh <= exdh; s_Fp <= Fp;
    end
    if (p_v && p_alu == ALU_DECN) zf <= qz;      // DJNZ: B became 0
    p_q <= q;                                    // (every clock: the word's second clock writes it, the flags' clock uses it)
    if (en) begin
      if (f_ra != RA_KEEP) begin
        ra <= n_ra; bs <= n_bs; self <= n_self; nowr <= n_nowr;
      end
      case (f_ts)
        TS_RFB:  T <= self ? F : nowr ? 8'd0 : rfb;
        TS_DI:   T <= di_x;
        TS_SPEC: T <= f_aux[1] ? {2'b00, IR[5:3], 3'b000} : f_aux[0] ? 8'd0 : F;
        default: ;
      endcase
      if (wr16 && f_wr == WR_RF16 && !ra[3] && ra[1:0] == 2'd0) zf <= (sum == 16'd0);
      p_hf <= hf; p_cf <= cf; p_vf <= vf; p_sub <= a_sub; p_alu <= alu;
      if (!isw) begin
        case (f_ns)
          SPC_AFX:  begin af_alt <= !af_alt; Fp <= F; end
          SPC_EXX:  alt <= !alt;
          SPC_EXDH: exdh[alt] <= !exdh[alt];
          default: ;
        endcase
      end
    end
  end

  // the next T-state's strobes
  logic [2:0] nk;
  always_comb begin
    nk = f_ns;
    if (f_ns == NK_MEMX) nk = memwr ? NK_WR : NK_RD;
    if (f_ns == NK_XY6)  nk = xyimm ? NK_RD : NK_NONE;
    if (end_now)         nk = end_sw ? NK_NONE : int_take ? NK_INTA : NK_RD;
  end

  always_ff @(posedge clk or negedge reset_n) begin
    if (!reset_n) begin
      A <= 16'd0; dout <= 8'd0; IR <= 8'd0; F <= 8'hff;
      iset <= 2'd0; xy <= 2'd0; xy_ind <= 1'b0;
      iff1 <= 1'b0; iff2 <= 1'b0; im <= 2'd0; halt <= 1'b0; intcyc <= 1'b0; int_s <= 1'b0;
      bst <= 3'd0; m1_n <= 1'b1; halt_n <= 1'b1;
      rd_n <= 1'b1; wr_n <= 1'b1; mreq_n <= 1'b1; iorq_n <= 1'b1;
      late <= 1'b0; skp <= 1'b0; p_v <= 1'b0;
      s_F <= 8'hff; s_iff1 <= 1'b0; s_iff2 <= 1'b0; s_im <= 2'd0; s_halt <= 1'b0;
    end else begin
      // as tv80s: registered from the T-state on every clock
      rd_n   <= !(bst == NK_RD || bst == NK_IOR);
      wr_n   <= !(bst == NK_WR || bst == NK_IOW);
      mreq_n <= !(bst == NK_RD || bst == NK_WR);
      iorq_n <= !(bst == NK_IOR || bst == NK_IOW || bst == NK_INTA);
      if (cen_x) int_s <= !int_n_x;
      if (cen_x && !cen_w) late <= 1'b1;
      p_v <= 1'b0;
      if (p_v) F <= fn;
      if (cen_w) skp <= f_skp && !skp;
      if (cen_w && !fire) begin bst <= 3'd0; halt_n <= halt_n || !halt; end

      if (en) begin
        // flags and the output register
        if (!isw && f_ns == SPC_AFX) F <= Fp;
        else if (wrb && self) F <= T;
        else if (f_wr == WR_RFB || f_wr == WR_DOUT || f_wr == WR_FONLY) p_v <= 1'b1;
        if (f_wr == WR_DOUT) dout <= q;
        if (wr16 && f_wr == WR_WZ && f_aux[2:0] == K_SX) xy_ind <= 1'b1;

        if (!isw) begin
          case (f_ns)
            SPC_HALT: halt <= 1'b1;
            SPC_DI:   begin iff1 <= 1'b0; iff2 <= 1'b0; end
            SPC_RETN: iff1 <= iff2;
            SPC_IM:   im <= !IR[4] ? 2'd0 : (IR[3] || IR[0]) ? 2'd2 : 2'd1;
            default: ;
          endcase
        end else begin
          bst    <= nk;
          halt_n <= (end_now && !end_sw) ? !halt : (halt_n || !halt);   // tv80 sets its halt flip-flop as the instruction ends
          if (f_wt == WT_WA) A <= rf_q;
          // the opcode after DD/FD CB d comes without M1
          if (f_ts == TS_DI && f_wt != WT_WIR && iscb && xy_ind) begin
            IR <= di_x; iset <= 2'd1;
          end
          if (f_wt == WT_WIR) begin
            m1_n <= 1'b1;
            IR   <= intcyc ? (im == 2'd1 ? 8'hff : im == 2'd2 ? 8'hc3 : di_x) : halt ? 8'h00 : di_x;
            // the prefixes, as tv80 keeps them: decided by the opcode that is leaving
            iset <= 2'd0;
            if (iset == 2'd0 && (IR == 8'hDD || IR == 8'hFD)) xy <= IR[5] ? 2'd2 : 2'd1;
            else if (iscb) iset <= 2'd1;
            else begin
              xy <= 2'd0; xy_ind <= 1'b0;
              if (iset == 2'd0 && IR == 8'hED) iset <= 2'd2;
            end
            if (is_ei) begin iff1 <= 1'b1; iff2 <= 1'b1; end
          end
          if (end_now && !end_sw) begin
            m1_n   <= 1'b0;
            intcyc <= int_take;
            if (int_take) begin iff1 <= 1'b0; iff2 <= 1'b0; halt <= 1'b0; end
          end
        end
      end
      if (ctx_tgl) begin                         // (DUAL) the other program's flip-flops; its /INT at once
        F <= s_F; iff1 <= s_iff1; iff2 <= s_iff2; im <= s_im; halt <= s_halt;
        s_F <= p_v ? fn : F;                     // (the flags of an ALU operation in the instruction's last word)
        s_iff1 <= iff1; s_iff2 <= iff2; s_im <= im; s_halt <= halt;
        int_s <= ctx_r ? !int_n : !int_n1;
        intcyc <= 1'b0;
      end
    end
  end

endmodule

// The ALU's result. X (rfb) is the addressed register byte, T the temporary. The operation is
// the microword's code and, where the code says so, the opcode's fields.
module z80u_alu (
  input  logic [3:0] alu,
  input  logic [7:0] IR,
  input  logic [1:0] iset,
  input  logic [7:0] rfb, T, F,
  output logic [7:0] q,
  output logic       hf, cf, vf, a_sub,
  output logic       inh,          // the result is not written (CP, BIT)
  output logic       both          // the result goes to both bytes of the register word
);
  import z80u_upkg::*;
  logic [7:0] ap, aq;
  logic       a_cin;
  logic [2:0] op3;
  logic       un_inc, cb, neg, a16, arith, logic_op, rot, daa;
  logic       d_a1, d_a2;
  logic [8:0] asum;
  logic [7:0] rotq, mask;

  always_comb begin
    cb     = (alu == ALU_UN) && iset[0];
    un_inc = ((alu == ALU_UN) && !iset[0]) || alu == ALU_DECF || alu == ALU_DECN;
    neg    = (alu == ALU_ACCOP) && iset[1];
    a16    = (alu == ALU_A16L) || (alu == ALU_A16H);
    daa    = (alu == ALU_ACCOP) && !iset[1] && (IR[5:3] == 3'd4);
    rot    = ((alu == ALU_ACCOP) && !iset[1] && !IR[5]) || (cb && IR[7:6] == 2'd0);
    // the operation of the 8-bit group: ADD ADC SUB SBC AND XOR OR CP
    op3 = IR[5:3];
    if (a16) op3 = iset[1] ? {1'b0, !IR[3], 1'b1} : {2'b00, (alu == ALU_A16H)};
    arith    = (alu == ALU_IRALU || a16) && (!op3[2] || op3 == 3'd7);
    logic_op = (alu == ALU_IRALU) && op3[2] && op3 != 3'd7;

    d_a1 = (T[3:0] > 4'd9) || F[4];
    d_a2 = (T > 8'h99) || F[0];

    // the adder's operands
    ap = rfb; aq = T; a_sub = 1'b0; a_cin = 1'b0;
    if (arith) begin
      a_sub = op3[1];
      a_cin = op3[1] ^ (!op3[2] && op3[0] && F[0]);
    end
    if (alu == ALU_CPB) begin a_sub = 1'b1; a_cin = 1'b1; end
    if (un_inc) begin                // INC, DEC: T + 0 + 1, T + FF + 0
      ap = T; aq = 8'd0;
      a_sub = (alu != ALU_UN) || IR[0];
      a_cin = !a_sub;
    end
    if (neg) begin ap = 8'd0; a_sub = 1'b1; a_cin = 1'b1; end
    if (daa) begin
      ap = T; aq = {1'b0, d_a2, d_a2, 2'b00, d_a1, d_a1, 1'b0};
      a_sub = F[1]; a_cin = F[1];
    end
    asum = {1'b0, ap} + {1'b0, a_sub ? ~aq : aq} + {8'd0, a_cin};
    hf = asum[4] ^ ap[4] ^ aq[4];                   // tv80: H = half carry, inverted for SUB
    cf = asum[8] ^ a_sub;
    vf = asum[8] ^ asum[7] ^ ap[7] ^ aq[7] ^ a_sub; // carry out ^ carry into bit 7

    // rotates and shifts
    if (!IR[3]) rotq = {T[6:0], IR[5] ? IR[4] : IR[4] ? F[0] : T[7]};
    else        rotq = {IR[5] ? (!IR[4] && T[7]) : IR[4] ? F[0] : T[0], T[7:1]};
    mask = 8'd1 << IR[5:3];

    q = asum[7:0];
    if (logic_op) begin
      case (op3[1:0])
        2'd0:    q = rfb & T;
        2'd1:    q = rfb ^ T;
        default: q = rfb | T;
      endcase
    end
    if (rot) q = rotq;
    if (cb && IR[7:6] != 2'd0) q = IR[6] ? (T | mask) : (T & ~mask);
    if (cb && IR[7:6] == 2'd1) q = T & mask;
    if (alu == ALU_ACCOP && !iset[1] && IR[5:3] == 3'd5) q = ~T;
    if (alu == ALU_ACCOP && !iset[1] && IR[5:4] == 2'd3) q = T;
    if (alu == ALU_PASS || alu == ALU_PASS16 || alu == ALU_INF || alu == ALU_LDAI) q = T;
    if (alu == ALU_RXDM) q = IR[3] ? {T[3:0], rfb[3:0]} : {rfb[3:0], T[7:4]};
    if (alu == ALU_RXDA) q = {rfb[7:4], IR[3] ? T[7:4] : T[3:0]};

    inh  = (alu == ALU_IRALU && IR[5:3] == 3'd7) || (cb && IR[7:6] == 2'd1);
    both = (alu == ALU_PASS16);
  end
endmodule

// The flags of an ALU word, a clock after it: from the registered result and carries, and from
// T, F and the opcode, which the word after an ALU word leaves alone. As tv80_alu and tv80_core
// make them. S Z Y H X P N C.
module z80u_flags (
  input  logic [3:0] alu,
  input  logic [7:0] IR,
  input  logic [1:0] iset,
  input  logic [7:0] q, T, F,
  input  logic       hf, cf, vf, a_sub,
  input  logic       zf, iff2,
  output logic [7:0] fn,
  output logic       qz
);
  import z80u_upkg::*;
  logic [2:0] op3;
  logic       a16, arith, par, rotc, b1, d_a2;
  always_comb begin
    a16 = (alu == ALU_A16L) || (alu == ALU_A16H);
    op3 = IR[5:3];
    if (a16) op3 = iset[1] ? {1'b0, !IR[3], 1'b1} : {2'b00, (alu == ALU_A16H)};
    arith = !op3[2] || op3 == 3'd7;
    par  = ~^q;
    qz   = (q == 8'd0);
    rotc = IR[3] ? T[0] : T[7];
    b1   = hf && !q[0];
    d_a2 = (T > 8'h99) || F[0];

    fn = F;
    case (alu)
      ALU_IRALU, ALU_A16L, ALU_A16H: begin
        if (arith) begin
          fn = {q[7], qz, q[5], hf, q[3], vf, a_sub, cf};
          if (op3 == 3'd7) begin fn[5] = T[5]; fn[3] = T[3]; end
          if (alu == ALU_A16H && iset[1]) fn[6] = qz && F[6];
          if (a16 && !iset[1]) begin fn[7] = F[7]; fn[6] = F[6]; fn[2] = F[2]; end
        end else
          fn = {q[7], qz, q[5], (op3[1:0] == 2'd0), q[3], par, 1'b0, 1'b0};
      end
      ALU_UN: begin
        if (!iset[0]) fn = {q[7], qz, q[5], hf, q[3], vf, a_sub, F[0]};
        else if (IR[7:6] == 2'd0) fn = {q[7], qz, q[5], 1'b0, q[3], par, 1'b0, rotc};
        else if (IR[7:6] == 2'd1)
          fn = {q[7], qz, (IR[2:0] != 3'd6) && T[5], 1'b1, (IR[2:0] != 3'd6) && T[3], qz, 1'b0, F[0]};
      end
      ALU_DECF: fn = {q[7], qz, q[5], hf, q[3], vf, a_sub, cf};
      ALU_ACCOP: begin
        if (iset[1]) fn = {q[7], qz, q[5], hf, q[3], vf, a_sub, cf};
        else case (IR[5:3])
          3'd0, 3'd1, 3'd2, 3'd3: fn = {F[7:6], q[5], 1'b0, q[3], F[2], 1'b0, rotc};
          3'd4: fn = {q[7], qz, q[5], F[1] ? (F[4] && T[3:0] <= 4'd5) : (T[3:0] > 4'd9), q[3], par,
                      F[1], d_a2};
          3'd5: fn = {F[7:6], q[5], 1'b1, q[3], F[2], 1'b1, F[0]};
          3'd6: fn = {F[7:6], T[5], 1'b0, T[3], F[2], 1'b0, 1'b1};
          default: fn = {F[7:6], T[5], F[0], T[3], F[2], 1'b0, !F[0]};
        endcase
      end
      ALU_BT:   fn = {F[7:6], q[1], 1'b0, q[3], !zf, 1'b0, F[0]};
      ALU_CPB:  fn = {q[7], qz, q[1] ^ b1, hf, q[3] ^ (b1 && !q[1] && !q[2]), !zf, 1'b1, F[0]};
      ALU_INF:  fn = {q[7], qz, F[5], 1'b0, F[3], par, 1'b0, F[0]};
      ALU_LDAI: fn = {q[7], qz, F[5], 1'b0, F[3], iff2, 1'b0, F[0]};
      ALU_RXDA: fn = {q[7], qz, q[5], 1'b0, q[3], par, 1'b0, F[0]};
      default: ;
    endcase
  end
endmodule
