#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
"""Derive the I/O board with z80u from the MiSTer core's module.

    tools/z80u_board.py      writes rtl/m1/m1_ioz80_u.sv

third_party/sega-model1-mister/rtl/io/m1_ioz80.sv instantiates tv80s. The file written is that module
as m1_ioz80_u with z80u (rtl/z80u/z80u.sv) in its place, and its CTC as m1_ctc_u so that both
boards can be in one build (tools/sim_ioz80u.sh compares them) - with channel 1 only, the one the board's
program uses (CTC_SLIM below). Nothing else is changed (GPL-3.0, alphanu1/sega-model1-mister).

z80u equals tv80s when its clock enable comes every eighth clock or less often (rtl/z80u/z80u.sv). With more it
loses enables and is slower, as on the second board, whose default is 1/2.
"""
import os

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
SRC = os.path.join(ROOT, "third_party", "sega-model1-mister", "rtl", "io", "m1_ioz80.sv")
DST = os.path.join(ROOT, "rtl", "m1", "m1_ioz80_u.sv")

with open(SRC, encoding="utf-8") as f:
    s = f.read()
for old, new in (("module m1_ioz80 #(", "module m1_ioz80_u #("),
                 ("  tv80s u_z80 (", "  z80u u_z80 ("),
                 ("  m1_ctc ctc (", "  m1_ctc_u ctc ("),
                 ("module m1_ctc (", "module m1_ctc_u (")):
    assert s.count(old) == 1, old
    s = s.replace(old, new)

# z80u's second program (DUAL, 2026-11-23): the music board's (rtl/dsb/m1_dsb.sv) takes turns with this
# board's on the one Z80; its side of the Z80 is brought out as x_*
X_PARAM = """  parameter int unsigned CEN_DEN2 = 2,
  // z80u DUAL: a second program (the music board's) takes turns with this board's on the one Z80
  parameter bit DUAL = 1'b0
"""
X_PORTS = """  input  logic        io2,
  // the Z80's second program (z80u DUAL): x_on it exists (this board's enables then come twice as
  // often, as the two programs take turns); its enable, /INT and data bus; the Z80's pins, which
  // are the second program's while x_ctx is high (this board sees idle strobes then)
  input  logic        x_on,
  input  logic        x_cen,
  input  logic        x_int_n,
  input  logic  [7:0] x_di,
  output logic        x_ctx,
  output logic [15:0] x_a,
  output logic  [7:0] x_dout,
  output logic        x_m1_n,
  output logic        x_mreq_n,
  output logic        x_iorq_n,
  output logic        x_rd_n,
  output logic        x_wr_n,
"""
X_CPU = """  logic z_m1_n, z_mreq_n, z_iorq_n, z_rd_n, z_wr_n;
  assign m1_n   = z_m1_n   || x_ctx;
  assign mreq_n = z_mreq_n || x_ctx;
  assign iorq_n = z_iorq_n || x_ctx;
  assign rd_n   = z_rd_n   || x_ctx;
  assign wr_n   = z_wr_n   || x_ctx;
  assign x_a = A;
  assign x_dout = dout;
  assign {x_m1_n, x_mreq_n, x_iorq_n, x_rd_n, x_wr_n} = {z_m1_n, z_mreq_n, z_iorq_n, z_rd_n, z_wr_n};
  z80u #(.DUAL(DUAL)) u_z80 ("""
X_PINS_OLD = """    .m1_n(m1_n), .mreq_n(mreq_n), .iorq_n(iorq_n), .rd_n(rd_n), .wr_n(wr_n),
    .rfsh_n(), .halt_n(), .busak_n(),
    .A(A), .di(di), .dout(dout)
"""
X_PINS = """    .m1_n(z_m1_n), .mreq_n(z_mreq_n), .iorq_n(z_iorq_n), .rd_n(z_rd_n), .wr_n(z_wr_n),
    .rfsh_n(), .halt_n(), .busak_n(),
    .A(A), .di(di), .dout(dout),
    .late(), .dual_on(x_on), .cen1(x_cen), .int_n1(x_int_n), .di1(x_di), .ctx(x_ctx)
"""
for old, new in (("  parameter int unsigned CEN_DEN2 = 2\n", X_PARAM),
                 ("  input  logic        io2,\n", X_PORTS),
                 ("  wire  [CEN_AW-1:0] cen_num = io2 ? CEN_AW'(CEN_NUM2) : CEN_AW'(CEN_NUM);",
                  "  wire  [CEN_AW-1:0] cen_num = io2 ? CEN_AW'(CEN_NUM2) : (DUAL && x_on) ? CEN_AW'(2 * CEN_NUM)"
                  " : CEN_AW'(CEN_NUM);"),
                 ("  z80u u_z80 (", X_CPU),
                 (X_PINS_OLD, X_PINS)):
    assert s.count(old) == 1, old
    s = s.replace(old, new)
