// SPDX-License-Identifier: GPL-3.0-or-later
//
// The receiving end of a 3D block's memory port: read data arrive in the order the reads were
// taken and cannot be held back, so a block may only ask for as many words as it has room
// for. This queue keeps the words and counts the room: `room` is what is neither in the
// queue nor already asked for; a block reserves the words of a read job (res_n: 1, 8, or up to
// 32 for the row fill's bursts, 2026-12-05) in the clock the job is taken.
// (2026-12-01) The words are in a block RAM (until then an MLAB with an unregistered read: a LAB
// each 20 bits, and the build is short of LABs). The word that is the head after this clock is
// read a clock ahead; a word pushed is counted a clock later, when the RAM has it.
module g3d_rdq #(
    parameter int DW = 32,
    parameter int AW = 4              // 2**AW words
) (
    input  logic          clk,
    input  logic          rst,
    input  logic          push,       // m_rvalid
    input  logic [DW-1:0] din,
    input  logic          pop,
    output logic [DW-1:0] dout,       // the oldest word; valid while `count` is not 0
    output logic [AW:0]   count,
    input  logic          reserve,    // a read job was taken this clock ...
    input  logic [AW:0]   res_n,      // ... for this many words
    output logic [AW:0]   room
);
  (* ramstyle = "M10K, no_rw_check" *) logic [DW-1:0] mem [0:(1<<AW)-1];
  logic [AW-1:0] wp, rp;
  logic [AW:0]   held;                // words in the queue or asked for
  logic          push_d;
  wire  [AW-1:0] rp_n = pop ? rp + 1'd1 : rp;

  always_ff @(posedge clk) begin
    if (push) mem[wp] <= din;
    dout <= mem[rp_n];
  end

  always_ff @(posedge clk) begin
    if (rst) begin
      wp <= '0;
      rp <= '0;
      count <= '0;
      held <= '0;
      push_d <= 1'b0;
    end else begin
      if (push) wp <= wp + 1'd1;
      if (pop) rp <= rp + 1'd1;
      push_d <= push;
      count <= count + (push_d ? 1'd1 : 1'd0) - (pop ? 1'd1 : 1'd0);
      held <= held + (reserve ? res_n : '0) - (pop ? 1'd1 : 1'd0);
    end
  end
  assign room = (AW + 1)'(1 << AW) - held;
endmodule
