// SPDX-License-Identifier: GPL-3.0-or-later
//
// g3d_eport: a geometry engine's way to the memory, so that it waits less (stage A of
// docs/stage4.md). The engine (rtl/fpe/fpe.sv) stops on every access until it is answered;
// two kinds of access need not stop it:
//   * writes: the engine writes only quad records, eight words one after the other, which
//     nothing reads before the stage is over. They are kept here (rb) and answered at once; the
//     record goes to the memory as ONE line of 8 words, with its w1 and w6 from the colour unit
//     (g3d_colour, which gets the engine's w1 and w6 in g3d_geo and has the colour a little
//     later: c_rdy, c_w1, c_w6; c_done tells it that the record is written). Until 2026-12-01
//     the engine's six words went out one job each from a queue of eight, and the colour unit
//     wrote its two: eight jobs a record on the memory the sort and edge walk need as well -
//     74 clocks of it instead of 21, and 32,000 jobs a picture more in Star Wars' jump to light
//     speed. The next record's first word waits while a record is not written yet;
//   * polygon ROM reads: an object's points and records are read word after word, so the
//     words after the one asked for are fetched ahead, a line of 8 words at a time, into a
//     ring; a read of the next word is answered from it. A read of any other ROM word starts
//     the stream again there.
// Other reads (colour RAM, colour table, light parameters, polygon RAM, display lists) go
// out when asked, before anything else. Reads may pass a record that waits: no read address of
// the engine is ever one it writes.
//
// The engine's side: a request stays until its acknowledge, which lasts one clock and brings
// the data of a read. The memory side has the shape of docs/stage4.md (one job at a time
// here): m_valid/m_ready, m_write, m_line (8 words of the aligned line; a write is always a
// line, its words m_ldata as the memory takes them: m_ltake), word address, m_rvalid/m_rdata
// in order.
module g3d_eport #(
    parameter logic [23:0] ROM_LO = 24'h700000,    // the polygon ROM, word addresses
    parameter logic [23:0] ROM_HI = 24'hB00000,
    parameter int          SDEPTH = 16             // words fetched ahead
) (
    input  logic        clk,
    input  logic        rst,

    input  logic        req,
    input  logic        we,
    input  logic [23:0] addr,
    input  logic [31:0] wdata,
    output logic        ack,
    output logic [31:0] rdata,
    output logic        idle,       // no record here, none being written

    // the record's colour words (g3d_colour)
    input  logic        c_rdy,
    input  logic [31:0] c_w1,
    input  logic [31:0] c_w6,
    output logic        c_done,     // a pulse: the record is written

    output logic        m_valid,
    input  logic        m_ready,
    output logic        m_write,
    output logic        m_line,
    output logic [23:0] m_addr,
    output logic [31:0] m_ldata,
    input  logic        m_ltake,
    input  logic        m_rvalid,
    input  logic [31:0] m_rdata
);

  localparam int SB = $clog2(SDEPTH);

  // ------------------------------------------------------------------ the record
  // (in a block RAM, not an MLAB: the build is short of LABs, and of the block RAMs some are free; the word
  // the memory takes next is read a clock ahead)
  (* ramstyle = "M10K, no_rw_check" *) logic [31:0] rb [8];
  logic [31:0] rb_q;
  logic [20:0] rline;                   // its line
  logic        rpart, rfull;            // its first word is here; all are (it waits to be written)
  logic [3:0]  wi;                      // words of it the memory has taken
  wire         rb_we = !rst && req && !ack && we && !rfull;
  wire  [3:0]  wi_n  = m_ltake ? wi + 4'd1 : wi;
  always @(posedge clk) begin
    if (rb_we) rb[addr[2:0]] <= wdata;
    rb_q <= rb[wi_n[2:0]];
  end
  assign m_ldata = wi[2:0] == 3'd1 ? c_w1 : wi[2:0] == 3'd6 ? c_w6 : rb_q;

  // ------------------------------------------------------------------ the ROM stream
  // (the ring is a block RAM read a clock ahead - at the read position as it is after this clock - and a
  // word put into it is there for the engine a clock later: s_have. Written the plain way Quartus made the
  // same RAM but added a register and a multiplexer a bit for the word of the clock before; 2026-12-01)
  (* ramstyle = "M10K, no_rw_check" *) logic [31:0] sb [0:SDEPTH-1];
  logic [31:0]   sb_q;
  logic          sb_new;                // a word went into the ring in the clock before
  logic [SB-1:0] sr, sw;                // read and write positions in the ring
  logic [SB:0]   sn;                    // words in the ring
  logic          s_on;                  // a stream is running
  logic [23:0]   sh;                    // the next word the engine reads
  logic [23:0]   nf;                    // the next word to put into the ring
  logic [1:0]    sep;                   // the stream's epoch: lines of an old one are dropped

  // ------------------------------------------------------------------ the memory side
  typedef enum logic [1:0] {K_NONE, K_DEMAND, K_FETCH, K_WRITE} kind_t;
  kind_t       mk;                      // the job out (K_NONE: none)
  logic [3:0]  mleft;                   // words a read still brings
  logic [23:0] mla;                     // the address of the next word of a line
  logic [1:0]  mep;

  wire is_rom   = addr >= ROM_LO && addr < ROM_HI;
  wire pending  = req && !ack;
  wire restart  = pending && !we && is_rom && !(s_on && addr == sh);
  wire want_dem = pending && !we && !is_rom;
  // room for a whole line beyond what is in the ring
  wire want_fet = s_on && !restart && sn <= SDEPTH[SB:0] - 5'd8;
  wire want_wr  = rfull && c_rdy;
  wire m_free   = mk == K_NONE && !m_valid;
  wire s_have   = sn != '0 && !(sb_new && sn == (SB+1)'(1));    // the head is there
  wire s_take   = pending && !we && is_rom && !restart && s_have;
  wire [SB-1:0] sr_n = restart ? '0 : s_take ? sr + 1'b1 : sr;
  always_ff @(posedge clk) sb_q <= sb[sr_n];

  assign idle = !rpart && mk != K_WRITE;

  always_ff @(posedge clk) begin
    ack <= 1'b0;
    c_done <= 1'b0;
    sb_new <= 1'b0;
    if (rst) begin
      rpart <= 1'b0; rfull <= 1'b0;
      sr <= '0; sw <= '0; sn <= '0; s_on <= 1'b0; sep <= '0;
      m_valid <= 1'b0; mk <= K_NONE; mleft <= '0;
    end else begin
      logic [SB:0] sn_n;
      sn_n = sn;

      // the engine's request
      if (pending) begin
        if (we) begin
          if (!rfull) begin               // (the word goes into rb: rb_we)
            if (addr[2:0] == 3'd0) begin rline <= addr[23:3]; rpart <= 1'b1; end
            if (addr[2:0] == 3'd7) rfull <= 1'b1;
            ack <= 1'b1;
          end
        end else if (is_rom) begin
          if (!restart) begin
            if (s_have) begin
              rdata <= sb_q; sr <= sr + 1'b1; sn_n = sn_n - 1'b1; sh <= sh + 24'd1;
              ack <= 1'b1;
            end
          end else begin
            // another word: the stream starts again there
            s_on <= 1'b1; sh <= addr; nf <= addr; sr <= '0; sw <= '0; sn_n = '0; sep <= sep + 2'd1;
          end
        end
      end

      // a job is taken
      if (m_valid && m_ready) m_valid <= 1'b0;

      // the record's words go
      if (mk == K_WRITE && m_ltake) begin
        wi <= wi + 4'd1;
        if (wi == 4'd7) begin mk <= K_NONE; rpart <= 1'b0; rfull <= 1'b0; c_done <= 1'b1; end
      end

      // read data: a demand word for the engine, or a line's words for the ring (those
      // before the stream's next word are not wanted; a line of an old stream is dropped)
      if (m_rvalid && mleft != '0) begin
        mleft <= mleft - 4'd1;
        mla   <= mla + 24'd1;
        if (mleft == 4'd1) mk <= K_NONE;
        if (mk == K_DEMAND) begin
          rdata <= m_rdata; ack <= 1'b1;
        end else if (mep == sep && !restart && mla >= nf) begin
          sb[sw] <= m_rdata; sw <= sw + 1'b1; sn_n = sn_n + 1'b1; nf <= mla + 24'd1; sb_new <= 1'b1;
        end
      end

      // the next job: the engine's read first, then fetching ahead, then the record
      if (m_free) begin
        if (want_dem) begin
          m_valid <= 1'b1; m_write <= 1'b0; m_line <= 1'b0; m_addr <= addr;
          mk <= K_DEMAND; mleft <= 4'd1;
        end else if (want_fet) begin
          m_valid <= 1'b1; m_write <= 1'b0; m_line <= 1'b1; m_addr <= {nf[23:3], 3'b000};
          mla <= {nf[23:3], 3'b000};
          mk <= K_FETCH; mleft <= 4'd8; mep <= sep;
        end else if (want_wr) begin
          m_valid <= 1'b1; m_write <= 1'b1; m_line <= 1'b1; m_addr <= {rline, 3'b000};
          mk <= K_WRITE; wi <= 4'd0;
        end
      end

      sn <= sn_n;
    end
  end

`ifndef ALTERA_RESERVED_QIS
  // (a record's words come in order, w1 and w6 not at all: g3d_geo hands them to the colour unit)
  always @(posedge clk) if (!rst && pending && we && !rfull && !(addr[2:0] == 3'd0 ? !rpart : rpart && addr[23:3] == rline)) begin
    $display("g3d_eport: a write of %06x that is not the record's next word", addr); $stop;
  end
`endif

endmodule
