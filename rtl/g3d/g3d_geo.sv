// SPDX-License-Identifier: GPL-3.0-or-later
//
// g3d_geo: stage A of the 3D layer (docs/stage4.md): the list walker (g3d_walker) and two
// geometry engines (rtl/fpe/fpe.sv with the microprogram of tools/geo_ucode.py), their job
// RAMs and the copy of the palette entries the 3D colours come from.
//
// THE PALETTE AT THE START: a picture's colours are those of the palette when its stage A
// starts (the list and its palette are final then: the game writes the next picture's palette
// while this one is still being made). At `start` the live copy (written by every palette write
// of the system) is copied into a second one (1025 clocks), which alone the engines read; then the
// walker starts.
//
// Each engine's bus is decoded here: its job RAM (two slots of 32 words at JOB_W, the higher
// address bits ignored) and the palette copy (entries 1000-13FF at PAL_W, entry 0 at
// PAL_W + 400) are on chip and answer a clock after the request; everything else goes out on
// the engine's own memory port, one word at a time.
module g3d_geo #(
    parameter logic [23:0] LIST_W = 24'h180000,
    parameter logic [23:0] TGP_W  = 24'hB00000,
    parameter logic [23:0] LP_W   = 24'hB80000,
    parameter logic [23:0] PRAM_W = 24'hC00000,
    parameter logic [23:0] REC0_W = 24'hBA0000,
    parameter logic [23:0] REC1_W = 24'hBB0000,
    parameter logic [23:0] ROM_W  = 24'h700000,   // polygon ROM (byte 1C00000), 4 M words
    parameter logic [23:0] JOB_W  = 24'hFF0000,
    parameter logic [23:0] PAL_W  = 24'hFFF000
) (
    input  logic        clk,
    input  logic        rst,
    input  logic        start,
    input  logic        list1,
    input  logic [13:0] list_top,       // the highest list word the V60 has written (g3d_walker's copy)
    input  logic        odd,
    output logic        busy,

    // the system's palette writes (word index into the palette, 0-1FFF)
    input  logic        pal_we,
    input  logic [1:0]  pal_be,         // its bytes
    input  logic [12:0] pal_idx,
    input  logic [15:0] pal_wd,

    // the walker's memory port
    output logic        m_valid,
    input  logic        m_ready,
    output logic        m_write,
    output logic        m_line,
    output logic [31:0] m_ldata,
    input  logic        m_ltake,
    output logic [23:0] m_addr,
    output logic        m_p1,           // the job is the colour unit's: PSRAM 1 (g3d_mem's w_p1) ...
    output logic [23:0] m_wadr,         // ... else the walker's, with this address (m_addr before the choice)
    output logic [31:0] m_wdata,
    output logic [3:0]  m_mask,
    input  logic        m_rvalid,
    input  logic [31:0] m_rdata,

    // the engines' memory ports (docs/stage4.md's shape, word addresses; one job at a time)
    output logic [1:0]        e_valid,
    input  logic [1:0]        e_ready,
    output logic [1:0]        e_write,
    output logic [1:0]        e_line,
    output logic [1:0][23:0]  e_addr,
    output logic [1:0][31:0]  e_ldata,        // a record's words (a write is a line of 8) ...
    input  logic [1:0]        e_ltake,        // ... as the memory takes them
    input  logic [1:0]        e_rvalid,
    input  logic [1:0][31:0]  e_rdata,

    // tables for the sort
    output logic        s_we,
    output logic [9:0]  s_adr,
    output logic [67:0] s_wd,
    output logic        g_we,
    output logic [5:0]  g_adr,
    output logic [85:0] g_wd,
    output logic [10:0] n_seg,
    output logic [6:0]  n_grp
);

  // ------------------------------------------------------------------ the walker
  logic        j_we, j_e;
  logic        rst_slot = 1'b0;          // while reset: the slot whose command word is cleared
  always_ff @(posedge clk) rst_slot <= rst ? !rst_slot : 1'b0;
  logic [5:0]  j_adr;
  logic [31:0] j_wd, j_rd;
  logic [1:0]  e_done;

  logic w_busy, w_start;
  logic        wk_valid, wk_ready, wk_write, wk_rvalid, wk_line;
  logic [23:0] wk_addr;
  logic [31:0] wk_wdata;
  logic [3:0]  wk_mask;
  g3d_walker #(.LIST_W(LIST_W), .TGP_W(TGP_W), .LP_W(LP_W), .PRAM_W(PRAM_W),
               .REC0_W(REC0_W), .REC1_W(REC1_W)) walker (
    .clk, .rst, .start(w_start), .list1, .list_top, .odd, .busy(w_busy),
    .m_valid(wk_valid), .m_ready(wk_ready), .m_write(wk_write), .m_line(wk_line), .m_ldata, .m_ltake, .m_addr(wk_addr), .m_wdata(wk_wdata),
    .m_mask(wk_mask), .m_rvalid(wk_rvalid), .m_rdata,
    .j_we, .j_e, .j_adr, .j_wd, .j_rd, .e_done, .x_idle(!cu_busy),
    .s_we, .s_adr, .s_wd, .g_we, .g_adr, .g_wd, .n_seg, .n_grp
  );

  // ------------------------------------------------------------------ the palette copies
  // the live copy: entries 1000-13FF in block RAM, entry 0 in a register
  logic [7:0]  pal_lo [0:1023];
  logic [7:0]  pal_hi [0:1023];
  logic [15:0] pen0;                    // entry 0, the backdrop pen of direct polygons
  // the picture's copy, made at the start (cp_i counts the entries; the read of the live copy
  // is written a clock later)
  logic [15:0] snap [0:1023];
  logic [15:0] snap_pen0, live_q;
  logic [10:0] cp_i;
  logic        cp_on, cp_wv;
  logic [9:0]  cp_wa;
  always_ff @(posedge clk) begin
    if (pal_we && pal_be[0] && pal_idx[12:10] == 3'b100) pal_lo[pal_idx[9:0]] <= pal_wd[7:0];
    if (pal_we && pal_be[1] && pal_idx[12:10] == 3'b100) pal_hi[pal_idx[9:0]] <= pal_wd[15:8];
    if (pal_we && pal_be[0] && pal_idx == 13'd0) pen0[7:0]  <= pal_wd[7:0];
    if (pal_we && pal_be[1] && pal_idx == 13'd0) pen0[15:8] <= pal_wd[15:8];
    live_q <= {pal_hi[cp_i[9:0]], pal_lo[cp_i[9:0]]};
    if (cp_wv) snap[cp_wa] <= live_q;
  end
  always_ff @(posedge clk) begin
    w_start <= 1'b0;
    cp_wv   <= cp_on && !cp_i[10];
    cp_wa   <= cp_i[9:0];
    if (rst) cp_on <= 1'b0;
    else if (start) begin cp_on <= 1'b1; cp_i <= '0; snap_pen0 <= pen0; end
    else if (cp_on) begin
      if (cp_i == 11'd1025) begin cp_on <= 1'b0; w_start <= 1'b1; end
      cp_i <= cp_i + 11'd1;
    end
  end
  // the engines read the picture's copy
  logic [10:0] pal_ra;
  wire  [15:0] pal_q;
  logic        pal_r0;
  logic [15:0] pal_m;
  always_ff @(posedge clk) begin
    pal_m  <= snap[pal_ra[9:0]];
    pal_r0 <= pal_ra[10];
  end
  assign pal_q = pal_r0 ? snap_pen0 : pal_m;

  // ------------------------------------------------------------------ the colour unit's signals
  logic [1:0]  cu_w1_we, cu_w6_we, cu_w6_ok, cu_rdy, cu_done;
  logic [1:0][31:0] cu_w1, cu_w6;
  logic        cu_busy, cu_p_req, cu_p_ack, cu_valid, cu_ready, cu_rvalid;
  logic [10:0] cu_p_idx;
  logic [23:0] cu_addr;

  // ------------------------------------------------------------------ engines and job RAMs
  logic [1:0][31:0] ja_q;
  logic             j_e_q;
  always_ff @(posedge clk) j_e_q <= j_e;
  assign j_rd = ja_q[j_e_q];

  logic [1:0]       bus_req, bus_we, bus_ack, halted, busy_l, pal_want, pal_ack, p_idle;

  // the microprogram, one ROM read by both engines (tools/geo_ucode.py, geo_um.mem)
  logic [79:0]       urom [0:2047];
`ifdef ALTERA_RESERVED_QIS
  initial $readmemh("geo_um.mem", urom);
`endif
  logic [1:0][10:0]  u_addr;
  logic [1:0]        u_en;
  logic [1:0][79:0]  u_word;
  always_ff @(posedge clk) if (u_en[0]) u_word[0] <= urom[u_addr[0]];
  always_ff @(posedge clk) if (u_en[1]) u_word[1] <= urom[u_addr[1]];
  logic [1:0][23:0] bus_addr;
  logic [1:0][31:0] bus_wdata, bus_rdata, jb_q;
  logic             pal_busy;
  logic [1:0]       pal_who;            // 0, 1 an engine, 2 the colour unit

  // ------------------------------------------------------------------ one divider and one root for both engines
  // (2026-11-24) An engine divides in 0.6 % of its words and a divide takes 28 clocks: the two seldom want it
  // together, and an engine waits for its quotient by its own flag whatever the time. A request stays until
  // the unit is free; when both wait, the engine that was not served last goes first.
  logic [1:0]  xd_go, xd_sq, xd_v, xd_pend;
  logic [31:0] xd_a [0:1], xd_b [0:1];
  logic        xd_busy, xd_own, xd_last, xd_start;
  wire         xd_pick = xd_pend[0] && xd_pend[1] ? !xd_last : xd_pend[1];
  wire         xd_fv, xd_sv;
  wire [31:0]  xd_fq, xd_sq_q;
  wire [31:0]  xd_q = xd_sv ? xd_sq_q : xd_fq;
  fp_div u_div (.clk, .rst_n(!rst), .in_valid(xd_start && !xd_sq[xd_own]), .a(xd_a[xd_own]), .b(xd_b[xd_own]),
                .busy(), .out_valid(xd_fv), .result(xd_fq), .overflow(), .underflow(), .div_by_zero(), .invalid());
  fpe_sqrt u_sqrt (.clk, .rst_n(!rst), .in_valid(xd_start && xd_sq[xd_own]), .a(xd_b[xd_own]), .busy(),
                   .out_valid(xd_sv), .result(xd_sq_q));
  assign xd_v = {(xd_fv || xd_sv) && xd_own, (xd_fv || xd_sv) && !xd_own};
  always_ff @(posedge clk) begin
    xd_start <= 1'b0;
    if (rst) begin xd_pend <= 2'b00; xd_busy <= 1'b0; xd_last <= 1'b0; end
    else begin
      if (xd_go[0]) xd_pend[0] <= 1'b1;
      if (xd_go[1]) xd_pend[1] <= 1'b1;
      if (!xd_busy && xd_pend != 2'b00) begin
        xd_busy <= 1'b1; xd_own <= xd_pick; xd_last <= xd_pick; xd_start <= 1'b1; xd_pend[xd_pick] <= 1'b0;
      end
      if (xd_fv || xd_sv) xd_busy <= 1'b0;
    end
  end

  // ------------------------------------------------------------------ one adder for both engines
  // (2026-11-25) An engine adds in an eighth of its words, and the adder takes a new pair every clock: the two
  // want it in the same clock about once in seventy. Then engine 0's goes first and engine 1's waits one
  // clock in its operand registers, the engine with it. Each engine takes the result by its own tags.
  logic [1:0]  xa_v, xa_sub;
  logic [31:0] xa_a [0:1], xa_b [0:1];
  wire         xa_s = !xa_v[0];
  wire [31:0]  xa_q;
  fpe_add u_add (.clk, .rst_n(!rst), .in_valid(xa_v[0] || xa_v[1]), .a(xa_a[xa_s]), .b(xa_b[xa_s]), .sub(xa_sub[xa_s]),
                 .out_valid(), .result(xa_q), .overflow(), .underflow(), .invalid());
  wire [1:0]   xa_hold = {xa_v[0] && xa_v[1], 1'b0};

  genvar g;
  generate for (g = 0; g < 2; g++) begin : eng
    fpe #(.INIT_GEO(1'b1), .EXT_UCODE(1'b1), .EXT_DIV(1'b1), .EXT_ADD(1'b1)) engine (
      .xa_v(xa_v[g]), .xa_sub(xa_sub[g]), .xa_a(xa_a[g]), .xa_b(xa_b[g]), .xa_hold(xa_hold[g]), .xa_q(xa_q),
      .xd_go(xd_go[g]), .xd_sq(xd_sq[g]), .xd_a(xd_a[g]), .xd_b(xd_b[g]), .xd_v(xd_v[g]), .xd_q(xd_q),
      .clk, .rst, .bus_req(bus_req[g]), .bus_we(bus_we[g]), .bus_addr(bus_addr[g]),
      .bus_wdata(bus_wdata[g]), .bus_ack(bus_ack[g]), .bus_rdata(bus_rdata[g]),
      .ld_we(1'b0), .ld_sel(1'b0), .ld_addr('0), .ld_lane(2'd0), .ld_data(20'd0), .halted(halted[g]),
      .u_addr(u_addr[g]), .u_en(u_en[g]), .u_word(u_word[g])
    );

    wire is_job = bus_addr[g][23:12] == JOB_W[23:12];
    wire is_pal = bus_addr[g][23:11] == PAL_W[23:11];
    // a record's w1 and w6 go to the colour unit (g3d_colour), which has them for the engine's port a little
    // later: w1 with the colour, w6 with the colour word it reads at the colour address the engine gave
    wire is_rec = bus_we[g] && bus_addr[g][23:17] == REC0_W[23:17];
    wire is_w1  = is_rec && bus_addr[g][2:0] == 3'd1;
    wire is_w6  = is_rec && bus_addr[g][2:0] == 3'd6;

    // the job RAM: port A the walker's, port B the engine's (answered in the next clock).
    // While reset (also the chain's restart, which may leave a job half done in a slot), port
    // A writes the command words of both slots with 0, so that the engine, starting again at
    // slot 0, finds no job the walker has not given it.
    g3d_tdpram #(.AW(6), .DW(32)) jram (
      .clk,
      .a_we(rst || (j_we && j_e == g[0])), .a_addr(rst ? {rst_slot, 5'd0} : j_adr),
      .a_wdata(rst ? 32'd0 : j_wd), .a_rdata(ja_q[g]),
      .b_we(bus_req[g] && is_job && !busy_l[g] && bus_we[g]), .b_addr(bus_addr[g][5:0]),
      .b_wdata(bus_wdata[g]), .b_rdata(jb_q[g])
    );

    always_ff @(posedge clk) begin
      if (rst) begin
        busy_l[g] <= 1'b0; pal_want[g] <= 1'b0;
      end else begin
        busy_l[g] <= bus_req[g] && is_job && !busy_l[g] && !bus_ack[g];
        if (bus_req[g] && is_pal && !pal_want[g] && !bus_ack[g]) pal_want[g] <= 1'b1;
        if (bus_ack[g]) pal_want[g] <= 1'b0;
      end
    end
    assign e_done[g] = bus_req[g] && is_job && bus_we[g] && !busy_l[g] &&
                       bus_addr[g][4:0] == 5'd0 && bus_wdata[g] == 32'd0;

    // out: everything that is not on chip, through the queue and the ROM stream
    logic        x_ack;
    logic [31:0] x_rdata;
    g3d_eport #(.ROM_LO(ROM_W), .ROM_HI(ROM_W + 24'h400000)) port (
      .clk, .rst, .req(bus_req[g] && !is_job && !is_pal && !is_w1 && !is_w6),
      .we(bus_we[g]), .addr(bus_addr[g]),
      .wdata(bus_wdata[g]), .ack(x_ack), .rdata(x_rdata), .idle(p_idle[g]),
      .c_rdy(cu_rdy[g]), .c_w1(cu_w1[g]), .c_w6(cu_w6[g]), .c_done(cu_done[g]),
      .m_valid(e_valid[g]), .m_ready(e_ready[g]), .m_write(e_write[g]), .m_line(e_line[g]),
      .m_addr(e_addr[g]), .m_ldata(e_ldata[g]), .m_ltake(e_ltake[g]), .m_rvalid(e_rvalid[g]), .m_rdata(e_rdata[g])
    );
    // w1 and w6 are answered here, a clock after their request, and handed to the colour unit then
    // (w6 only while the unit has room for the record)
    logic w1_l, w6_l;
    always_ff @(posedge clk) w1_l <= !rst && bus_req[g] && is_w1 && !w1_l && !bus_ack[g];
    always_ff @(posedge clk) w6_l <= !rst && bus_req[g] && is_w6 && !w6_l && !bus_ack[g] && cu_w6_ok[g];
    assign cu_w1_we[g] = w1_l;
    assign cu_w6_we[g] = w6_l;
    assign bus_ack[g]   = busy_l[g] || w1_l || w6_l || pal_ack[g] || x_ack;
    assign bus_rdata[g] = busy_l[g] ? jb_q[g] : pal_ack[g] ? {16'd0, pal_q} : x_rdata;
  end endgenerate

  // the palette copy answers one engine at a time: the read is in the RAM one clock, answered
  // in the next
  always_ff @(posedge clk) begin
    pal_ack <= 2'b00; cu_p_ack <= 1'b0;
    if (rst) pal_busy <= 1'b0;
    else if (pal_busy) begin
      pal_busy <= 1'b0;
      if (pal_who[1]) cu_p_ack <= 1'b1; else pal_ack[pal_who[0]] <= 1'b1;
    end
    else if (pal_want[0] && !pal_ack[0]) begin pal_busy <= 1'b1; pal_who <= 2'd0; pal_ra <= bus_addr[0][10:0]; end
    else if (pal_want[1] && !pal_ack[1]) begin pal_busy <= 1'b1; pal_who <= 2'd1; pal_ra <= bus_addr[1][10:0]; end
    else if (cu_p_req && !cu_p_ack)    begin pal_busy <= 1'b1; pal_who <= 2'd2; pal_ra <= cu_p_idx; end
  end

  // ------------------------------------------------------------------ the colour unit
  g3d_colour #(.TGP_W(TGP_W)) colour (
    .clk, .rst, .odd, .w1_we(cu_w1_we), .w6_we(cu_w6_we), .w6_ok(cu_w6_ok),
    .r_rdy(cu_rdy), .r_w1(cu_w1), .r_w6(cu_w6), .r_done(cu_done),
    .e_data(bus_wdata), .busy(cu_busy), .p_req(cu_p_req), .p_idx(cu_p_idx), .p_ack(cu_p_ack), .p_q(pal_q),
    .flush(wk_valid && wk_write),
    .m_valid(cu_valid), .m_ready(cu_ready), .m_addr(cu_addr),
    .m_rvalid(cu_rvalid), .m_rdata
  );
  // the walker's memory port, shared: the walker first; read words to whose job it is
  logic cu_own;
  wire  cu_sel = !wk_valid && cu_valid;
  assign m_valid   = wk_valid || cu_valid;
  assign m_write   = !cu_sel && wk_write;
  assign m_line    = wk_valid && wk_line;
  assign m_addr    = cu_sel ? cu_addr  : wk_addr;
  assign m_p1      = cu_sel;
  assign m_wadr    = wk_addr;
  assign m_wdata   = wk_wdata;
  assign m_mask    = cu_sel ? 4'hF     : wk_mask;
  assign wk_ready  = m_ready && !cu_sel;
  assign cu_ready  = m_ready && cu_sel;
  always_ff @(posedge clk) if (rst) cu_own <= 1'b0; else if (m_valid && m_ready) cu_own <= cu_sel;
  assign wk_rvalid = m_rvalid && !cu_own;
  assign cu_rvalid = m_rvalid && cu_own;

  // the stage is done when the walker is, the last records are written and coloured
  // (w_start: the clock before the walker shows busy)
  assign busy = cp_on || w_start || w_busy || p_idle != 2'b11 || cu_busy;

endmodule
