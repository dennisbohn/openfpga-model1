// SPDX-License-Identifier: GPL-3.0-or-later
//
// fpe: a microprogrammed floating-point machine for the Model 1's geometry.
//
// The board computes its geometry on four MB86233 signal processors, MAME in C++
// (model1_v.cpp, tgp_render and push_object), the MiSTer core in a hard-wired pipeline of
// 5,700 ALMs. Here it is a microprogram (tools/fpe_ucode.py) on one float adder, one float
// multiplier and one divider: at the Pocket's 74.25 MHz the heaviest frame of Virtua Racing's
// attract mode leaves about 400 clocks per polygon record.
//
// The float units are the MiSTer core's (third_party/sega-model1-mister/rtl/tgp, GPL-3.0, fuzzed
// against IEEE-754 there) and fp_to_int from its geometry: multiplier and divider unchanged,
// the adder with one more register stage (fpe_add.sv, made by tools/make_fpe_add.py). The
// square root (fpe_sqrt.sv) shares the divider's place in the machine: one of the two runs.
//
// One microword per clock, the sequencer as in v60u: the word on the microcode RAM's output
// decides the address after it while the word before it executes. So a branch or dispatch in
// word j sees the flags and the key that word j-2 or earlier set, and an index register
// changed by word j-2 or earlier is what addresses word j.
//
// THE MACHINE HAS NO INTERLOCKS FOR OPERANDS. A float operation takes its operands when its
// word executes and writes its result seven words later; the microassembler knows this and
// delays every word until its operands have arrived. Three things the hardware does itself:
// an integer write waits a clock when a float result arrives in the same one, a divide waits
// for the divider to be free, and a word with a memory access waits for the memory.
//
// The register file, 512 words in block RAM: 000-07F and 100-1FF variables and constants,
// 080-0FF sixteen points of eight words (x y z, screen x y). A point is addressed through one
// of eight index registers, so that the strip's "old" and "new" points change roles without
// being copied (X0-X3) and the clipper can name the points of the piece it works on (X4-X7).
//
// The microword, 80 bits (four lanes of 20):
//   [10:0]  addr    target of jump/call/branch, base of a dispatch
//   [13:11] seq     0 next, 1 jump, 2 call, 3 return, 4 dispatch (addr | key), 5 branch, 7 halt
//   [17:14] cond    1 A<B, 2 A=B, 3 A<=B (floats), 4 result zero, 5 result negative,
//                   6 divider busy, 7 a float result still on its way;  [18] inverts
//   [26:19] ca      address A bits 7:0;  [27] ax: a point's word, {01, X[ca[5:3]], ca[2:0]}
//   [35:28] cb      address B bits 7:0, also the constant;  [36] bx
//   [44:37] cd      destination bits 7:0;  [45] dx
//   [69] [70] [71]  bit 8 of ca, cb, cd
//   [76:72] rep     the word lasts rep + 1 clocks (the assembler's waits: one word, not many)
//   [49:46] op      1 fadd, 2 fsub, 3 fmul, 4 fdiv (A/B), 5 float to integer (B), 6 fsqrt (B),
//                   8 add, 9 sub, 10 and, 11 or, 12 xor, 13 pass B, 14 B >> sh, 15 B << sh
//   [51:50] bsrc    B bus: 0 register file, 1 MDR, 2 the constant cb, 3 MAR
//   [52]    we      write the integer result to the destination
//   [53]    ld_mar  MAR <- integer result
//   [55:54] mem     1 read (MDR <- memory[MAR]), 2 write (memory[MAR] <- B bus)
//   [56]    minc    MAR <- MAR + 1 when the word ends
//   [57]    cmp     latch the comparison of A and B and the integer result's zero and sign
//   [60:58] xop     1 X[cd[2:0]] <- cd[6:3], 2 exchange X[cd[2:0]] and X[cd[5:3]],
//                   3 key <- integer result [3:0], 4 X[cd[2:0]] <- integer result [3:0]
//   [65:61] sh      shift distance
//   [68:66] cw      the integer write happens only if: 1 A<B was latched, 2 it was not,
//                   3 negative, 4 not negative, 5 zero, 6 not zero (flags of the last cmp word)
module fpe #(
    parameter int UA = 11,
    parameter bit INIT_GEO = 1'b0,     // the synthesis loads tools/geo_ucode.py's program (geo_*.mem)
    parameter bit EXT_UCODE = 1'b0,    // the microprogram is outside (shared by two engines)
    parameter bit EXT_DIV = 1'b0,      // the divider and the root are outside (shared by two engines): xd_*
    parameter bit EXT_ADD = 1'b0       // the adder is outside (shared by two engines): xa_*
) (
    input  logic          clk,
    input  logic          rst,

    // memory in 32-bit words; bus_req stays up until bus_ack, which lasts one clock
    output logic          bus_req,
    output logic          bus_we,
    output logic [23:0]   bus_addr,
    output logic [31:0]   bus_wdata,
    input  logic          bus_ack,
    input  logic [31:0]   bus_rdata,

    // the loader writes the microprogram (ld_sel 0) and the register file's constants
    // (ld_sel 1: lane 0 the low 20 bits, lane 1 the high 12 and the write)
    input  logic          ld_we,
    input  logic          ld_sel,
    input  logic [UA-1:0] ld_addr,
    input  logic [1:0]    ld_lane,
    input  logic [19:0]   ld_data,

    output logic          halted,
    // with EXT_DIV: a divide or a root to do (xd_go a pulse; the operands stay until the next one), and its
    // result (xd_v a pulse, any number of clocks later)
    // with EXT_ADD: an add or a subtract waits in the operand registers (xa_v; the adder outside takes it in
    // this clock unless xa_hold says the other engine's goes first: then it waits a clock and this engine with
    // it); the adder's result line
    output logic          xa_v,
    output logic          xa_sub,
    output logic [31:0]   xa_a,
    output logic [31:0]   xa_b,
    input  logic          xa_hold,
    input  logic [31:0]   xa_q,
    output logic          xd_go,
    output logic          xd_sq,
    output logic [31:0]   xd_a,
    output logic [31:0]   xd_b,
    input  logic          xd_v,
    input  logic [31:0]   xd_q,

    // with EXT_UCODE: the next microprogram address, when the ROM's output register takes it,
    // and the word in that register
    output logic [UA-1:0] u_addr,
    output logic          u_en,
    input  logic [79:0]   u_word
);

  // ------------------------------------------------------------------ microcode
  logic [19:0] um0 [0:(1<<UA)-1];
  logic [19:0] um1 [0:(1<<UA)-1];
  logic [19:0] um2 [0:(1<<UA)-1];
  logic [19:0] um3 [0:(1<<UA)-1];
  logic [79:0] uw, ir;
  logic [UA-1:0] upc, upc_next;
  logic          adv;

  assign u_addr = upc_next;
  assign u_en   = adv || rst;
  generate if (EXT_UCODE) begin : ext
    assign uw = u_word;
  end else begin : own
    always_ff @(posedge clk) begin
      if (ld_we && !ld_sel && ld_lane == 2'd0) um0[ld_addr] <= ld_data;
      if (ld_we && !ld_sel && ld_lane == 2'd1) um1[ld_addr] <= ld_data;
      if (ld_we && !ld_sel && ld_lane == 2'd2) um2[ld_addr] <= ld_data;
      if (ld_we && !ld_sel && ld_lane == 2'd3) um3[ld_addr] <= ld_data;
    end
`ifdef ALTERA_RESERVED_QIS
    if (INIT_GEO) begin : init
      initial begin
        $readmemh("geo_um0.mem", um0);
        $readmemh("geo_um1.mem", um1);
        $readmemh("geo_um2.mem", um2);
        $readmemh("geo_um3.mem", um3);
      end
    end
`endif
    always_ff @(posedge clk) begin
      if (adv || rst) begin
        uw[19:0]  <= um0[upc_next];
        uw[39:20] <= um1[upc_next];
        uw[59:40] <= um2[upc_next];
        uw[79:60] <= um3[upc_next];
      end
    end
  end endgenerate

  wire [7:0] x_cb   = ir[35:28];
  wire [7:0] x_cd   = ir[44:37];
  wire [3:0] x_op   = ir[49:46];
  wire [1:0] x_bsrc = ir[51:50];
  wire       x_we   = ir[52];
  wire       x_mar  = ir[53];
  wire [1:0] x_mem  = ir[55:54];
  wire       x_minc = ir[56];
  wire       x_cmp  = ir[57];
  wire [2:0] x_xop  = ir[60:58];
  wire [4:0] x_sh   = ir[65:61];
  wire [2:0] x_cw   = ir[68:66];

  // ------------------------------------------------------------------ index registers
  logic [7:0][3:0] xr;
  wire [8:0] a_adr_n = uw[27] ? {2'b01, xr[uw[24:22]], uw[21:19]} : {uw[69], uw[26:19]};
  wire [8:0] b_adr_n = uw[36] ? {2'b01, xr[uw[33:31]], uw[30:28]} : {uw[70], uw[35:28]};
  wire [8:0] d_adr_n = uw[45] ? {2'b01, xr[uw[42:40]], uw[39:37]} : {uw[71], uw[44:37]};

  // ------------------------------------------------------------------ register file
  logic [31:0] rfa [0:511];
  logic [31:0] rfb [0:511];
  logic [31:0] qa, qb;          // read with the addresses of the word about to execute
  logic [8:0]  d_adr;
  logic        byp_a, byp_b;    // ... and what was written in that same clock
  logic [31:0] byp_d;
  logic        rf_we;
  logic [8:0]  rf_wadr;
  logic [31:0] rf_wd;
  logic [19:0] ld_lo;

`ifdef ALTERA_RESERVED_QIS
  generate if (INIT_GEO) begin : init_rf
    initial begin
      $readmemh("geo_rf.mem", rfa);
      $readmemh("geo_rf.mem", rfb);
    end
  end endgenerate
`endif
  always_ff @(posedge clk) begin
    if (ld_we && ld_sel && ld_lane == 2'd0) ld_lo <= ld_data;
    if (rf_we) begin
      rfa[rf_wadr] <= rf_wd;
      rfb[rf_wadr] <= rf_wd;
    end
    if (adv || rst) begin
      qa    <= rfa[a_adr_n];
      qb    <= rfb[b_adr_n];
      d_adr <= d_adr_n;
      byp_a <= rf_we && rf_wadr == a_adr_n;
      byp_b <= rf_we && rf_wadr == b_adr_n;
      byp_d <= rf_wd;
    end
  end
  wire [31:0] a_bus = byp_a ? byp_d : qa;
  wire [31:0] rf_b  = byp_b ? byp_d : qb;

  // ------------------------------------------------------------------ B bus, integer unit
  logic [23:0] mar;
  logic [31:0] mdr;
  logic [31:0] b_bus;
  always_comb begin
    unique case (x_bsrc)
      2'd0:    b_bus = rf_b;
      2'd1:    b_bus = mdr;
      2'd2:    b_bus = {24'd0, x_cb};
      default: b_bus = {8'd0, mar};
    endcase
  end
  // ONE ADDER for add and subtract (a - b = a + ~b + 1; Quartus builds an adder per case arm: two stood here) - the
  // same values, fewer ALM (2026-12-05, for the row fill's second memory port). (One shifter for both directions,
  // b >> n as the bit-reversed word shifted left, put a multiplexer on the engine's longest path: register file ->
  // B -> shift -> result -> register file; builds without physical synthesis missed timing there.)
  wire [31:0] as_sum = a_bus + (x_op[0] ? ~b_bus : b_bus) + {31'd0, x_op[0]};     // op 8 add, 9 subtract
  logic [31:0] res;
  always_comb begin
    unique case (x_op)
      4'd8, 4'd9: res = as_sum;
      4'd10:   res = a_bus & b_bus;
      4'd11:   res = a_bus | b_bus;
      4'd12:   res = a_bus ^ b_bus;
      4'd14:   res = b_bus >> x_sh;
      4'd15:   res = b_bus << x_sh;
      default: res = b_bus;
    endcase
  end
  // floats compared as sign and magnitude; +0 equals -0, a NaN is not treated apart
  wire both0 = (a_bus[30:0] == 31'd0) && (b_bus[30:0] == 31'd0);
  wire maglt = a_bus[30:0] < b_bus[30:0];
  wire mageq = a_bus[30:0] == b_bus[30:0];
  wire c_eq  = both0 || (a_bus[31] == b_bus[31] && mageq);
  wire c_lt  = !both0 && ((a_bus[31] && !b_bus[31]) ||
                          (!a_bus[31] && !b_bus[31] && maglt) ||
                          (a_bus[31] && b_bus[31] && !maglt && !mageq));
  logic f_lt, f_eq, i_z, i_n;
  logic [3:0] key;
  logic       cw_ok;            // a conditional move: the write depends on the latched flags
  always_comb begin
    unique case (x_cw)
      3'd1:    cw_ok = f_lt;
      3'd2:    cw_ok = !f_lt;
      3'd3:    cw_ok = i_n;
      3'd4:    cw_ok = !i_n;
      3'd5:    cw_ok = i_z;
      3'd6:    cw_ok = !i_z;
      default: cw_ok = 1'b1;
    endcase
  end
  wire x_wr = x_we && cw_ok;

  // ------------------------------------------------------------------ float units
  // operands are registered at the word's end, the unit starts in the next clock and its
  // result is written six clocks after the word: tags follow it through the pipeline. The
  // adder is the longest unit; the multiplier's result and the integer wait a clock for it.
  wire is_fp  = x_op == 4'd1 || x_op == 4'd2 || x_op == 4'd3 || x_op == 4'd5;
  wire is_div = x_op == 4'd4 || x_op == 4'd6;
  logic [31:0] fa, fb;
  // k: 0 add, 1 sub, 2 mul, 3 float to integer
  typedef struct packed { logic v; logic [1:0] k; logic [8:0] d; } tag_t;
  tag_t tg [0:5];
  wire        rst_n = !rst;
  wire [31:0] add_q, mul_r;
  wire        mul_v;
  wire        a_hold = EXT_ADD && xa_hold;
  assign xa_v   = tg[0].v && !tg[0].k[1];
  assign xa_sub = tg[0].k[0];
  assign xa_a   = fa;
  assign xa_b   = fb;
  generate if (EXT_ADD) begin : xadd
    assign add_q = xa_q;
  end else begin : iadd
    fpe_add u_add (.clk, .rst_n, .in_valid(tg[0].v && !tg[0].k[1]), .a(fa), .b(fb), .sub(tg[0].k[0]),
                  .out_valid(), .result(add_q), .overflow(), .underflow(), .invalid());
  end endgenerate
  // the multiplier (rtl/fpe/fpe_mul.sv, two stages): its result is written four clocks after the word, its
  // tag enters the pipeline at tg[3]; a multiply waits a clock if another float operation's tag would come
  // into tg[3] at the same time (one in tg[2]: tools/fpe_ucode.py does not let that happen)
  // (float to integer is the multiplier's too: rtl/fpe/fpe_mul.sv, f_f2i says the operands are such a word's)
  logic       f_f2i;
  fpe_mul u_mul (.clk, .a(fa), .b(fb), .f2i(f_f2i), .result(mul_r));
  wire        mul_hz = (x_op == 4'd3 || x_op == 4'd5) && tg[2].v;

  logic [31:0] dva, dvb, dv_res;
  logic [8:0]  dv_dst;
  logic        dv_go, dv_run, dv_pend, dv_sq;
  wire         dv_v;
  wire [31:0]  dv_q;
  assign xd_go = dv_go;
  assign xd_sq = dv_sq;
  assign xd_a  = dva;
  assign xd_b  = dvb;
  generate if (EXT_DIV) begin : xdiv
    assign dv_v = xd_v;
    assign dv_q = xd_q;
  end else begin : idiv
    wire         fd_v, sq_v;
    wire [31:0]  fd_q, sq_q;
    fp_div u_div (.clk, .rst_n, .in_valid(dv_go && !dv_sq), .a(dva), .b(dvb), .busy(),
                  .out_valid(fd_v), .result(fd_q), .overflow(), .underflow(), .div_by_zero(), .invalid());
    fpe_sqrt u_sqrt (.clk, .rst_n, .in_valid(dv_go && dv_sq), .a(dvb), .busy(), .out_valid(sq_v),
                     .result(sq_q));
    assign dv_v = fd_v || sq_v;
    assign dv_q = sq_v ? sq_q : fd_q;
  end endgenerate

  // one write to the register file per clock: a float result first, then the quotient, then
  // the executing word's integer result, which waits for the others
  wire        w_fp   = tg[5].v;
  wire [31:0] fp_q   = tg[5].k == 2'd2 ? mul_r : add_q;
  wire        w_div  = dv_pend && !w_fp;
  wire        w_wait = x_wr && (w_fp || dv_pend);
  wire        w_int  = x_wr && adv;
  assign rf_we   = (ld_we && ld_sel && ld_lane == 2'd1) || w_fp || w_div || w_int;
  assign rf_wadr = (ld_we && ld_sel) ? ld_addr[8:0] : w_fp ? tg[5].d : w_div ? dv_dst : d_adr;
  assign rf_wd   = (ld_we && ld_sel) ? {ld_data[11:0], ld_lo} : w_fp ? fp_q : w_div ? dv_res : res;

  // ------------------------------------------------------------------ memory
  // an access takes two clocks with a memory that answers in the clock after the request: the
  // request goes out in the word's first clock, straight from the word (2026-11-22; before, it went
  // out a clock later: three clocks an access). Address and data need no copy: MAR, the operands and
  // the MDR change only when the word ends.
  // A word that reads may use the MDR of the read before it (B bus) until it ends, so the new
  // word waits in mdr_n if the word cannot end with the answer.
  typedef enum logic [1:0] {M_IDLE, M_WAIT, M_DONE} mst_t;
  mst_t ms;
  logic [31:0] mdr_n;
  wire  m_act  = x_mem != 2'd0;
  wire  m_done = (ms == M_WAIT && bus_ack) || ms == M_DONE;
  assign bus_req   = (ms == M_IDLE && m_act && !halted) || ms == M_WAIT;
  assign bus_we    = x_mem == 2'd2;
  assign bus_addr  = mar;
  assign bus_wdata = b_bus;

  // a word with a repeat count holds the sequencer for that many clocks more; like a wait for
  // the memory, the next word's operands are read in the clock it advances
  logic [4:0] rep_cnt;
  assign adv = !halted && !w_wait && (!m_act || m_done) && (!is_div || !dv_run) && rep_cnt == 5'd0 && !mul_hz && !a_hold;

  always_ff @(posedge clk) begin
    if (rst) begin
      ms <= M_IDLE;
      dv_go <= 1'b0; dv_run <= 1'b0; dv_pend <= 1'b0; halted <= 1'b0; rep_cnt <= 5'd0;
      for (int i = 0; i < 6; i++) tg[i] <= '0;
      for (int i = 0; i < 8; i++) xr[i] <= i[3:0];
    end else begin
      // tags and the float-to-integer result move on every clock
      tg[0] <= '0;
      for (int i = 1; i < 6; i++) tg[i] <= tg[i-1];
      if (a_hold) begin tg[0] <= tg[0]; tg[1] <= '0; end      // the add waits for the adder (and the engine: adv)
      dv_go <= 1'b0;
      if (dv_v) begin dv_res <= dv_q; dv_pend <= 1'b1; end
      if (w_div) begin dv_pend <= 1'b0; dv_run <= 1'b0; end

      unique case (ms)
        M_IDLE: if (m_act && !halted) begin
          ms <= M_WAIT;
        end
        M_WAIT: if (bus_ack) begin
          ms <= adv ? M_IDLE : M_DONE;
          mdr_n <= bus_rdata;
        end
        default: if (adv) ms <= M_IDLE;
      endcase

      if (adv) rep_cnt <= uw[76:72];
      else if (rep_cnt != 5'd0 && !a_hold) rep_cnt <= rep_cnt - 5'd1;   // (a word's wait is for a float result:
                                                                          // it does not run while an add waits)
      if (adv) begin
        if (x_mem == 2'd1) mdr <= ms == M_WAIT ? bus_rdata : mdr_n;
        if (is_fp) begin
          fa <= a_bus; fb <= b_bus; f_f2i <= x_op == 4'd5;
          if (x_op == 4'd3 || x_op == 4'd5) tg[3] <= '{v: 1'b1, k: 2'd2, d: d_adr};
          else tg[0] <= '{v: 1'b1, k: x_op[1:0] - 2'd1, d: d_adr};
        end
        if (is_div) begin
          dva <= a_bus; dvb <= b_bus; dv_dst <= d_adr; dv_go <= 1'b1; dv_run <= 1'b1;
          dv_sq <= x_op == 4'd6;
        end
        if (x_mar)       mar <= res[23:0];
        else if (x_minc) mar <= mar + 24'd1;
        if (x_cmp) begin
          f_lt <= c_lt; f_eq <= c_eq; i_z <= res == 32'd0; i_n <= res[31];
        end
        unique case (x_xop)
          3'd1: xr[x_cd[2:0]] <= x_cd[6:3];
          3'd2: begin xr[x_cd[2:0]] <= xr[x_cd[5:3]]; xr[x_cd[5:3]] <= xr[x_cd[2:0]]; end
          3'd3: key <= res[3:0];
          3'd4: xr[x_cd[2:0]] <= res[3:0];
          default: ;
        endcase
        if (ir[13:11] == 3'd7) halted <= 1'b1;
      end
    end
  end

  // ------------------------------------------------------------------ sequencer
  wire [UA-1:0] n_addr = uw[UA-1:0];
  wire [2:0]    n_seq  = uw[13:11];
  wire [3:0]    n_cond = uw[17:14];
  wire          n_inv  = uw[18];
  wire fp_busy = tg[0].v || tg[1].v || tg[2].v || tg[3].v || tg[4].v || tg[5].v || dv_run;
  logic cond;
  always_comb begin
    unique case (n_cond)
      4'd1:    cond = f_lt;
      4'd2:    cond = f_eq;
      4'd3:    cond = f_lt || f_eq;
      4'd4:    cond = i_z;
      4'd5:    cond = i_n;
      4'd6:    cond = dv_run;
      4'd7:    cond = fp_busy;
      default: cond = 1'b0;
    endcase
    cond = cond ^ n_inv;
  end
  logic [UA-1:0] ustk [0:3];
  logic [1:0]    usp;
  wire  [UA-1:0] upc_inc = upc + 1'b1;
  always_comb begin
    unique case (n_seq)
      3'd1, 3'd2: upc_next = n_addr;
      3'd3:       upc_next = ustk[usp - 2'd1];
      3'd4:       upc_next = n_addr | {{(UA-4){1'b0}}, key};
      3'd5:       upc_next = cond ? n_addr : upc_inc;
      default:    upc_next = upc_inc;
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