# THE CTC WITH ONE CHANNEL (2026-12-03, to make room on the FPGA): see the module's comment. The MiSTer core's
# m1_ctc (all four channels) stays in its board, the reference of tools/sim_ioz80u.sh.
CTC_SLIM = """module m1_ctc_u (
  input  logic        clk,
  input  logic        rst_n,
  input  logic        cen,          // one Z80 system clock: the prescaler input

  input  logic        wr,           // one pulse per I/O write to this CTC
  input  logic  [1:0] ch,           // channel = port address bits 1:0
  input  logic  [7:0] wdata,
  output logic  [7:0] rdata,        // channel 1's down-counter

  output logic        int_req,      // to the Z80's /INT, active high here
  output logic  [7:0] vector,       // what an acknowledge would put on the bus
  input  logic        inta,         // one pulse at the start of an acknowledge
  input  logic        reti          // one pulse when RETI is fetched
);

  // CHANNEL 1 ONLY (openfpga-model1, 2026-12-03: tools/z80u_board.py puts this module in place of the MiSTer
  // core's m1_ctc, described above, which has all four - about 100 ALMs less).
  // EPR-16891, the only program this board runs, uses the CTC like this: the vector E8 to channel 0 (17AB),
  // channel 1 as its timer with the interrupt (181B: control A5, time constant 26), channels 2 and 3 as
  // timers WITHOUT interrupt (1824, 0247: control 17 and a time constant - the baud rates of a serial link
  // that this core does not build); it reads no counter. So channels 0, 2 and 3 do nothing that anything
  // sees: here they only keep track of which write is a control word and which a time constant (want_tc),
  // so that a time constant is never taken for a control word or the vector. Channel 1 is the MiSTer
  // core's, line for line; a counter read gives channel 1's whatever the channel.
  // tools/sim_ioz80u.sh +io2=1 compares this board with the MiSTer core's at the Z80's pins and all outputs.
  logic [7:0] ctrl, tc, presc;
  logic [8:0] cnt;                  // 1..256; a time constant of 0 is 256
  logic [3:0] want_tc;
  logic       running, pend, ius;
  logic [4:0] vbase;

  wire        tick = presc == (ctrl[5] ? 8'd255 : 8'd15);

  assign int_req = pend && !ius;
  assign vector  = {vbase, 1'b0, int_req, 1'b0};
  assign rdata   = cnt[7:0];

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      ctrl <= 8'h00; tc <= 8'h00; cnt <= 9'd256; presc <= 8'd0;
      want_tc <= 4'd0; running <= 1'b0; pend <= 1'b0; ius <= 1'b0;
      vbase <= 5'd0;
    end else begin
      // ------------------------------------------------------------ counting
      // Timer mode only (bit 6 = 0); counter mode has no input here.
      if (cen && running && !ctrl[6]) begin
        if (tick) begin
          presc <= 8'd0;
          if (cnt == 9'd1) begin
            cnt <= (tc == 8'd0) ? 9'd256 : {1'b0, tc};
            if (ctrl[7]) pend <= 1'b1;
          end else
            cnt <= cnt - 9'd1;
        end else
          presc <= presc + 8'd1;
      end

      // ------------------------------------------------------------ writes
      if (wr) begin
        if (want_tc[ch]) begin
          want_tc[ch] <= 1'b0;
          if (ch == 2'd1) begin
            tc      <= wdata;
            cnt     <= (wdata == 8'd0) ? 9'd256 : {1'b0, wdata};
            presc   <= 8'd0;
            // Automatic start in timer mode; a trigger-started timer waits for
            // an edge that nothing on this board supplies.
            running <= !ctrl[3];
          end
        end else if (wdata[0]) begin
          if (wdata[2]) want_tc[ch] <= 1'b1;
          if (ch == 2'd1) begin
            ctrl <= wdata;
            if (wdata[1]) running <= 1'b0;   // software reset
            if (!wdata[7]) pend   <= 1'b0;   // interrupt disabled
          end
        end else if (ch == 2'd0) begin
          vbase <= wdata[7:3];
        end
      end

      // ------------------------------------------------------- the chain
      // An acknowledge and a new tick can coincide; the tick wins (it is a new
      // request), which is what a pending latch does.
      if (inta && int_req) begin
        ius <= 1'b1;
        if (!(cen && running && cnt == 9'd1 && tick)) pend <= 1'b0;
      end
      if (reti && ius) ius <= 1'b0;
    end
  end

endmodule"""
i = s.index("module m1_ctc_u (")
j = s.index("endmodule", i) + len("endmodule")
assert s.find("module ", j) < 0          # the CTC is the file's last module
s = s[:i] + CTC_SLIM + s[j:]

head = ("// Written by tools/z80u_board.py from third_party/sega-model1-mister/rtl/io/m1_ioz80.sv: the same\n"
        "// board with z80u in place of tv80s (module m1_ioz80_u; its CTC, m1_ctc_u, with channel 1 only). Do not edit.\n"
        "// z80u equals tv80s with an enable every eighth clock or fewer; with more it is slower.\n//\n")
i = s.index("// SPDX-License-Identifier")
j = s.index("\n", i) + 1
s = s[:j] + "//\n" + head.rstrip("/\n") + "\n" + s[j:]
with open(DST, "w", encoding="utf-8", newline="\n") as f:
    f.write(s)
print("wrote", DST)
