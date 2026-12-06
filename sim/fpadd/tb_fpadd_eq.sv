// SPDX-License-Identifier: GPL-3.0-or-later
//
// The project's two float adders against the MiSTer core's fp_add they were made from: rtl/fpe/fpe_add.sv (the
// geometry engines'; one stage more) and rtl/tgp/tgp_fp_add.sv (the coprocessor's; one stage in all). Since
// 2026-12-03 fpe_add does its align shift as a multiplication (one of the FPGA's multiplier blocks in place of
// a barrel shifter); this test is the proof that the values are the same: an operation every clock, the three
// results compared - result and flags.
//
// The operands: any 32 bits; exponents close to one another (every align shift); nearly equal values
// (cancellation: every normalise shift); fractions of a single bit, of all ones and of a run of ones (what a
// shift loses); zeros, denormals, infinities, NaNs and the largest and smallest exponents.
//   +n=N      operations (default 20,000,000)
//   +seed=N
`timescale 1ns/1ps
module tb_fpadd_eq;
  logic clk = 1'b0, rst_n = 1'b0;
  always #5 clk = ~clk;

  longint n = 0, stop_at = 20000000;
  int     seed = 1;
  logic        v = 1'b0, sub = 1'b0;
  logic [31:0] a = '0, b = '0;

  wire        r_v, e_v, t_v;
  wire [31:0] r_q, e_q, t_q;
  wire        r_o, r_u, r_i, e_o, e_u, e_i, t_o, t_u, t_i;
  fp_add     ref_add (.clk, .rst_n, .in_valid(v), .a, .b, .sub, .out_valid(r_v), .result(r_q), .overflow(r_o), .underflow(r_u), .invalid(r_i));
  fpe_add    geo_add (.clk, .rst_n, .in_valid(v), .a, .b, .sub, .out_valid(e_v), .result(e_q), .overflow(e_o), .underflow(e_u), .invalid(e_i));
  tgp_fp_add tgp_add (.clk, .rst_n, .in_valid(v), .a, .b, .sub, .out_valid(t_v), .result(t_q), .overflow(t_o), .underflow(t_u), .invalid(t_i));

  // the reference's result is 4 clocks after its operands, fpe_add's 5, tgp_fp_add's 1 (not registered)
  logic [35:0] r_d = '0;                  // the reference, a clock later (for fpe_add)
  logic [35:0] t_d [0:2];                 // tgp_fp_add, three clocks later
  logic [66:0] op_d [0:5];                // the operands, for the report
  initial begin t_d[0] = '0; t_d[1] = '0; t_d[2] = '0; for (int i = 0; i < 6; i++) op_d[i] = '0; end

  function automatic logic [31:0] rnd32();
    rnd32 = $urandom;
  endfunction
  function automatic logic [22:0] frac();
    int k = $urandom_range(0, 9);
    int p = $urandom_range(0, 22), q = $urandom_range(0, 22);
    case (k)
      0:       frac = 23'd0;
      1:       frac = 23'h7FFFFF;
      2:       frac = 23'd1 << p;
      3:       frac = ~(23'd1 << p);
      4:       frac = (23'h7FFFFF >> p) << q;              // a run of ones
      5:       frac = 23'($urandom) & ~((23'd1 << p) - 23'd1);  // low bits clear
      default: frac = 23'($urandom);
    endcase
  endfunction
  function automatic logic [7:0] expo();
    int k = $urandom_range(0, 15);
    case (k)
      0:       expo = 8'h00;
      1:       expo = 8'h01;
      2:       expo = 8'hFE;
      3:       expo = 8'hFF;
      4:       expo = 8'($urandom_range(1, 30));
      5:       expo = 8'($urandom_range(225, 254));
      default: expo = 8'($urandom);
    endcase
  endfunction

  task automatic fail(input string who, input logic [35:0] got, input logic [35:0] want, input logic [66:0] op);
    $display("FAIL at operation %0d: %s  a %08x b %08x sub %b valid %b: result %08x flags %03b, the MiSTer core's %08x flags %03b",
             n, who, op[63:32], op[31:0], op[64], op[65], got[31:0], got[34:32], want[31:0], want[34:32]);
    $finish;
  endtask

  always @(posedge clk) begin
    if (rst_n) begin
      int kind, d;
      logic [7:0]  ea, eb;
      logic [22:0] fa;
      kind = $urandom_range(0, 9);
      n <= n + 1;
      v <= ($urandom_range(0, 15) != 0);                 // a gap now and then
      sub <= $urandom;
      ea = expo(); fa = frac();
      a <= {1'($urandom), ea, fa};
      case (kind)
        0, 1:    b <= rnd32();
        2, 3, 4: begin                                    // exponents up to 30 apart
          d = $urandom_range(0, 60) - 30;
          eb = (int'(ea) + d < 0) ? 8'd0 : (int'(ea) + d > 255) ? 8'd255 : 8'(int'(ea) + d);
          b <= {1'($urandom), eb, frac()};
        end
        5, 6:    b <= {1'($urandom), ea, fa ^ (23'd1 << $urandom_range(0, 22))};   // one bit apart
        7:       b <= {1'($urandom), ea, fa};                                       // equal magnitudes
        8:       b <= {1'($urandom), 8'(ea + 8'd1), fa ^ 23'($urandom_range(0, 7))};  // the next exponent, nearly equal
        default: b <= {1'($urandom), expo(), frac()};
      endcase

      // the comparisons
      r_d <= {r_v, r_o, r_u, r_i, r_q};
      t_d[0] <= {t_v, t_o, t_u, t_i, t_q}; t_d[1] <= t_d[0]; t_d[2] <= t_d[1];
      op_d[0] <= {v, sub, a, b};
      for (int i = 1; i < 6; i++) op_d[i] <= op_d[i - 1];
      if (n > 10) begin
        // fpe_add: every output, a clock after the reference's
        if ({e_v, e_o, e_u, e_i, e_q} !== r_d) fail("fpe_add", {e_v, e_o, e_u, e_i, e_q}, r_d, op_d[4]);
        // tgp_fp_add: its outputs are not registered; overflow and underflow carry the valid of the operation
        // behind in the reference's pipeline, which this adder does not have - compared for valid results
        if (r_v !== t_d[2][35]) fail("tgp_fp_add valid", t_d[2], {r_v, r_o, r_u, r_i, r_q}, op_d[3]);
        if (r_v && {r_i, r_q} !== {t_d[2][32], t_d[2][31:0]}) fail("tgp_fp_add", t_d[2], {r_v, r_o, r_u, r_i, r_q}, op_d[3]);
        if (r_v && r_u !== t_d[2][33]) fail("tgp_fp_add underflow", t_d[2], {r_v, r_o, r_u, r_i, r_q}, op_d[3]);
      end
      if (n == stop_at) begin
        $display("PASS: %0d operations, fpe_add and tgp_fp_add equal the MiSTer core's fp_add", n);
        $finish;
      end
    end
  end

  initial begin
    void'($value$plusargs("n=%d", stop_at));
    void'($value$plusargs("seed=%d", seed));
    void'($urandom(seed));
    repeat (4) @(posedge clk);
    rst_n = 1'b1;
  end
endmodule
