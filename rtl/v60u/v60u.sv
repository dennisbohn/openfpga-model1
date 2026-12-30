// SPDX-License-Identifier: GPL-3.0-or-later
//
// v60u: the NEC V60 as a microprogrammed machine.
//
// One 32-bit data path, steered by a microprogram, one micro-operation per clock at the
// Pocket's 74.25 MHz. The real V60 retires about 2.0 million instructions a second (MAME,
// Virtua Racing), which leaves 37 clocks per instruction; the microprogram spends them on a
// single adder, a one-bit shifter, one multiplier and one memory port instead of the parallel
// logic a hard-wired V60 needs.
//
// STATE OF THIS FILE: the data path and the sequencer. With the microprogram of
// tools/v60u_ucode.py they execute Virtua Racing's program from reset in step with MAME's V60:
// tools/sim_v60sys.sh compares the registers, the flags and the device reads after every
// instruction, 9.7 million instructions and 272 interrupts (the first 280 frames). What that
// program does not use has no microprogram and stops the machine (dbg_trap), or is noted as
// missing in the microprogram's comments. The microprogram, the opcode table and the register
// file's constants are RAM contents, so they do not change the logic (tools/measure.sh v60u).
//
// Timing of the sequencer: the microcode RAM has a registered address and an unregistered
// output. The word on its output (uw) decides the address that follows it while the word before
// it (ir) executes. A branch therefore sees the flags of the micro-operation two before it:
// between a micro-operation that sets a flag and the word that branches on it lies one other
// word. The same holds for a dispatch on a byte that a micro-operation fetched.
//
// The microword, 80 bits (four lanes of 20):
//   [10:0]  addr    target of jump/call/branch, base of a dispatch
//   [13:11] seq     0 next, 1 jump, 2 call, 3 return, 4 dispatch, 5 branch, 6 repeat, 7 trap
//   [18:14] cond    condition of a branch, [19] inverts it
//   [22:20] key     what a dispatch ORs into addr: 0 the opcode's entry from the opcode table
//                   (not ORed), 1 {m, mode byte [7:5]}, 2 mode byte [4:0], 3 mode byte [7:5],
//                   4 second mode byte [4:0], 5 flag byte [4:0], 6 the operands' classes,
//                   7 opcode [3:0]
//   [25:23] asel    register file address A: 0 const, 1 mode byte, 2 flag byte, 3 second mode
//                   byte, 4 operand 1's register, 5 operand 2's, 6 the privileged register
//                   with operand 2's number, 7 const with bit 0 = current operand
//   [31:26] ca      the constant for A
//   [34:32] bsel    the same for address B
//   [40:35] cb      the constant for B, also the small constant on the B bus
//   [42:41] asrc    A bus: 0 register file, 1 PC, 2 zero, 3 SH
//   [45:43] bsrc    B bus: 0 register file, 1 MDR, 2 instruction stream, 3 small (ksel),
//                   4 SL, 5 register file << size, 6 MAR, 7 IP
//   [47:46] ksel    small: 0 cb, 1 bytes of the size, 2 mode byte [3:0], 3 the flags
//                   CY OV S Z (cb[0] = 0) or the interrupt's vector times four (cb[0] = 1)
//   [51:48] alu     0 add, 1 sub, 2 rsub, 3 adc, 4 sbc, 5 and, 6 or, 7 xor, 8 pass B, 9 not B,
//                   10 and-not, 11 sign-extend B, 12 zero-extend B, 13 the bit B[4:0] (1 << B),
//                   15 the instruction's
//   [53:52] sz      0 byte, 1 halfword, 2 word, 3 the current operand's (an instruction has a
//                   size for each of its two operands, from the opcode table)
//   [54]    we_rf   write the result to register file address A
//   [55]    merge   ... keeping the bits above the size (a byte or halfword register write)
//   [56]    ld_mar  MAR <- result
//   [59:57] xdst    1 MDR, 2 PC and IP (a jump), 3 SH, 4 SL, 5 CNT, 6 PSW flags and IE,
//                   7 the register file write goes to address B
//   [62:60] flg     PSW flags: 0 keep, 1 all from the adder, 2 Z S and OV = 0, 3 Z S and
//                   CY/OV from the shifter, 4 the instruction's, 5 all four from the result's
//                   bits 3..0 (CY OV S Z), 6 Z S, CY from the shifter, OV = 0, 7 Z S only
//   [64:63] mem     1 read, 2 write, 3 read sign-extended (address MAR, write data MDR)
//   [66:65] msz     size of the access (3: the instruction's)
//   [69:67] isf     instruction stream: 1 byte, 2 byte sign-extended, 3 halfword, 4 halfword
//                   sign-extended, 5 word, 6 the instruction's size, 7 byte without advancing
//   [71:70] ild     latch the fetched byte: 1 opcode (and look up the table), 2 flag byte and
//                   mode byte, 3 mode byte (the old one becomes the second mode byte)
//   [75:72] smd     shifter: 1 shl, 2 shr, 3 sar, 4 rol, 5 ror, 6 shl64, 7 shr64, 8 sar64,
//                   9 mulu start, 10 muls start, 11 divide step, 12 {SH,SL} <- product
//   [79:76] misc    1/2 current operand = 1/2, 3/4/5 its class = register/memory/immediate,
//                   6 PC <- IP (before the word takes its bytes), 7 interrupt acknowledge,
//                   8 this word's memory access goes to the I/O space (IN, OUT),
//                   9 the operands' sizes <- cb[1:0], cb[3:2], 10 the current operand is the
//                   register of the flag byte, 11 operand 2's register number <- result [4:0],
//                   12 the condition code <- result [3:0] (it is the opcode's low four bits
//                   after a fetch), 13 the condition code <- {flag byte [7:5], opcode [0]} (the
//                   decrement-and-branch group), 14 operand 1's register number <- operand 2's
//                   plus one (the upper half of a register pair)
//
// The microprogram is a ROM of four lanes (um0.mem .. um3.mem), the opcode table a ROM
// (optab.mem); rf.mem holds what the register file starts with.
//
// The opcode table, 32 bits per opcode: [10:0] the microprogram's entry, [12:11] the size of
// operand 1, [16:13] the ALU operation, [19:17] the flag rule, [20] format III (the mode bit
// is the opcode's bit 0), [22:21] the size of operand 2, [23] format VII (operand 2's mode
// bit is the flag byte's bit 5).
module v60u #(
    parameter int UA = 11                 // microcode address bits
) (
    input  logic          clk,
    input  logic          rst,

    // memory: aligned 32-bit words, byte enables on writes. bus_req stays up until bus_ack,
    // which lasts one clock and comes with bus_rdata on a read.
    output logic          bus_req,
    output logic          bus_we,
    output logic [29:0]   bus_addr,
    output logic [3:0]    bus_be,
    output logic          bus_io,       // the access is in the I/O space
    output logic          bus_code,     // ... or fetches instruction bytes (never a device)
    output logic [31:0]   bus_wdata,
    input  logic          bus_ack,
    input  logic [31:0]   bus_rdata,

    input  logic          irq,
    input  logic [7:0]    irq_vec,
    // (2026-11-29, a trial) the least clocks between two memory accesses of a string instruction (MOVCU, MOVCFU, CMPC,
    // SCHCU...; 0: as fast as the memory answers). Ours were faster than a real V60's (16-bit bus, two clocks an
    // access at 16 MHz, at best) and Virtua Racing's test entry then met its vblank interrupt in a bad place.
    output logic          irq_ack,

    output logic [31:0]   dbg_pc,
    output logic          dbg_trap,
    output logic          str_busy      // a string instruction (opcodes 58, 5A) is being executed
);

  // ------------------------------------------------------------------ microcode
  logic [19:0] um0 [0:(1<<UA)-1];
  logic [19:0] um1 [0:(1<<UA)-1];
  logic [19:0] um2 [0:(1<<UA)-1];
  logic [19:0] um3 [0:(1<<UA)-1];
  logic [79:0] uw;              // the word after the executing one
  logic [79:0] ir;              // the executing word
  logic [UA-1:0] upc;           // address of uw
  logic [UA-1:0] upc_next;
  logic          adv;           // the executing word finishes this clock

  always_ff @(posedge clk) begin
    if (adv || rst) begin
      uw[19:0]  <= um0[upc_next];
      uw[39:20] <= um1[upc_next];
      uw[59:40] <= um2[upc_next];
      uw[79:60] <= um3[upc_next];
    end
  end

  // fields of the executing word
  wire [5:0] x_cb   = ir[40:35];
  wire [1:0] x_asrc = ir[42:41];
  wire [2:0] x_bsrc = ir[45:43];
  wire [1:0] x_ksel = ir[47:46];
  wire [3:0] x_alu  = ir[51:48];
  wire [1:0] x_sz   = ir[53:52];
  wire       x_we   = ir[54];
  wire       x_mrg  = ir[55];
  wire       x_mar  = ir[56];
  wire [2:0] x_xdst = ir[59:57];
  wire [2:0] x_flg  = ir[62:60];
  wire [1:0] x_mem  = ir[64:63];
  wire [1:0] x_msz  = ir[66:65];
  wire [2:0] x_isf  = ir[69:67];
  wire [1:0] x_ild  = ir[71:70];
  wire [3:0] x_smd  = ir[75:72];
  wire [3:0] x_misc = ir[79:76];

  // ------------------------------------------------------------------ instruction latches
  logic [7:0] opc;              // opcode
  logic [7:0] flgb;             // the byte after it: m, d and a register (formats I and II)
  logic [7:0] modb, mod2;       // addressing mode byte, and the one before it (indexed modes)
  logic       osel;             // current operand: 0 the first, 1 the second
  logic [1:0] kcls0, kcls1;     // class of each operand: 1 register, 2 memory, 3 immediate
  logic [4:0] krn0, krn1;       // its register
  logic [3:0] ccr;              // the condition code the branch condition 6 tests
  // the opcode table: entry address, size, ALU operation, flag rule, format III
  logic [31:0] optab [0:255];
  logic [31:0] at_raw;          // table output, valid the clock after the opcode fetch
  logic [1:0]  at_isz, at_isz2;
  logic [3:0]  at_ialu;
  logic [2:0]  at_iflg;
  logic        at_fmt3, at_fmt7;
  logic        at_new;          // at_raw is to be taken over

  // ------------------------------------------------------------------ registers
  logic [31:0] pc, ip;          // start of the instruction, next byte of the instruction stream
  logic [31:0] mar, mdr;
  logic [31:0] sh, sl;          // shift register pair, also product and dividend
  logic [5:0]  cnt;
  logic        f_z, f_s, f_ov, f_cy, f_ie;   // PSW
  logic        u_s, u_c, u_v;                // the last result, for the microprogram
  // Zero is not detected behind the adder but a clock later, from a copy of the result: u_z
  // is valid with the other three, the PSW's Z one clock after them (z_pend).
  logic [31:0] ures;
  logic [1:0]  usz;
  logic        z_pend;
  wire         uz8  = ures[7:0] == 8'd0;
  wire         uz16 = uz8 && ures[15:8] == 8'd0;
  wire         u_z  = (usz == 2'd0) ? uz8 : (usz == 2'd1) ? uz16 : (uz16 && ures[31:16] == 16'd0);
  logic        sc, sov;                      // bit shifted out; the sign changed on the way
  // MAME's arithmetic shift left reports an overflow only if the sign changed before the last
  // step (it compares one bit less than the shift moves through the sign). The PSW takes that
  // one, because the core is checked against MAME instruction by instruction.
  logic        sovp;                         // sov before the last step

  // ------------------------------------------------------------------ register file
  // 256 words in block RAM, two copies for two read ports: 00-1F R0-R31, 20-3F the
  // microprogram's temporaries and constants (the constants are part of the RAM's initial
  // contents), 40-5F the privileged registers (ISP, L0SP..., as LDPR numbers them).
  //
  // The RAM registers its address, so the two addresses are worked out a clock ahead, from the
  // word on the microcode RAM's output. A register number taken from a fetched byte (or from
  // the current operand) is therefore valid two words after the word that fetched it, the
  // same rule as for a dispatch.
  //
  // A result does not go from the adder into the RAM in the same clock (RAM output, adder
  // and RAM input in one clock do not make 74.25 MHz): it is held in wq_d and written the
  // clock after. A word therefore finds the results of the two words before it not in the
  // RAM's output but in wq_d and wq2_d: the two bypasses.
  // The RAM is made of the FPGA's small distributed memories (MLAB), not of block RAM: a block
  // RAM's output comes about 2 ns later, and it is the start of the longest paths (register,
  // adder, destination). 128 words (addresses 00-5F are used). "no_rw_check": what a read gets
  // from the address being written in the same clock does not matter, because such a read is
  // always replaced by the bypass (byp2: the write is the result of two words before).
  // (96 words: the microprogram uses the addresses 00-5F, tools/v60u_ucode.py checks it; three rows of cells
  // instead of four, 2026-11-26)
  (* ramstyle = "MLAB, no_rw_check" *) logic [31:0] rfa [0:95];
  (* ramstyle = "MLAB, no_rw_check" *) logic [31:0] rfb [0:95];
  logic [31:0] qa, qb;
  logic [7:0]  a_adr, b_adr;    // of the executing word
  logic        byp_a, byp_b;    // it reads what the word before it wrote
  logic        byp2_a, byp2_b;  // ... what the word two before it wrote
  logic [31:0] wq_d, wq2_d;     // the result written last, and the one before it
  logic [7:0]  wq_a;            // where the last one goes
  logic        wq_we;           // it is on its way into the RAM
  logic        wq_v;            // the word before the executing one wrote
  logic        rf_we;
  logic [31:0] rf_wd;

  wire  [1:0] kcls_cur = osel ? kcls1 : kcls0;
  logic [7:0] a_adr_n, b_adr_n;
  always_comb begin
    unique case (uw[25:23])
      3'd0:    a_adr_n = {2'b00, uw[31:26]};
      3'd1:    a_adr_n = {3'b000, modb[4:0]};
      3'd2:    a_adr_n = {3'b000, flgb[4:0]};
      3'd3:    a_adr_n = {3'b000, mod2[4:0]};
      3'd4:    a_adr_n = {3'b000, krn0};
      3'd5:    a_adr_n = {3'b000, krn1};
      3'd6:    a_adr_n = {3'b010, krn1};
      default: a_adr_n = {2'b00, uw[31:27], osel};
    endcase
    unique case (uw[34:32])
      3'd0:    b_adr_n = {2'b00, uw[40:35]};
      3'd1:    b_adr_n = {3'b000, modb[4:0]};
      3'd2:    b_adr_n = {3'b000, flgb[4:0]};
      3'd3:    b_adr_n = {3'b000, mod2[4:0]};
      3'd4:    b_adr_n = {3'b000, krn0};
      3'd5:    b_adr_n = {3'b000, krn1};
      3'd6:    b_adr_n = {3'b010, krn1};
      default: b_adr_n = {2'b00, uw[40:36], osel};
    endcase
  end

  // the result goes to address A, or to address B when the word says so (xdst 7): a sum of a
  // register and a displacement can then land in a temporary
  wire [7:0]  w_adr  = (ir[59:57] == 3'd7) ? b_adr : a_adr;
  always_ff @(posedge clk) begin
    wq_we <= rf_we && !rst;
    if (rf_we) begin
      wq_d <= rf_wd;
      wq_a <= w_adr;
    end
    if (wq_we) begin
      rfa[wq_a[6:0]] <= wq_d;
      rfb[wq_a[6:0]] <= wq_d;
    end
    if (adv || rst) begin
      qa     <= rfa[a_adr_n[6:0]];
      qb     <= rfb[b_adr_n[6:0]];
      a_adr  <= a_adr_n;
      b_adr  <= b_adr_n;
      byp_a  <= rf_we && w_adr == a_adr_n;
      byp_b  <= rf_we && w_adr == b_adr_n;
      byp2_a <= wq_v && wq_a == a_adr_n;
      byp2_b <= wq_v && wq_a == b_adr_n;
      wq2_d  <= wq_d;
      wq_v   <= rf_we && !rst;
    end
  end
  wire [31:0] rf_a = byp_a ? wq_d : byp2_a ? wq2_d : qa;
  wire [31:0] rf_b = byp_b ? wq_d : byp2_b ? wq2_d : qb;

  // ------------------------------------------------------------------ sizes
  // The two sizes of a word are worked out as the word is loaded, not while it executes: they
  // sit in front of the adder (the index shift, the carry). The current operand is the one
  // the word before leaves; a word that changes the operands' sizes themselves (misc 9, or
  // the opcode fetch through the table) is not seen by the word right behind it.
  // (isz_cur is a register of its own since 2026-12-30, for the Pocket build's timing: always osel ? at_isz2 : at_isz,
  // worked out with those three. The choice stood in front of the immediate's length, the adder and the flags.)
  logic [1:0] isz_cur;
  wire       osel_n  = (x_misc == 4'd1) ? 1'b0 : (x_misc == 4'd2) ? 1'b1 : osel;
  wire [1:0] isz_n   = osel_n ? at_isz2 : at_isz;
  wire       osel_nx = adv ? osel_n : osel;                          // osel after this clock
  always_ff @(posedge clk)
    if (rst)                             isz_cur <= at_isz;
    else if (adv && x_misc == 4'd9)      isz_cur <= osel ? x_cb[3:2] : x_cb[1:0];
    else if (at_new)                     isz_cur <= osel_nx ? at_raw[22:21] : at_raw[12:11];
    else                                 isz_cur <= osel_nx ? at_isz2 : at_isz;
`ifndef ALTERA_RESERVED_QIS
  logic rst_isz = 1'b1;
  always @(posedge clk) begin
    rst_isz <= rst;
    if (!rst && !rst_isz && isz_cur !== (osel ? at_isz2 : at_isz)) begin
      $display("v60u: isz_cur %0d is not the current operand's size (osel %b, %0d, %0d)", isz_cur, osel, at_isz, at_isz2); $stop;
    end
  end
`endif
  logic [1:0] sz, msz;
  always_ff @(posedge clk) begin
    if (adv || rst) begin
      sz  <= (uw[53:52] == 2'd3) ? isz_n : uw[53:52];
      msz <= (uw[66:65] == 2'd3) ? isz_n : uw[66:65];
    end
  end
  wire [3:0] alu = (x_alu == 4'd15) ? at_ialu : x_alu;
  wire [2:0] flg = (x_flg == 3'd4) ? at_iflg : x_flg;

  // ------------------------------------------------------------------ instruction stream
  // A window of two aligned words. The bus unit refills it whenever the bus is free.
  logic [31:0] iw0, iw1;
  logic        iv0, iv1;
  wire  [63:0] iwin  = {iw1, iw0};
  wire  [31:0] iraw  = iwin[8*ip[1:0] +: 32];
  logic [2:0]  inb;             // bytes this word takes from the stream
  logic        iadv;            // and whether IP moves
  always_comb begin
    iadv = 1'b1;
    unique case (x_isf)
      3'd1, 3'd2: inb = 3'd1;
      3'd3, 3'd4: inb = 3'd2;
      3'd5:       inb = 3'd4;
      3'd6:       inb = (isz_cur == 2'd0) ? 3'd1 : (isz_cur == 2'd1) ? 3'd2 : 3'd4;
      3'd7:       begin inb = 3'd1; iadv = 1'b0; end
      default:    begin inb = 3'd0; iadv = 1'b0; end
    endcase
  end
  wire [2:0] iend   = {1'b0, ip[1:0]} + inb;          // 1..7
  wire       icross = iend > 3'd4;                    // needs the second word
  wire       iwrap  = iend >= 3'd4;                   // leaves the first word
  wire       i_ok   = (inb == 3'd0) || (iv0 && (!icross || iv1));
  logic [31:0] isd;
  always_comb begin
    unique case (inb)
      3'd1:    isd = {{24{(x_isf == 3'd2) & iraw[7]}}, iraw[7:0]};
      3'd2:    isd = {{16{(x_isf == 3'd4) & iraw[15]}}, iraw[15:0]};
      default: isd = iraw;
    endcase
  end

  // ------------------------------------------------------------------ buses and ALU
  logic [31:0] a_bus, b_bus, kval;
  wire  [31:0] sh_div = {sh[30:0], sl[31]};
  always_comb begin
    unique case (x_ksel)
      2'd0:    kval = {26'd0, x_cb};
      2'd1:    kval = {28'd0, (sz == 2'd0) ? 4'd1 : (sz == 2'd1) ? 4'd2 : 4'd4};
      2'd2:    kval = {28'd0, modb[3:0]};
      default: kval = x_cb[0] ? {22'd0, irq_vec, 2'b00} : {28'd0, f_cy, f_ov, f_s, f_z};
    endcase
    unique case (x_asrc)
      2'd0:    a_bus = rf_a;
      2'd1:    a_bus = pc;
      2'd2:    a_bus = 32'd0;
      default: a_bus = (x_smd == 4'd11) ? sh_div : sh;
    endcase
    unique case (x_bsrc)
      3'd0:    b_bus = rf_b;
      3'd1:    b_bus = mdr;
      3'd2:    b_bus = isd;
      3'd3:    b_bus = kval;
      3'd4:    b_bus = sl;
      3'd5:    b_bus = rf_b << sz;
      3'd6:    b_bus = mar;
      default: b_bus = ip;
    endcase
  end

  logic [31:0] ax, bx;
  logic        cin;
  wire         is_sub = (alu == 4'd1) || (alu == 4'd2) || (alu == 4'd4);
  always_comb begin
    ax = a_bus; bx = b_bus; cin = 1'b0;
    unique case (alu)
      4'd1:    begin bx = ~b_bus; cin = 1'b1; end
      4'd2:    begin ax = ~a_bus; cin = 1'b1; end
      4'd3:    cin = f_cy;
      4'd4:    begin bx = ~b_bus; cin = ~f_cy; end
      default: ;
    endcase
  end
  wire [32:0] sum = {1'b0, ax} + {1'b0, bx} + {32'd0, cin};

  logic [31:0] res;
  always_comb begin
    unique case (alu)
      4'd5:    res = a_bus & b_bus;
      4'd6:    res = a_bus | b_bus;
      4'd7:    res = a_bus ^ b_bus;
      4'd8:    res = b_bus;
      4'd9:    res = ~b_bus;
      4'd10:   res = a_bus & ~b_bus;
      4'd11:   res = (sz == 2'd0) ? {{24{b_bus[7]}}, b_bus[7:0]} :
                     (sz == 2'd1) ? {{16{b_bus[15]}}, b_bus[15:0]} : b_bus;
      4'd12:   res = (sz == 2'd0) ? {24'd0, b_bus[7:0]} :
                     (sz == 2'd1) ? {16'd0, b_bus[15:0]} : b_bus;
      4'd13:   res = 32'd1 << b_bus[4:0];
      default: res = sum[31:0];
    endcase
  end
  // carry, overflow, sign and zero at the size
  wire c_raw = (sz == 2'd0) ? sum[8] ^ ax[8] ^ bx[8] :
               (sz == 2'd1) ? sum[16] ^ ax[16] ^ bx[16] : sum[32];
  wire a_m   = (sz == 2'd0) ? ax[7]  : (sz == 2'd1) ? ax[15]  : ax[31];
  wire b_m   = (sz == 2'd0) ? bx[7]  : (sz == 2'd1) ? bx[15]  : bx[31];
  wire r_m   = (sz == 2'd0) ? res[7] : (sz == 2'd1) ? res[15] : res[31];
  wire r_c   = c_raw ^ is_sub;
  wire r_v   = (a_m == b_m) && (r_m != a_m);

  assign rf_we = x_we && adv;
  assign rf_wd = !x_mrg         ? res :
                 (sz == 2'd0)   ? {rf_a[31:8], res[7:0]} :
                 (sz == 2'd1)   ? {rf_a[31:16], res[15:0]} : res;

  // ------------------------------------------------------------------ memory and bus
  // A data access may lie across two words; the bus unit splits it. The instruction window is
  // refilled when no data access waits.
  typedef enum logic [2:0] {B_IDLE, B_D1, B_D2, B_DONE, B_IF} bst_t;
  bst_t        bs;
  logic        mph;             // MAR has been loaded for this word's access
  logic [31:0] w1, w2;
  logic        if_s1;           // the word being fetched goes to iw1
  logic        if_kill;         // a jump came meanwhile
  wire         m_act  = x_mem != 2'd0;
  wire         m_wr   = x_mem == 2'd2;
  wire [2:0]   m_nb   = (msz == 2'd0) ? 3'd1 : (msz == 2'd1) ? 3'd2 : 3'd4;
  wire [2:0]   m_end  = {1'b0, mar[1:0]} + m_nb;
  wire         m_x    = m_end > 3'd4;
  wire [3:0]   m_mask = (msz == 2'd0) ? 4'b0001 : (msz == 2'd1) ? 4'b0011 : 4'b1111;
  wire [7:0]   be64   = {4'd0, m_mask} << mar[1:0];
  wire [63:0]  wd64   = {32'd0, mdr} << {mar[1:0], 3'd0};
  wire [63:0]  rd64   = {w2, w1};
  wire [31:0]  rdraw  = rd64[8*mar[1:0] +: 32];
  wire         m_sx   = x_mem == 2'd3;
  wire [31:0]  rdext  = (msz == 2'd0) ? {{24{m_sx & rdraw[7]}}, rdraw[7:0]} :
                        (msz == 2'd1) ? {{16{m_sx & rdraw[15]}}, rdraw[15:0]} : rdraw;
  // an access waits for the instruction bytes its address may be made of
  wire         m_go   = m_act && i_ok && (mph || !x_mar) && bs == B_IDLE;
  wire         m_done = bs == B_DONE;
  wire         if_go  = (!m_act || !i_ok) && bs == B_IDLE && (!iv0 || !iv1);
  wire [29:0]  ipw    = ip[31:2];
  wire         jump   = adv && x_xdst == 3'd2;
  wire         ishift = adv && iadv && iwrap;

  assign adv = i_ok && (!m_act || m_done);

  wire        str_op    = opc == 8'h58 || opc == 8'h5A;   // a string instruction (format VII)
  assign      str_busy  = str_op;

  always_ff @(posedge clk) begin
    if (rst) begin
      bs <= B_IDLE; bus_req <= 1'b0; bus_we <= 1'b0; mph <= 1'b0;
      iv0 <= 1'b0; iv1 <= 1'b0; if_kill <= 1'b0; if_s1 <= 1'b0;
    end else begin
      mph <= m_act && !adv && i_ok;
      if (jump) begin
        iv0 <= 1'b0; iv1 <= 1'b0;
        if (bs == B_IF) if_kill <= 1'b1;
      end else if (ishift) begin
        iw0 <= iw1; iv0 <= iv1; iv1 <= 1'b0;
        if_s1 <= 1'b0;
      end
      unique case (bs)
        B_IDLE: begin
          if (m_go) begin
            bs <= B_D1; bus_req <= 1'b1; bus_we <= m_wr; bus_io <= x_misc == 4'd8; bus_code <= 1'b0;
            bus_addr <= mar[31:2]; bus_be <= be64[3:0]; bus_wdata <= wd64[31:0];
          end else if (if_go && !jump) begin
            bs <= B_IF; bus_req <= 1'b1; bus_we <= 1'b0; if_kill <= 1'b0; bus_io <= 1'b0; bus_code <= 1'b1;
            if_s1 <= iv0 && !ishift;
            bus_addr <= (iv0 && !ishift) ? ipw + 30'd1 : ishift ? ipw + 30'd1 : ipw;
          end
        end
        B_D1: if (bus_ack) begin
          w1 <= bus_rdata;
          if (m_x) begin
            bs <= B_D2; bus_addr <= bus_addr + 30'd1;
            bus_be <= be64[7:4]; bus_wdata <= wd64[63:32];
          end else begin
            bs <= B_DONE; bus_req <= 1'b0; bus_we <= 1'b0;
          end
        end
        B_D2: if (bus_ack) begin
          w2 <= bus_rdata; bs <= B_DONE; bus_req <= 1'b0; bus_we <= 1'b0;
        end
        B_DONE: bs <= B_IDLE;
        B_IF: if (bus_ack) begin
          bs <= B_IDLE; bus_req <= 1'b0;
          if (!if_kill && !jump) begin
            if (if_s1 && !ishift) begin iw1 <= bus_rdata; iv1 <= 1'b1; end
            else                  begin iw0 <= bus_rdata; iv0 <= 1'b1; end
          end
        end
        default: bs <= B_IDLE;
      endcase
    end
  end

  // ------------------------------------------------------------------ multiplier
  logic [32:0] mul_a, mul_b;
  logic [63:0] mul_p;
  always_ff @(posedge clk) begin
    if (adv && (x_smd == 4'd9 || x_smd == 4'd10)) begin
      mul_a <= {(x_smd == 4'd10) & a_bus[31], a_bus};
      mul_b <= {(x_smd == 4'd10) & b_bus[31], b_bus};
    end
    mul_p <= 64'($signed(mul_a) * $signed(mul_b));
  end

  // ------------------------------------------------------------------ shifter
  wire sh_m   = (sz == 2'd0) ? sh[7] : (sz == 2'd1) ? sh[15] : sh[31];
  wire sh_m1  = (sz == 2'd0) ? sh[6] : (sz == 2'd1) ? sh[14] : sh[30];
  wire nb_div = sum[32] | sh[31];                       // the divisor fits
  logic [31:0] sh_r;                                    // SH one to the right, top bit by size
  logic        fill;
  always_comb begin
    unique case (x_smd)
      4'd3, 4'd8: fill = sh_m;
      4'd5:       fill = sh[0];
      default:    fill = 1'b0;
    endcase
    sh_r = {fill, sh[31:1]};
    if (sz == 2'd0) sh_r[7]  = fill;
    if (sz == 2'd1) sh_r[15] = fill;
  end

  always_ff @(posedge clk) begin
    if (adv) begin
      unique case (x_smd)
        4'd1:  begin sh <= {sh[30:0], 1'b0}; sc <= sh_m; sov <= sov | (sh_m != sh_m1); sovp <= sov; end
        4'd2, 4'd3, 4'd5: begin sh <= sh_r; sc <= sh[0]; end
        4'd4:  begin sh <= {sh[30:0], sh_m}; sc <= sh_m; end
        4'd6:  begin sh <= {sh[30:0], sl[31]}; sl <= {sl[30:0], 1'b0}; sc <= sh[31]; end
        4'd7, 4'd8: begin
          sh <= {(x_smd == 4'd8) & sh[31], sh[31:1]}; sl <= {sh[0], sl[31:1]}; sc <= sl[0];
        end
        4'd11: begin sh <= nb_div ? sum[31:0] : sh_div; sl <= {sl[30:0], nb_div}; end
        4'd12: begin sh <= mul_p[63:32]; sl <= mul_p[31:0]; end
        default: begin
          if (x_xdst == 3'd3) sh <= res;
          if (x_xdst == 3'd4) sl <= res;
        end
      endcase
      if (x_xdst == 3'd5) begin cnt <= res[5:0]; sov <= 1'b0; sovp <= 1'b0; end
      else if (x_smd != 4'd0 && x_smd < 4'd9 || x_smd == 4'd11) cnt <= cnt - 6'd1;
    end
  end

  // ------------------------------------------------------------------ the other registers
  always_ff @(posedge clk) begin
    if (rst) begin
      f_ie <= 1'b0; osel <= 1'b0; irq_ack <= 1'b0; dbg_trap <= 1'b0; at_new <= 1'b0; z_pend <= 1'b0;
    end else begin
      irq_ack <= 1'b0;
      // MAR follows the result in every clock of a waiting word: the operands do not change
      if (x_mar && !mph && i_ok) mar <= res;
      if (m_done && !m_wr) mdr <= rdext;
      at_new <= 1'b0;
      if (at_new) begin
        at_isz  <= at_raw[12:11];
        at_ialu <= at_raw[16:13];
        at_iflg <= at_raw[19:17];
        at_fmt3 <= at_raw[20];
        at_isz2 <= at_raw[22:21];
        at_fmt7 <= at_raw[23];
      end
      z_pend <= 1'b0;
      if (z_pend) f_z <= u_z;
      if (adv) begin
        ures <= res; usz <= sz;
        u_s <= r_m; u_c <= r_c; u_v <= r_v;
        z_pend <= flg == 3'd1 || flg == 3'd2 || flg == 3'd3 || flg == 3'd6 || flg == 3'd7;
        if (flg == 3'd5) f_z <= res[0];
        unique case (flg)
          3'd1: begin f_s <= r_m; f_ov <= r_v; f_cy <= r_c; end
          3'd2: begin f_s <= r_m; f_ov <= 1'b0; end
          3'd3: begin f_s <= r_m; f_ov <= sovp; f_cy <= sc; end
          3'd5: begin f_s <= res[1]; f_ov <= res[2]; f_cy <= res[3]; end
          3'd6: begin f_s <= r_m; f_ov <= 1'b0; f_cy <= sc; end
          3'd7: f_s <= r_m;
          default: ;
        endcase
        if (x_xdst == 3'd1) mdr <= res;
        if (x_xdst == 3'd6) begin
          f_z <= res[0]; f_s <= res[1]; f_ov <= res[2]; f_cy <= res[3]; f_ie <= res[18];
        end
        if (x_xdst == 3'd2) begin pc <= res; ip <= res; end
        else begin
          if (iadv) ip <= ip + {29'd0, inb};
          if (x_misc == 4'd6) pc <= ip;          // before this word's own bytes
        end
        unique case (x_ild)
          2'd1: begin opc <= isd[7:0]; at_new <= 1'b1; ccr <= isd[3:0]; end
          2'd2: begin flgb <= isd[7:0]; modb <= isd[7:0]; end
          2'd3: begin modb <= isd[7:0]; mod2 <= modb; end
          default: ;
        endcase
        unique case (x_misc)
          4'd1: osel <= 1'b0;
          4'd2: osel <= 1'b1;
          4'd3: if (osel) begin kcls1 <= 2'd1; krn1 <= modb[4:0]; end else begin kcls0 <= 2'd1; krn0 <= modb[4:0]; end
          4'd4: if (osel) kcls1 <= 2'd2; else kcls0 <= 2'd2;
          4'd5: if (osel) kcls1 <= 2'd3; else kcls0 <= 2'd3;
          4'd7: irq_ack <= 1'b1;
          4'd9: begin at_isz <= x_cb[1:0]; at_isz2 <= x_cb[3:2]; end
          4'd10: if (osel) begin kcls1 <= 2'd1; krn1 <= flgb[4:0]; end else begin kcls0 <= 2'd1; krn0 <= flgb[4:0]; end
          4'd11: krn1 <= res[4:0];
          4'd12: ccr <= res[3:0];
          4'd13: ccr <= {flgb[7:5], opc[0]};
          4'd14: krn0 <= krn1 + 5'd1;
          default: ;
        endcase
      end
      if (adv && ir[13:11] == 3'd7) dbg_trap <= 1'b1;
    end
  end
  // the opcode table is read with the opcode byte as it is fetched
  always_ff @(posedge clk) begin
    if (adv && x_ild == 2'd1) at_raw <= optab[isd[7:0]];
  end

  // The microprogram, the opcode table and the register file's first contents (its constants,
  // the reset values of the privileged registers) are files made by tools/v60u_ucode.py. The
  // synthesis takes them from its project directory; a testbench loads the same files itself.
`ifdef ALTERA_RESERVED_QIS
  initial begin
    $readmemh("um0.mem", um0);
    $readmemh("um1.mem", um1);
    $readmemh("um2.mem", um2);
    $readmemh("um3.mem", um3);
    $readmemh("optab.mem", optab);
    $readmemh("rf.mem", rfa);
    $readmemh("rf.mem", rfb);
  end
`endif
  assign dbg_pc = pc;

  // ------------------------------------------------------------------ sequencer
  wire [UA-1:0] n_addr = uw[UA-1:0];
  wire [2:0]    n_seq  = uw[13:11];
  wire [4:0]    n_cond = uw[18:14];
  wire          n_inv  = uw[19];
  wire [2:0]    n_key  = uw[22:20];

  // the mode bit of the operand being decoded
  wire m_cur = at_fmt3 ? opc[0] : (osel && (flgb[7] || at_fmt7)) ? flgb[5] : flgb[6];
  // CNT as the repeat sees it: the executing word may still count it down
  wire x_cnts = (x_smd != 4'd0 && x_smd < 4'd9) || x_smd == 4'd11;
  wire [5:0] cnt_eff = cnt - {5'd0, x_cnts};
  logic cc;                     // the V60 condition of the condition code
  always_comb begin
    unique case (ccr[3:1])
      3'd0: cc = f_ov;
      3'd1: cc = f_cy;
      3'd2: cc = f_z;
      3'd3: cc = f_cy | f_z;
      3'd4: cc = f_s;
      3'd5: cc = 1'b1;
      3'd6: cc = f_s ^ f_ov;
      default: cc = (f_s ^ f_ov) | f_z;
    endcase
    if (ccr[0]) cc = ~cc;
  end
  logic cond;
  always_comb begin
    unique case (n_cond)
      5'd1:  cond = u_z;
      5'd2:  cond = u_s;
      5'd3:  cond = u_c;
      5'd4:  cond = u_v;
      5'd5:  cond = cnt_eff == 6'd0;
      5'd6:  cond = cc;
      5'd7:  cond = flgb[7];
      5'd8:  cond = flgb[5];
      5'd9:  cond = m_cur;
      5'd10: cond = kcls_cur == 2'd1;
      5'd11: cond = kcls_cur == 2'd3;
      5'd12: cond = kcls0 == 2'd1;
      5'd13: cond = kcls1 == 2'd1;
      5'd14: cond = irq & f_ie;
      5'd15: cond = sh[31];
      5'd16: cond = sl[0];
      5'd17: cond = sc;
      5'd18: cond = sh == 32'd0;
      5'd19: cond = isz_cur == 2'd2;
      5'd20: cond = modb[7];
      5'd21: cond = osel;
      5'd22: cond = flgb[6];
      5'd23: cond = f_z;
      5'd24: cond = f_s;
      5'd25: cond = f_ov;
      5'd26: cond = f_cy;
      5'd27: cond = sov;
      5'd28: cond = u_c | u_z;
      default: cond = 1'b0;
    endcase
    cond = cond ^ n_inv;
  end
  logic [7:0] key;
  always_comb begin
    unique case (n_key)
      3'd1:    key = {4'd0, m_cur, modb[7:5]};
      3'd2:    key = {3'd0, modb[4:0]};
      3'd3:    key = {5'd0, modb[7:5]};
      3'd4:    key = {3'd0, mod2[4:0]};
      3'd5:    key = {3'd0, flgb[4:0]};
      3'd6:    key = {4'd0, kcls0, kcls1};
      3'd7:    key = {4'd0, opc[3:0]};
      default: key = 8'd0;
    endcase
  end

  logic [UA-1:0] ustk [0:3];
  logic [1:0]    usp;
  wire  [UA-1:0] upc_inc = upc + 1'b1;
  always_comb begin
    unique case (n_seq)
      3'd1:    upc_next = n_addr;
      3'd2:    upc_next = n_addr;
      3'd3:    upc_next = ustk[usp - 2'd1];
      3'd4:    upc_next = (n_key == 3'd0) ? at_raw[UA-1:0] : (n_addr | {{(UA-8){1'b0}}, key});
      3'd5:    upc_next = cond ? n_addr : upc_inc;
      3'd6:    upc_next = (cnt_eff > 6'd1) ? upc : upc_inc;
      default: upc_next = upc_inc;
    endcase
    if (rst) upc_next = '0;
  end
  always_ff @(posedge clk) begin
    if (rst) begin
      upc <= '0; usp <= 2'd0; ir <= '0;
    end else if (adv) begin
      upc <= upc_next;
      ir  <= uw;
      if (n_seq == 3'd2) begin ustk[usp] <= upc_inc; usp <= usp + 2'd1; end
      if (n_seq == 3'd3) usp <= usp - 2'd1;
    end
  end

endmodule
