// SPDX-License-Identifier: GPL-3.0-or-later
//
// m68u: a 68000 for the Model 1 sound board, as a microprogrammed machine.
//
// What it is for: the sound board's 68000 (fx68k, about 1,640 ALM) takes a third of the board.
// m68u does the same work on a 32-bit data path with one micro-operation per clock, with the
// same pins as fx68k (a drop-in for m2_sound_board) and with the same bus timing to the clock.
//
// Two halves:
//
// THE BUS SIDE is fx68k's own timing logic, copied: the two clock enables (enPhi1, enPhi2: the
// 68000's clock is the enables' rate), the micro-cycle phases T1..T4 and the wait (T0), the bus
// cycle phases S0..S7 with AS, UDS, LDS, R/W and the function code, the synchronisers of DTACK,
// VPA and the interrupt lines, the interrupt-pending logic and the E clock with VPA's cycle
// termination. A micro-cycle (one real micro-instruction of the 68000) lasts two 68000 clocks,
// longer while it waits for a bus cycle. fx68k takes each micro-instruction's bus behaviour from
// the 68000's nanocode; here it comes from the microprogram's SYNC words.
//
// THE EXECUTION SIDE is a microprogram (tools/m68u_ucode.py) on a fast clock: four of its clocks
// per 68000 clock on the sound board (40 MHz, 10 MHz 68000). Its words do the instruction's
// arithmetic; a SYNC word stands for one real micro-instruction of the 68000 and waits for that
// micro-instruction's T1. It carries the micro-instruction's bus attributes (bus cycle start,
// read or write, waits for the cycle's end, where the read data goes, byte, function code, IR
// <- IRC and the interrupt latch), which the microassembler takes from the real chip's micro-
// and nanocode (tools/m68_urom.py). So the sequence of real micro-instructions of every
// instruction - MAME's m68000, which is generated from the same micro- and nanocode, lists it -
// is reproduced exactly, and with it the bus cycles, their order, their clock and the cycle
// count of the instruction. The words between two SYNC words are free in number as long as they
// fit into the micro-cycle (eight fast clocks; the microassembler checks the straight paths).
// If the execution side is late at a T1, the micro-cycle is stretched (and dbg_late raised): the
// machine then stays correct but is no longer cycle-exact. It needs four fast clocks per 68000
// clock, as on the sound board.
//
// The microprogram runs in two stages: a word is fetched (uw) while the one before it executes
// (ew). The fetched word decides where the program goes on - so a branch sees the results of the
// words up to two before it - and names the registers it reads, which the register file (LUT RAM
// with a registered read address) delivers when it executes. The dispatch to the next instruction
// is decided by the executing word, at its T1, as the 68000's own sequencer does; it costs a
// clock.
//
// Microword (70 bits; tools/m68u_ucode.py writes m68u_um0..2.mem with 20 bits each, um3 with 10):
//   [9:0]   adr    target of jump/call/branch, base of a dispatch
//   [12:10] seq    0 next, 1 jump, 2 call, 3 return, 4 dispatch, 5 branch, 6 call a dispatch,
//                  7 trap (an instruction that is not built: dbg_trap, the machine stops)
//   [17:13] cond   condition of a branch (see the sequencer), [18] inverts it. A dispatch's key
//                  is [15:13]: 0 the next instruction (the opcode table, or the interrupt),
//                  1 the source EA {mode = 7, mode or register}, 2 MOVE's destination EA
//                  (8 classes), 3 a control EA (8 classes), 4 ird[11:9], 5 ird[7:6],
//                  6 ird[2:0], 7 the kind of shift {type, direction}
//   [23:19] scls   0, or a SYNC word: it begins a real micro-instruction and waits for its T1.
//                  The kind names that micro-instruction's bus attributes in m68u_sync.mem
//                  (bits LSB first): start (a bus cycle starts; address from MAR, or from this
//                  word's result), wr (it writes; MDR is taken at T3), stop (the micro-
//                  instruction lasts until the bus cycle ends), cap (2: the data read goes to
//                  IRC, DBIN), fcu (2: the function-code bits, as fx68k's microLatch[16:15]), bb
//                  (byte-sized if the instruction is), irirc (IR <- IRC at T1 and the interrupt
//                  level latched), grp1 (the pending interrupt latched at T3)
//   [26:24] asel   register file address A: 0 const ca, 1 Dx, 2 Ax, 3 Dy, 4 Ay, 5 the source
//                  operand's register (Dn, An, or DT for an immediate or a long word from
//                  memory), 6 MOVE's destination register, 7 the index register named by IRC
//   [31:27] ca
//   [34:32] bsel   the same for address B
//   [39:35] cb     the constant for B, also the small constant on the B bus
//   [41:40] asrc   A bus: 0 register file, 1 zero, 2 SH, 3 DBIN
//   [45:42] bsrc   B bus: 0 register file, 1 DBIN, 2 the byte or word source operand (DBIN
//                  from memory, else the register), 3 and 6 the (An)+ -(An) increment of the
//                  source and of MOVE's destination, 4 IRC, 5 IRC sign-extended, 7 IRC [7:0]
//                  sign-extended, 8 cb, 9 the quick constant (ird[11:9], 0 = 8), 10 ird[7:0]
//                  sign-extended, 11 SR, 12 SH, 13 the interrupt's vector address, 14 the bit
//                  mask 1 << B[4:0] of the register file, 15 the interrupt acknowledge's address
//   [49:46] alu    0 add, 1 sub, 2 addx, 3 subx, 4 and, 5 or, 6 eor, 7 pass B, 8 sign-extend B
//                  at the size, 9 not B, 10 {A[31:16], B[15:0]}, 11 rsub (B - A), 12 swap B's
//                  halves, 13 pass A, 14 and-not, 15 the instruction's own (from the opcode,
//                  with its flags; a CMP writes nothing)
//   [51:50] sz     0 byte, 1 word, 2 long, 3 the instruction's
//   [54:52] wdst   the result to: 1 register file address A, 2 address B, 3 FA, 4 AT, 5 T0,
//                  6 T1, 7 DT
//   [55]    mrg    ... keeping the bits above the size (a data register written by byte or word)
//   [57:56] mar    MAR <- 1 the result, 2 the A bus
//   [59:58] mdr    MDR <- 1 the result's low half, 2 its high half
//   [62:60] flg    flags: 1 XNZVC, 2 NZVC, 3 NZ (V = C = 0), 4 XNZVC with Z kept unless the
//                  result is not zero, 5 Z only, 6 from the shifter, 7 CCR <- result [4:0]
//   [65:63] smd    shift SH by one at the size: 1 lsl (asl), 2 lsr, 3 asr, 4 rol, 5 ror, 6 roxl,
//                  7 roxr (CNT counts down)
//   [69:66] misc   1 SH <- result, 2 CNT <- result, 3 SR <- result, 4 X <- C, 5 the shifter's
//                  flags cleared (a shift starts), 6 IRQ: the new SR (S set, T cleared, the mask
//                  <- the level), 7 MOVEM's mask <- result, 8 the shifter's C <- X (ROXL ROXR by
//                  0), 9 IRD <- IR, 10 the mask's lowest bit cleared, 11 SH <- A[15:0] * B[15:0], 12 CNT <- 15 +
//                  the number of ones in result [15:0]. Register file address 31
//                  (a constant) is the register of the mask's lowest bit; a word sees the mask as
//                  the word two before it left it.
//
// The dispatch table (m68u_dtab.mem): the microprogram's entry for each opcode's [15:6].
//
// NOT BUILT (they trap): MULS DIVU DIVS, MOVEM other than MOVEM.L list,-(An) and
// MOVEM.L (An)+,list (other modes are not told apart: they would run as these), MOVEP, ABCD SBCD NBCD, ADDX SUBX on
// -(An), CMPM, CHK, TAS, TRAP TRAPV ILLEGAL and the line-A/F opcodes, LINK UNLK, MOVE USP,
// RESET STOP RTR, PEA with an index, user mode (an SR write that clears S traps), the trace
// exception, bus and address errors (BERR is not looked at; an odd word access is not caught),
// bus arbitration (BR, BG). A VPA (6800) cycle outside the interrupt acknowledge ends as in fx68k
// (the logic is its) but is not checked.
module m68u #(
    parameter int UA = 10                 // microprogram address bits
) (
    input  logic        clk,
    input  logic        HALTn,            // not used (no single step)
    input  logic        extReset,         // the board's reset
    input  logic        pwrUp,            // ... at power-up (fx68k's meaning)
    input  logic        enPhi1, enPhi2,   // the 68000's clock: the next clock is PHI1 or PHI2
    output logic        eRWn, ASn, LDSn, UDSn,
    output logic        E, VMAn,
    output logic        FC0, FC1, FC2,
    output logic        BGn,
    output logic        oRESETn, oHALTEDn,
    input  logic        DTACKn, VPAn,
    input  logic        BERRn,            // not used
    input  logic        BRn, BGACKn,      // not used (no bus arbitration)
    input  logic        IPL0n, IPL1n, IPL2n,
    input  logic [15:0] iEdb,
    output logic [15:0] oEdb,
    output logic [23:1] eab,
    output logic        dbg_trap,         // an instruction without microprogram, or user mode
    output logic        dbg_late          // the execution side was late at a T1 (sticky)
);

  localparam int UW = 70;

  // ================================================================== microprogram
  logic [19:0] um0 [0:(1<<UA)-1];
  logic [19:0] um1 [0:(1<<UA)-1];
  logic [19:0] um2 [0:(1<<UA)-1];
  logic [9:0]  um3 [0:(1<<UA)-1];
  logic [9:0]  stab [0:31];             // the bus attributes of the kinds of SYNC word
  logic [UA-1:0] dtab [0:1023];
  logic [UW-1:0] uw;                    // the fetched word: it executes next
  logic [UW-1:0] ew;                    // the executing word
  logic [UA-1:0] upc, upc_next;         // the address of uw, of the word fetched next
  logic          adv;                   // the executing word finishes this clock
  logic          rst;
  logic          e_disp;                // the executing word dispatches the next instruction
  assign rst = extReset | pwrUp;

  always_ff @(posedge clk) begin
    if (adv || rst) begin
      uw[19:0]  <= um0[upc_next];
      uw[39:20] <= um1[upc_next];
      uw[59:40] <= um2[upc_next];
      uw[69:60] <= um3[upc_next];
    end
  end
  // The next instruction is chosen by the executing word, at its T1 (the 68000's sequencer does
  // so): the word fetched behind it is dropped, a clock of bubble.
  always_ff @(posedge clk) begin
    if (rst) ew <= '0;
    else if (adv) ew <= e_disp ? '0 : uw;
  end

  // the executing word's fields
  wire [UA-1:0] u_adr  = ew[UA-1:0];
  wire [2:0]    u_seq  = ew[12:10];
  wire [2:0]    u_key  = ew[15:13];     // a dispatch's key shares the condition's bits
  wire [4:0]    u_scls = ew[23:19];     // the kind of SYNC word (0: none)
  wire          u_sync = u_scls != 5'd0;
  wire          u_start, u_wr, u_stop, u_bb, u_irirc, u_grp1;
  wire [1:0]    u_cap, u_fcu;
  assign {u_grp1, u_irirc, u_bb, u_fcu, u_cap, u_stop, u_wr, u_start} = stab[u_scls];
  wire [4:0]    u_cb   = ew[39:35];
  wire [1:0]    u_asrc = ew[41:40];
  wire [3:0]    u_bsrc = ew[45:42];
  wire [3:0]    u_alu  = ew[49:46];
  wire [1:0]    u_sz   = ew[51:50];
  wire [2:0]    u_wdst = ew[54:52];
  wire          u_mrg  = ew[55];
  wire [1:0]    u_mar  = ew[57:56];
  wire [1:0]    u_mdr  = ew[59:58];
  wire [2:0]    u_flg  = ew[62:60];
  wire [2:0]    u_smd  = ew[65:63];
  wire [3:0]    u_misc = ew[69:66];
  assign e_disp = u_seq == 3'd4 && u_key == 3'd0;
  // the fetched word's fields: where it goes on, the registers it reads
  wire [UA-1:0] f_adr  = uw[UA-1:0];
  wire [2:0]    f_seq  = uw[12:10];
  wire [4:0]    f_cond = uw[17:13];
  wire          f_inv  = uw[18];
  wire [2:0]    f_key  = uw[15:13];
  wire [2:0]    f_asel = uw[26:24];
  wire [4:0]    f_ca   = uw[31:27];
  wire [2:0]    f_bsel = uw[34:32];
  wire [4:0]    f_cb   = uw[39:35];

  // ================================================================== bus side (fx68k)
  // The micro-cycle phases. T4 is followed by T1 unless the micro-cycle waits (wclk): then by
  // T0, which returns to T4 on the next PHI2.
  typedef enum logic [2:0] {T0, T1, T2, T3, T4} ts_t;
  ts_t ts;
  logic wait_bus, be_i, r_berr;
  wire  ready = u_sync && !rst;                     // the execution side waits at a T1
  wire  wclk  = wait_bus || !be_i || !ready;
  wire  en_t1 = enPhi1 && ts == T4 && !wclk;
  wire  en_t3 = enPhi1 && ts == T2;
  wire  en_t4 = enPhi2 && (ts == T0 || ts == T3);
  always_ff @(posedge clk) begin
    if (pwrUp) ts <= T0;
    else unique case (ts)
      T0: if (enPhi2) ts <= T4;
      T1: if (enPhi2) ts <= T2;
      T2: if (enPhi1) ts <= T3;
      T3: if (enPhi2) ts <= T4;
      default: if (enPhi1) ts <= wclk ? T0 : T1;
    endcase
  end
  // the execution side is late if T4 would end while it still works
  always_ff @(posedge clk) begin
    if (rst) dbg_late <= 1'b0;
    else if (enPhi1 && ts == T4 && !wait_bus && be_i && !ready) dbg_late <= 1'b1;
  end

  // synchronisers, as fx68k's
  logic       r_dtack, vpa_i;
  logic [2:0] r_ipl, i_ipl;
  always_ff @(posedge clk) begin
    if (pwrUp) begin
      r_berr <= 1'b0; be_i <= 1'b0;
    end else if (enPhi2) begin
      r_dtack <= DTACKn;
      r_berr  <= BERRn;
      r_ipl   <= ~{IPL2n, IPL1n, IPL0n};
      i_ipl   <= r_ipl;
    end else if (enPhi1) begin
      vpa_i <= VPAn;
      be_i  <= r_berr;
    end
  end

  // The attributes of the executing real micro-instruction, taken at its T1.
  logic c_wr, c_grp1;
  logic [1:0] c_cap;

  // the bus cycle (fx68k's busControl without bus errors, retries, read-modify-write and
  // arbitration)
  typedef enum logic [2:0] {SRESET, SIDLE, S0, S2, S4, S6} bp_t;
  bp_t  bp, bp_next;
  logic i_stop, addr_oe, wend, is_wr, bc_byte;
  logic r_as, r_lds, r_uds, r_rwn;
  logic aob0;
  wire  can_start = en_t1 && u_start;
  wire  bus_end   = !r_dtack || i_stop;
  wire  bc_done   = bp == S6;
  always_comb begin
    unique case (bp)
      SRESET:  bp_next = SIDLE;
      S0:      bp_next = S2;
      S2:      bp_next = S4;
      S4:      bp_next = bus_end ? S6 : S4;
      S6:      bp_next = can_start ? S0 : SIDLE;
      default: bp_next = can_start ? S0 : SIDLE;
    endcase
  end
  wire bus_ending = bp_next == SIDLE || bp_next == S0;
  assign wait_bus = wend && !bc_done;
  always_ff @(posedge clk) begin
    if (extReset) bp <= SRESET;
    else if (enPhi1) bp <= bp_next;
  end
  always_ff @(posedge clk) begin
    if (extReset) begin
      addr_oe <= 1'b0;
      r_as <= 1'b1; r_uds <= 1'b1; r_lds <= 1'b1; r_rwn <= 1'b1;
    end else begin
      if (enPhi2 && bp == S0) addr_oe <= 1'b1;
      else if (enPhi1 && bus_ending) addr_oe <= 1'b0;
      if (enPhi1 && bus_ending) r_rwn <= 1'b1;
      else if (enPhi1 && is_wr && bp == S0) r_rwn <= 1'b0;
      if (enPhi1 && bp == S0) r_as <= 1'b0;
      else if (enPhi2 && bc_done) r_as <= 1'b1;
      if (enPhi1 && bp == S0 && !is_wr) begin
        r_uds <= bc_byte && aob0;
        r_lds <= bc_byte && !aob0;
      end else if (enPhi1 && is_wr && bp == S2) begin
        r_uds <= bc_byte && aob0;
        r_lds <= bc_byte && !aob0;
      end else if (enPhi2 && bc_done) begin
        r_uds <= 1'b1; r_lds <= 1'b1;
      end
    end
  end
  assign ASn = r_as;
  assign UDSn = r_uds;
  assign LDSn = r_lds;
  assign eRWn = r_rwn;

  // E clock and VMA: a cycle with VPA and without DTACK ends with E (6800 peripheral cycle)
  logic [3:0] e_cnt;
  logic       r_vma;
  assign VMAn = r_vma;
  wire  x_vma = !r_vma && e_cnt == 4'd8;
  always_ff @(posedge clk) begin
    if (pwrUp) begin
      E <= 1'b0; e_cnt <= 4'd0; r_vma <= 1'b1;
    end
    if (enPhi2) begin
      if (e_cnt == 4'd9) E <= 1'b0;
      else if (e_cnt == 4'd5) E <= 1'b1;
      e_cnt <= (e_cnt == 4'd9) ? 4'd0 : e_cnt + 4'd1;
    end
    if (enPhi2 && addr_oe && !vpa_i && e_cnt == 4'd3) r_vma <= 1'b0;
    else if (enPhi1 && e_cnt == 4'd0) r_vma <= 1'b1;
  end
  always_ff @(posedge clk) begin
    if (extReset) i_stop <= 1'b0;
    else if (enPhi2) i_stop <= x_vma || (vpa_i && !r_berr);
  end

  assign BGn = 1'b1;
  assign oRESETn = 1'b1;
  assign oHALTEDn = 1'b1;

  // ================================================================== instruction registers
  logic [15:0] irc, ir, ird, dbin, dob, mdr;
  logic [23:0] mar;
  // the status register
  logic f_t, f_s, f_x, f_n, f_z, f_v, f_c;
  logic [2:0] f_i;
  wire  [15:0] sr = {f_t, 1'b0, f_s, 2'b00, f_i, 3'b000, f_x, f_n, f_z, f_v, f_c};

  // what fx68k's IRD decoder says of the instruction: PC-relative (for the function code) and
  // byte-sized (for the bus)
  wire [3:0] line = ird[15:12];
  wire is_reg_shift = line == 4'he && ird[7:6] != 2'b11;
  wire is_pc_rel = (&ird[5:3]) && !(is_reg_shift && ird[5]) && !ird[2] && ird[1];
  logic is_byte;
  always_comb begin
    unique case (line)
      4'h0: is_byte = (ird[8] && ird[5:4] != 2'b00) || (ird[11:8] == 4'b1000 && ird[5:4] != 2'b00) ||
                      (ird[8:7] == 2'b10 && ird[5:3] == 3'b001) ||
                      (ird[8:6] == 3'b000 && !(ird[11:8] == 4'b1000 && ird[5:4] == 2'b00));
      4'h1: is_byte = 1'b1;
      4'h4: is_byte = ird[7:6] == 2'b00 || ird[11:6] == 6'b101011;
      4'h5: is_byte = ird[7:6] == 2'b00 || (ird[7:6] == 2'b11 && ird[5:3] != 3'b001);
      4'h8, 4'h9, 4'hb, 4'hc, 4'hd, 4'he: is_byte = ird[7:6] == 2'b00;
      default: is_byte = 1'b0;
    endcase
  end
  // the size of the instruction's operation: 0 byte, 1 word, 2 long
  logic [1:0] isz;
  always_comb begin
    if (line == 4'h1) isz = 2'd0;
    else if (line == 4'h2) isz = 2'd2;
    else if (line == 4'h3) isz = 2'd1;
    else if ((line == 4'h9 || line == 4'hb || line == 4'hd) && ird[7:6] == 2'b11) isz = ird[8] ? 2'd2 : 2'd1;
    else if (is_byte) isz = 2'd0;
    else if (ird[7:6] == 2'b11) isz = 2'd1;
    else isz = ird[7:6];
  end

  // function code, taken when a bus cycle starts
  logic [2:0] r_fc;
  assign {FC2, FC1, FC0} = r_fc;
  wire  iac = r_fc == 3'b111;

  // ================================================================== interrupts (fx68k)
  logic int_pend, prev_nmi, r_irq, irq_t1, avia;
  logic [2:0] inl;
  wire  nmi = i_ipl == 3'b111;
  wire  ipl_stable = i_ipl == r_ipl;
  wire  ipl_comp = i_ipl > f_i;
  always_ff @(posedge clk) begin
    if (extReset) begin
      int_pend <= 1'b0; prev_nmi <= 1'b0;
    end else if (enPhi2) begin
      prev_nmi <= nmi;
      if (ipl_stable && ((nmi && !prev_nmi) || ipl_comp)) int_pend <= 1'b1;
      else if ((inl == 3'b111 && iac) || (ipl_stable && !nmi && !ipl_comp)) int_pend <= 1'b0;
    end
    // the level, taken at T1 of the micro-instruction that moves IRC to IR
    if (extReset) inl <= 3'b111;
    else if (en_t1 && u_irirc) inl <= i_ipl;
    // autovector: VPA during the acknowledge (kept until the next acknowledge starts)
    if (en_t1 && u_start && u_fcu == 2'b11) avia <= 1'b0;
    else if (en_t4 && iac && !vpa_i) avia <= 1'b1;
    if (extReset) r_irq <= 1'b0;
    else if (en_t3 && c_grp1) r_irq <= int_pend;
    // the next instruction or the interrupt: decided at T1, as the 68000's sequencer does
    if (en_t1) irq_t1 <= r_irq;
  end

  // ================================================================== register file
  // 32 words in LUT RAM, two copies for two read ports: 0-7 D0-D7, 8-15 A0-A7 (A7 the active
  // stack pointer), 16 USP, 17-31 the microprogram's. The RAM registers its read address: the
  // addresses are those of the fetched word, taken when it moves on to execute. A result
  // written in the same clock is not in the RAM's output yet: it comes from wq (the bypass).
  (* ramstyle = "MLAB, no_rw_check" *) logic [31:0] rfa [0:31];
  (* ramstyle = "MLAB, no_rw_check" *) logic [31:0] rfb [0:31];
  logic [4:0]  a_adr, b_adr;            // the executing word's
  logic [4:0]  a_adr_n, b_adr_n;        // the fetched word's
  logic [31:0] rf_a, rf_b, qa, qb, wq;
  logic        byp_a, byp_b;
  localparam logic [4:0] R_DT = 5'd19;           // the microprogram's data temporary
  // the source operand's register: Dn, An, or DT (where an immediate or a long word from
  // memory is put together)
  wire [4:0] src_reg = (ird[5:3] == 3'd0) ? {2'b00, ird[2:0]} : (ird[5:3] == 3'd1) ? {2'b01, ird[2:0]} : R_DT;
  wire [4:0] mov_reg = {1'b0, ird[8:6] != 3'd0, ird[11:9]};   // MOVE's destination register
  // MOVEM's register list: mm holds the mask word; the register of its lowest set bit is register
  // file address 31 (constant ca or cb). The list of a -(An) destination is written A7 first.
  function automatic logic [4:0] ones16(input logic [15:0] v);
    ones16 = 5'd0;
    for (int i = 0; i < 16; i++) ones16 = ones16 + 5'(v[i]);
  endfunction
  logic [15:0] mm;
  logic [3:0]  mm_idx;
  always_comb begin
    mm_idx = 4'd0;
    for (int i = 15; i >= 0; i--) if (mm[i]) mm_idx = 4'(i);
  end
  wire [4:0] mm_reg = {1'b0, (ird[5:3] == 3'd4) ? ~mm_idx : mm_idx};
  always_comb begin
    unique case (f_asel)
      3'd0: a_adr_n = (f_ca == 5'd31) ? mm_reg : f_ca;
      3'd1: a_adr_n = {2'b00, ird[11:9]};
      3'd2: a_adr_n = {2'b01, ird[11:9]};
      3'd3: a_adr_n = {2'b00, ird[2:0]};
      3'd4: a_adr_n = {2'b01, ird[2:0]};
      3'd5: a_adr_n = src_reg;
      3'd6: a_adr_n = mov_reg;
      default: a_adr_n = {1'b0, irc[15:12]};
    endcase
    unique case (f_bsel)
      3'd0: b_adr_n = (f_cb == 5'd31) ? mm_reg : f_cb;
      3'd1: b_adr_n = {2'b00, ird[11:9]};
      3'd2: b_adr_n = {2'b01, ird[11:9]};
      3'd3: b_adr_n = {2'b00, ird[2:0]};
      3'd4: b_adr_n = {2'b01, ird[2:0]};
      3'd5: b_adr_n = src_reg;
      3'd6: b_adr_n = mov_reg;
      default: b_adr_n = {1'b0, irc[15:12]};
    endcase
  end
  // the read address the RAM takes this clock: the fetched word's when it moves on
  wire [4:0] a_rd = adv ? a_adr_n : a_adr;
  wire [4:0] b_rd = adv ? b_adr_n : b_adr;
  logic        rf_we;
  logic [4:0]  w_adr;
  logic [31:0] rf_wd;
  always_ff @(posedge clk) begin
    if (rf_we) begin
      rfa[w_adr] <= rf_wd;
      rfb[w_adr] <= rf_wd;
    end
    a_adr <= a_rd;
    b_adr <= b_rd;
    byp_a <= rf_we && w_adr == a_rd;
    byp_b <= rf_we && w_adr == b_rd;
    wq <= rf_wd;
  end
  assign qa = rfa[a_adr];
  assign qb = rfb[b_adr];
  assign rf_a = byp_a ? wq : qa;
  assign rf_b = byp_b ? wq : qb;
  // a byte or word operand from memory (it is in DBIN when the tail runs)
  wire src_mem = ird[5:4] != 2'b00 && !(ird[5:3] == 3'd7 && ird[2]);

  // ================================================================== buses and ALU
  logic [31:0] sh;                      // shift register
  logic [5:0]  cnt;
  logic [1:0]  sz;
  assign sz = (u_sz == 2'd3) ? isz : u_sz;
  logic [31:0] a_bus, b_bus;
  wire  [7:0]  vec = avia ? {5'b00011, f_i} : irc[7:0];     // the interrupt's vector number
  // the increment of (An)+ and -(An): the size in bytes, two for a byte on A7
  wire [2:0] inc_s = (sz == 2'd0) ? ((ird[2:0] == 3'd7) ? 3'd2 : 3'd1) : (sz == 2'd1) ? 3'd2 : 3'd4;
  wire [2:0] inc_d = (sz == 2'd0) ? ((ird[11:9] == 3'd7) ? 3'd2 : 3'd1) : (sz == 2'd1) ? 3'd2 : 3'd4;
  always_comb begin
    unique case (u_asrc)
      2'd0: a_bus = rf_a;
      2'd1: a_bus = 32'd0;
      2'd2: a_bus = sh;
      default: a_bus = {16'd0, dbin};
    endcase
    unique case (u_bsrc)
      4'd0:  b_bus = rf_b;
      4'd1:  b_bus = {16'd0, dbin};
      4'd2:  b_bus = src_mem ? {16'd0, dbin} : rf_b;  // the source operand of a byte or word
      4'd3:  b_bus = {29'd0, inc_s};
      4'd4:  b_bus = {16'd0, irc};
      4'd5:  b_bus = {{16{irc[15]}}, irc};
      4'd6:  b_bus = {29'd0, inc_d};
      4'd7:  b_bus = {{24{irc[7]}}, irc[7:0]};
      4'd8:  b_bus = {27'd0, u_cb};
      4'd9:  b_bus = {28'd0, ird[11:9] == 3'd0, ird[11:9]};
      4'd10: b_bus = {{24{ird[7]}}, ird[7:0]};
      4'd11: b_bus = {16'd0, sr};
      4'd12: b_bus = sh;
      4'd13: b_bus = {22'd0, vec, 2'b00};
      4'd14: b_bus = 32'd1 << rf_b[4:0];
      default: b_bus = {28'hfffffff, f_i, 1'b0};    // the interrupt acknowledge's address
    endcase
  end

  // The instruction's own operation (alu 15), from the opcode: A op B, with A the
  // destination (or zero for NEG, NEGX, CLR, NOT) and B the source.
  logic [3:0] i_alu;
  logic [2:0] i_flg;
  logic       i_nowr;                   // CMP: the result is not kept
  always_comb begin
    i_alu = 4'd0; i_flg = 3'd1; i_nowr = 1'b0;
    unique case (line)
      4'h0: if (ird[8] || ird[11:8] == 4'b1000) begin              // BCHG BCLR BSET
              i_alu = (ird[7:6] == 2'd1) ? 4'd6 : (ird[7:6] == 2'd2) ? 4'd14 : 4'd5;
            end else unique case (ird[11:9])
        3'd0: begin i_alu = 4'd5; i_flg = 3'd3; end            // ORI
        3'd1: begin i_alu = 4'd4; i_flg = 3'd3; end            // ANDI
        3'd2: i_alu = 4'd1;                                    // SUBI
        3'd5: begin i_alu = 4'd6; i_flg = 3'd3; end            // EORI
        3'd6: begin i_alu = 4'd1; i_flg = 3'd2; i_nowr = 1'b1; end   // CMPI
        default: ;                                             // ADDI
      endcase
      4'h4: unique case (ird[11:9])
        3'd0: begin i_alu = 4'd3; i_flg = 3'd4; end            // NEGX
        3'd1: begin i_alu = 4'd13; i_flg = 3'd3; end           // CLR: A (zero)
        3'd2: i_alu = 4'd1;                                    // NEG: 0 - B
        default: begin i_alu = 4'd9; i_flg = 3'd3; end         // NOT
      endcase
      4'h5: i_alu = ird[8] ? 4'd1 : 4'd0;                      // SUBQ, ADDQ
      4'h8: begin i_alu = 4'd5; i_flg = 3'd3; end              // OR
      4'h9, 4'hd: if (ird[8] && ird[7:6] != 2'b11 && ird[5:4] == 2'b00) begin
                    i_alu = (line == 4'h9) ? 4'd3 : 4'd2; i_flg = 3'd4;   // SUBX, ADDX
                  end else i_alu = (line == 4'h9) ? 4'd1 : 4'd0;           // SUB, ADD
      4'hb: if (ird[8] && ird[7:6] != 2'b11) begin i_alu = 4'd6; i_flg = 3'd3; end   // EOR
            else begin i_alu = 4'd1; i_flg = 3'd2; i_nowr = 1'b1; end              // CMP, CMPA
      4'hc: begin i_alu = 4'd4; i_flg = 3'd3; end              // AND
      default: i_alu = 4'd7;                                   // MOVE
    endcase
  end
  wire [3:0] alu = (u_alu == 4'd15) ? i_alu : u_alu;

  logic [31:0] ax, bx;
  logic        cin;
  wire  is_sub = alu == 4'd1 || alu == 4'd3 || alu == 4'd11;
  always_comb begin
    ax = a_bus; bx = b_bus; cin = 1'b0;
    unique case (alu)
      4'd1:  begin bx = ~b_bus; cin = 1'b1; end
      4'd2:  cin = f_x;
      4'd3:  begin bx = ~b_bus; cin = ~f_x; end
      4'd11: begin ax = ~a_bus; cin = 1'b1; end
      default: ;
    endcase
  end
  wire [32:0] sum = {1'b0, ax} + {1'b0, bx} + {32'd0, cin};
  logic [31:0] res;
  always_comb begin
    unique case (alu)
      4'd4:  res = a_bus & b_bus;
      4'd5:  res = a_bus | b_bus;
      4'd6:  res = a_bus ^ b_bus;
      4'd7:  res = b_bus;
      4'd8:  res = (sz == 2'd0) ? {{24{b_bus[7]}}, b_bus[7:0]} :
                   (sz == 2'd1) ? {{16{b_bus[15]}}, b_bus[15:0]} : b_bus;
      4'd9:  res = ~b_bus;
      4'd10: res = {a_bus[31:16], b_bus[15:0]};
      4'd12: res = {b_bus[15:0], b_bus[31:16]};
      4'd13: res = a_bus;
      4'd14: res = a_bus & ~b_bus;
      default: res = sum[31:0];
    endcase
  end
  // carry, overflow, sign and zero at the size
  wire c_raw = (sz == 2'd0) ? sum[8] ^ ax[8] ^ bx[8] :
               (sz == 2'd1) ? sum[16] ^ ax[16] ^ bx[16] : sum[32];
  wire a_m   = (sz == 2'd0) ? ax[7]  : (sz == 2'd1) ? ax[15]  : ax[31];
  wire b_m   = (sz == 2'd0) ? bx[7]  : (sz == 2'd1) ? bx[15]  : bx[31];
  wire r_m   = (sz == 2'd0) ? res[7] : (sz == 2'd1) ? res[15] : res[31];
  wire r_z   = (sz == 2'd0) ? res[7:0] == 8'd0 : (sz == 2'd1) ? res[15:0] == 16'd0 : res == 32'd0;
  wire r_c   = c_raw ^ is_sub;
  wire r_v   = (a_m == b_m) && (r_m != a_m);

  wire keep = !(u_alu == 4'd15 && i_nowr);        // a CMP writes nothing
  assign rf_we = adv && u_wdst != 3'd0 && keep;
  wire [2:0] flg = (u_alu == 4'd15 && u_flg != 3'd0) ? i_flg : u_flg;
  // where the result goes: address A, address B, or FA, AT, T0, T1, DT
  always_comb begin
    unique case (u_wdst)
      3'd2: w_adr = b_adr;
      3'd3: w_adr = 5'd17;
      3'd4: w_adr = 5'd18;
      3'd5: w_adr = 5'd20;
      3'd6: w_adr = 5'd21;
      3'd7: w_adr = 5'd19;
      default: w_adr = a_adr;
    endcase
  end
  assign rf_wd = !u_mrg ? res :
                 (sz == 2'd0) ? {rf_a[31:8], res[7:0]} :
                 (sz == 2'd1) ? {rf_a[31:16], res[15:0]} : res;

  // ================================================================== shifter
  // SH moves by one bit per word; C, X and V of the shift are gathered as it goes.
  logic s_c, s_v;                       // the bit shifted out last; the sign changed (ASL)
  wire  sh_m  = (sz == 2'd0) ? sh[7] : (sz == 2'd1) ? sh[15] : sh[31];
  wire  sh_m1 = (sz == 2'd0) ? sh[6] : (sz == 2'd1) ? sh[14] : sh[30];
  logic [31:0] sh_l, sh_r;              // SH one to the left (bit 0 = fill_l), to the right
  logic fill_l, fill_r;
  always_comb begin
    unique case (u_smd)
      3'd4:    fill_l = sh_m;           // rol
      3'd6:    fill_l = f_x;            // roxl
      default: fill_l = 1'b0;
    endcase
    unique case (u_smd)
      3'd3:    fill_r = sh_m;           // asr
      3'd5:    fill_r = sh[0];          // ror
      3'd7:    fill_r = f_x;            // roxr
      default: fill_r = 1'b0;
    endcase
    sh_l = {sh[30:0], fill_l};
    sh_r = {fill_r, sh[31:1]};
    if (sz == 2'd0) sh_r[7]  = fill_r;
    if (sz == 2'd1) sh_r[15] = fill_r;
  end
  wire sh_left = u_smd == 3'd1 || u_smd == 3'd4 || u_smd == 3'd6;

  // ================================================================== state
  logic        u_z, u_n, u_c;           // the last result, for the microprogram's branches
  logic [4:0]  u_b;                     // its low bits
  // ASL is the one shift whose V tells whether the sign changed on the way
  wire  is_asl = line == 4'he && ird[8] && ((ird[7:6] == 2'b11) ? ird[10:9] == 2'b00 : ird[4:3] == 2'b00);
  always_ff @(posedge clk) begin
    if (rst) begin
      dbg_trap <= 1'b0;
    end else begin
      if (adv) begin
        // the last result, for branches: kept over words that only sequence or wait
        if (u_wdst != 3'd0 || u_flg != 3'd0 || u_mar != 2'd0 || u_mdr != 2'd0 || u_misc != 4'd0) begin
          u_z <= r_z; u_n <= r_m; u_c <= r_c; u_b <= res[4:0];
        end
        if (u_mar == 2'd1) mar <= res[23:0];
        else if (u_mar == 2'd2) mar <= a_bus[23:0];
        if (u_mdr == 2'd1) mdr <= res[15:0];
        else if (u_mdr == 2'd2) mdr <= res[31:16];
        // the flags: the ALU's by flg, the shifter's as it shifts, SR and CCR writes by misc
        unique case (flg)
          3'd1: begin f_x <= r_c; f_n <= r_m; f_z <= r_z; f_v <= r_v; f_c <= r_c; end
          3'd2: begin f_n <= r_m; f_z <= r_z; f_v <= r_v; f_c <= r_c; end
          3'd3: begin f_n <= r_m; f_z <= r_z; f_v <= 1'b0; f_c <= 1'b0; end
          3'd4: begin f_x <= r_c; f_n <= r_m; f_z <= f_z & r_z; f_v <= r_v; f_c <= r_c; end
          3'd5: f_z <= r_z;
          3'd6: begin f_n <= r_m; f_z <= r_z; f_v <= s_v; f_c <= s_c; end
          3'd7: begin f_x <= res[4]; f_n <= res[3]; f_z <= res[2]; f_v <= res[1]; f_c <= res[0]; end
          default: ;
        endcase
        if (u_smd != 3'd0 && u_smd != 3'd4 && u_smd != 3'd5) f_x <= sh_left ? sh_m : sh[0];
        unique case (u_misc)
          4'd3: begin                   // SR <- result
            f_t <= res[15]; f_s <= res[13]; f_i <= res[10:8];
            f_x <= res[4]; f_n <= res[3]; f_z <= res[2]; f_v <= res[1]; f_c <= res[0];
            if (!res[13]) dbg_trap <= 1'b1;          // user mode is not built
          end
          4'd4: f_x <= r_c;
          4'd6: begin f_t <= 1'b0; f_s <= 1'b1; f_i <= inl; end
          default: ;
        endcase
        if (u_seq == 3'd7) dbg_trap <= 1'b1;
        // the shifter
        if (u_smd != 3'd0) begin
          cnt <= cnt - 6'd1;
          if (sh_left) begin
            sh <= sh_l; s_c <= sh_m; s_v <= s_v | (is_asl && sh_m != sh_m1);
          end else begin
            sh <= sh_r; s_c <= sh[0];
          end
        end else begin
          if (u_misc == 4'd1) sh <= res;
          if (u_misc == 4'd2) cnt <= res[5:0];
          // MULU: the product at once (the microprogram waits as long as the 68000 takes: 16
          // steps and one more for every 1 of the source)
          if (u_misc == 4'd11) sh <= a_bus[15:0] * b_bus[15:0];
          if (u_misc == 4'd12) cnt <= 6'd15 + {1'b0, ones16(res[15:0])};   // (the loop word runs CNT + 1 times)
        end
        if (u_misc == 4'd5) begin s_c <= 1'b0; s_v <= 1'b0; end
        if (u_misc == 4'd8) s_c <= f_x;           // ROXL, ROXR by zero: C = X
        if (u_misc == 4'd9) ird <= ir;
        if (u_misc == 4'd7) mm <= res[15:0];
        if (u_misc == 4'd10) mm <= mm & (mm - 16'd1);     // the lowest register is done
        // the next instruction (or the interrupt before it): its opcode becomes the one decoded
        if (u_seq == 3'd4 && u_key == 3'd0) ird <= ir;
      end
    end
    if (pwrUp) begin f_t <= 1'b0; f_s <= 1'b1; f_i <= 3'd7; end
  end

  // ================================================================== bus data
  // IR <- IRC at T1 of the micro-instructions that say so; the data of a read is taken at the
  // PHI2 of S7 into IRC and/or DBIN (fx68k takes it on every PHI2 from T3; the last one counts).
  always_ff @(posedge clk) begin
    if (en_t1) begin
      c_wr <= u_wr; c_cap <= u_cap; c_grp1 <= u_grp1;
      if (u_irirc) ir <= irc;
      if (u_start) begin
        is_wr   <= u_wr;
        bc_byte <= u_bb && is_byte;
        r_fc    <= {f_s, u_fcu[1] | (~u_fcu[0] & is_pc_rel), u_fcu[0] | (~u_fcu[1] & ~is_pc_rel)};
        {eab, aob0} <= (u_mar == 2'd1) ? res[23:0] : (u_mar == 2'd2) ? a_bus[23:0] : mar;
      end
    end
    if (pwrUp) wend <= 1'b0;
    else if (enPhi2 && bc_done) wend <= 1'b0;
    else if (en_t1) wend <= u_stop;
    if (extReset) r_fc <= 3'd0;
    if (en_t3 && c_wr) dob <= bc_byte ? {mdr[7:0], mdr[7:0]} : mdr;
    if (enPhi2 && bc_done) begin
      if (c_cap[0]) irc <= iEdb;
      if (c_cap[1]) begin
        dbin[7:0]  <= (bc_byte && !aob0) ? iEdb[15:8] : iEdb[7:0];
        dbin[15:8] <= iEdb[15:8];
      end
    end
  end
  assign oEdb = dob;

  // ================================================================== sequencer
  // The next address is the fetched word's: its branch is decided while the word before it
  // executes, so it sees the flags and registers as the words up to two before it left them.
  // The dispatch to the next instruction is the executing word's (above).
  logic cc;                             // the condition of ird[11:8]
  always_comb begin
    unique case (ird[11:8])
      4'h0: cc = 1'b1;
      4'h1: cc = 1'b0;
      4'h2: cc = !f_c && !f_z;
      4'h3: cc = f_c || f_z;
      4'h4: cc = !f_c;
      4'h5: cc = f_c;
      4'h6: cc = !f_z;
      4'h7: cc = f_z;
      4'h8: cc = !f_v;
      4'h9: cc = f_v;
      4'ha: cc = !f_n;
      4'hb: cc = f_n;
      4'hc: cc = f_n == f_v;
      4'hd: cc = f_n != f_v;
      4'he: cc = !f_z && f_n == f_v;
      default: cc = f_z || f_n != f_v;
    endcase
  end
  // CNT as a branch sees it: the executing word may still count it down
  wire [5:0] cnt_eff = cnt - {5'd0, u_smd != 3'd0};
  logic cond;
  always_comb begin
    unique case (f_cond)
      5'd0:  cond = cc;
      5'd1:  cond = u_z;
      5'd2:  cond = u_n;
      5'd3:  cond = u_c;
      5'd4:  cond = cnt_eff == 6'd0;    // as the executing word leaves it
      5'd5:  cond = avia;
      5'd6:  cond = ird[8];
      5'd7:  cond = u_b[4];             // a bit number of 16 or more
      5'd8:  cond = src_mem;            // the source is a byte or word in memory
      5'd9:  cond = ird[5:4] == 2'b00;  // the EA is a register (Dn or An)
      5'd10: cond = f_x;
      5'd11: cond = isz == 2'd2;
      5'd12: cond = ird[5];             // a register shift's count is in a register
      5'd13: cond = irc[11];            // the index is a long word
      5'd14: cond = ird[4:3] == 2'b10;  // a register shift is ROXL or ROXR
      5'd15: cond = ird[7:0] == 8'd0;   // a branch with a word displacement
      5'd16: cond = ird[5:0] == 6'b111100;   // the EA is an immediate
      5'd17: cond = ird[3];             // An rather than Dn (modes 0 and 1)
      5'd18: cond = ird[5:3] == 3'd6;   // 4E70..4E77
      5'd19: cond = ird[9];             // MOVE to SR rather than to CCR
      5'd20: cond = mm == 16'd0;        // MOVEM's list is empty
      default: cond = 1'b0;
    endcase
    cond = cond ^ f_inv;
  end
  // the 3-bit classes of an EA for 8-word tables: MOVE's destination (memory, alterable) and a
  // control EA (JMP JSR LEA PEA); 7 is any other mode
  logic [2:0] dsta, ctl;
  always_comb begin
    unique case (ird[8:6])
      3'd2, 3'd3, 3'd4, 3'd5, 3'd6: dsta = ird[8:6] - 3'd2;
      3'd7:    dsta = (ird[11:10] == 2'b00) ? {2'b10, ird[9]} + 3'd1 : 3'd7;
      default: dsta = 3'd7;
    endcase
    unique case (ird[5:3])
      3'd2:    ctl = 3'd0;
      3'd5:    ctl = 3'd1;
      3'd6:    ctl = 3'd2;
      3'd7:    ctl = ird[2] ? 3'd7 : {1'b0, ird[1:0]} + 3'd3;
      default: ctl = 3'd7;
    endcase
  end
  logic [3:0] key;
  always_comb begin
    unique case (f_key)
      3'd1:    key = (ird[5:3] == 3'd7) ? {1'b1, ird[2:0]} : {1'b0, ird[5:3]};
      3'd2:    key = {1'b0, dsta};
      3'd3:    key = {1'b0, ctl};
      3'd4:    key = {1'b0, ird[11:9]};
      3'd5:    key = {2'b00, ird[7:6]};
      3'd6:    key = {1'b0, ird[2:0]};
      3'd7:    key = {1'b0, (ird[7:6] == 2'b11) ? ird[10:9] : ird[4:3], ird[8]};   // the kind of shift
      default: key = 4'd0;
    endcase
  end

  logic [UA-1:0] ustk [0:3];
  logic [1:0]    usp;
  logic [UA-1:0] dtab_q;
  always_ff @(posedge clk) dtab_q <= dtab[ir[15:6]];
  localparam logic [UA-1:0] IRQ_ENTRY = 'd2;        // the microprogram's interrupt routine
  // the interrupt is taken if it was pending at T1 of the dispatching micro-instruction (a
  // dispatch in the SYNC word itself sees the value of this very T1)
  wire irq_now = en_t1 ? r_irq : irq_t1;
  wire [UA-1:0] upc_inc = upc + 1'b1;
  always_comb begin
    if (e_disp) upc_next = irq_now ? IRQ_ENTRY : dtab_q;
    else unique case (f_seq)
      3'd1, 3'd2: upc_next = f_adr;
      3'd3:    upc_next = ustk[usp - 2'd1];
      3'd4, 3'd6: upc_next = f_adr | {{(UA-4){1'b0}}, key};
      3'd5:    upc_next = cond ? f_adr : upc_inc;
      3'd7:    upc_next = upc;
      default: upc_next = upc_inc;
    endcase
    if (rst) upc_next = '0;
  end
  assign adv = !u_sync || en_t1;
  always_ff @(posedge clk) begin
    if (rst) begin
      upc <= '0; usp <= 2'd0;
    end else if (adv) begin
      upc <= upc_next;
      if (!e_disp) begin                // the fetched word's call or return (unless dropped)
        if (f_seq == 3'd2 || f_seq == 3'd6) begin ustk[usp] <= upc_inc; usp <= usp + 2'd1; end
        if (f_seq == 3'd3) usp <= usp - 2'd1;
      end
    end
  end

  // The microprogram, the dispatch table: files made by tools/m68u_ucode.py. The synthesis
  // takes them from its project directory; a testbench loads the same files itself.
`ifdef ALTERA_RESERVED_QIS
  initial begin
    $readmemh("m68u_um0.mem", um0);
    $readmemh("m68u_um1.mem", um1);
    $readmemh("m68u_um2.mem", um2);
    $readmemh("m68u_um3.mem", um3);
    $readmemh("m68u_sync.mem", stab);
    $readmemh("m68u_dtab.mem", dtab);
  end
`endif

endmodule
