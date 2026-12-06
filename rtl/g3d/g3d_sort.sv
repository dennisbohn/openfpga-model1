// SPDX-License-Identifier: GPL-3.0-or-later
//
// g3d_sort: stage B of the 3D layer (docs/stage4.md). For every group of the group table, a
// stable sort of its quad records, larger key first, equal keys in list order; the result
// is the order stream that the edge walker (g3d_edge) reads. It is sort_group of
// tools/hw3d_model.py: least-significant-digit counting passes of 8 bits on the transformed
// key (transformed_key there), a pass whose digit is the same in every key skipped.
//
// Per group:
//   H   the records are read in list order, segment by segment (w0 the key, w1 for the
//       `inherit` flag: such a record takes the running key); the four histograms of the
//       transformed key's bytes are counted on chip, and the transformed keys are written in
//       list order to work area 1 (the key list). The running key is 0.0 at the start of
//       each layer pass (the first group, and the first group with above = 1); a segment
//       with last_valid sets it to last_key at its end.
//   C   which digits differ between the keys: digit k is constant when the bin of the last
//       key holds all n records.
//   P   for each digit that is not constant, in rising order: the histogram becomes start
//       positions (256 clocks), then every entry is read (in lines) and written to its
//       position. The first pass reads the key list and takes the record numbers from a
//       second walk over the segment table; the others read what the pass before wrote, in
//       the other work area. The last pass writes the order stream. If every digit is
//       constant, one pass on digit 0 keeps list order.
// The entries carry only the key digits still to be sorted on and a 14-bit record number,
// so they shrink as the passes go: two words {key, record} while three passes are to come,
// else one word {next digit [31:24], the digit after [23:16], record [13:0]}.
//
// The order stream: per group in table order a word with the group's record count, then the
// line addresses (byte address / 32) of its records in drawing order.
//
// Limits: all records lie in one 512 KB window (REC_BASE, both engines' areas); a group has at
// most 8,192 records (two-word entries in a 64 KB work area) and the order stream at most
// 32,768 words (a 128 KB area).
//
// Tables (written by stage A), plain RAM read ports with one clock of latency; the data must
// follow the address on every clock:
//   group entry, 86 bits:   above [85], first segment [84:75], segment count [74:64],
//                           scissor x left [63:48], x right [47:32], y top [31:16], y bottom [15:0]
//   segment entry, 68 bits: line address of its first record [67:47], record count [46:33],
//                           last_valid [32], last_key [31:0]
// Quad record (8 words, line aligned): w0 key (float bits), w1 {above [31], inherit [30], ...}.
// Memory jobs are assumed to be executed in the order they are taken (a read sees every
// write taken before it).
module g3d_sort #(
    parameter logic [25:0] REC_BASE   = 26'h3000000,   // 512 KB aligned
    parameter logic [25:0] WORK0_BASE = 26'h3080000,   // 64 KB aligned
    parameter logic [25:0] WORK1_BASE = 26'h3090000,   // 64 KB aligned
    parameter logic [25:0] ORDER_BASE = 26'h3140000    // 128 KB aligned
) (
    input  logic        clk,
    input  logic        rst,
    input  logic        start,          // pulse: sort the groups 0 .. n_groups-1
    input  logic [6:0]  n_groups,
    output logic        busy,
    output logic        done,           // pulse: the order stream is complete in memory

    output logic [5:0]  gt_addr,
    input  logic [85:0] gt_data,
    output logic [9:0]  st_addr,
    input  logic [67:0] st_data,

    output logic        m_valid,
    input  logic        m_ready,
    output logic        m_write,
    output logic        m_line,
    output logic [25:2] m_addr,
    output logic [31:0] m_wdata,
    input  logic        m_rvalid,
    input  logic [31:0] m_rdata
);
  // ------------------------------------------------------------------ table fields
  wire        g_above = gt_data[85];
  wire [9:0]  g_fseg  = gt_data[84:75];
  wire [10:0] g_nseg  = gt_data[74:64];
  wire [20:0] s_line  = st_data[67:47];
  wire [13:0] s_cnt   = st_data[46:33];
  wire        s_lv    = st_data[32];
  wire [31:0] s_lk    = st_data[31:0];

  typedef enum logic [4:0] {
    S_IDLE, S_GRP, S_GRP1, S_CLR, S_SEG, S_SEG1, S_HW0, S_HW1, S_HRD, S_HWR, S_HKW, S_SEGEND,
    S_CONST, S_CONST1, S_COUNT, S_PASS, S_SCAN, S_PSTART, S_ENT0, S_ENT1, S_ERD, S_EPOS,
    S_EW0, S_EW1, S_FLUSH, S_DONE
  } state_t;
  state_t st;

  logic [6:0]  g;              // group
  logic        prev_above;
  logic [31:0] rk;             // running key
  logic [14:0] n;              // records of the group (in H: records so far)
  logic [14:0] op;             // order stream: position of the group's count word
  logic [10:0] si;             // segment of the group
  logic [13:0] ri;             // record of the segment
  logic        hist;           // the H pass (else the first sort pass's walk over the segments)
  logic [3:0]  nc, todo;       // digits that differ; those still to be sorted on
  logic [1:0]  k;              // digit of the current pass
  logic [14:0] ecnt;           // entries done in a pass
  logic [31:0] w0;             // the entry's first word (in H: the resolved key)
  logic [13:0] w1;             // the entry's record number (two-word entries)
  logic [14:0] pos, sum;
  logic [8:0]  b;              // histogram bin (clearing, prefix sums)

  assign gt_addr = g[5:0];
  assign st_addr = g_fseg + si[9:0];
  assign busy = (st != S_IDLE);

  // ------------------------------------------------------------------ the key
  // transformed_key: -0 counts as +0; positive floats inverted, negatives kept
  function automatic logic [31:0] tkey(input logic [31:0] kb);
    return (kb[31] && kb[30:0] != 0) ? kb : {1'b0, ~kb[30:0]};
  endfunction

  // what the current pass reads and writes (j = passes before it, r = passes after it)
  logic [2:0] np, j, r;
  always_comb begin
    np = 3'(nc[0]) + 3'(nc[1]) + 3'(nc[2]) + 3'(nc[3]);
    r  = 3'(todo[0]) + 3'(todo[1]) + 3'(todo[2]) + 3'(todo[3]);
    j  = np - r - 3'd1;
  end
  wire src_keys = (j == 3'd0);                     // the key list; record from the segments
  wire src_2w   = (j == 3'd1) && (np == 3'd4);
  wire src_1w   = !src_keys && !src_2w;
  wire dst_ord  = (r == 3'd0);
  wire dst_2w   = (r == 3'd3);

  // the next one or two digits to sort on after k (todo no longer holds k)
  logic [1:0] nk1, nk2;
  always_comb begin
    nk1 = todo[0] ? 2'd0 : todo[1] ? 2'd1 : todo[2] ? 2'd2 : 2'd3;
    nk2 = (todo[1] && nk1 < 2'd1) ? 2'd1 : (todo[2] && nk1 < 2'd2) ? 2'd2 : 2'd3;
  end
  wire has2 = (r >= 3'd2);

  function automatic logic [7:0] byte_of(input logic [31:0] v, input logic [1:0] i);
    return v[8*i +: 8];
  endfunction
  wire [31:0] tk    = hist ? tkey(w0) : w0;        // key list and two-word entries hold it so
  wire [7:0]  digit = src_1w ? w0[31:24] : byte_of(tk, k);
  wire [13:0] id    = src_keys ? s_line[13:0] + ri : src_2w ? w1 : w0[13:0];

  // ------------------------------------------------------------------ histograms
  // ram01 holds digits 0 (addresses 0-255) and 1 (256-511), ram23 digits 2 and 3. In the H
  // pass each port serves one digit; in a sort pass port A reads and port B writes digit k.
  logic        a01_we, b01_we, a23_we, b23_we;
  logic [8:0]  a01_ad, b01_ad, a23_ad, b23_ad;
  logic [14:0] a01_wd, b01_wd, a23_wd, b23_wd, a01_q, b01_q, a23_q, b23_q;
  g3d_tdpram #(.AW(9), .DW(15)) ram01 (.clk,
      .a_we(a01_we), .a_addr(a01_ad), .a_wdata(a01_wd), .a_rdata(a01_q),
      .b_we(b01_we), .b_addr(b01_ad), .b_wdata(b01_wd), .b_rdata(b01_q));
  g3d_tdpram #(.AW(9), .DW(15)) ram23 (.clk,
      .a_we(a23_we), .a_addr(a23_ad), .a_wdata(a23_wd), .a_rdata(a23_q),
      .b_we(b23_we), .b_addr(b23_ad), .b_wdata(b23_wd), .b_rdata(b23_q));

  wire [14:0] qk = k[1] ? a23_q : a01_q;           // port A of digit k's RAM
  wire [7:0]  rd_bin = (st == S_SCAN) ? b[7:0] : digit;
  wire [7:0]  wr_bin = (st == S_SCAN) ? 8'(b - 9'd1) : digit;
  wire [14:0] wr_val = (st == S_SCAN) ? sum : qk + 1'd1;

  always_comb begin
    a01_we = 1'b0; b01_we = 1'b0; a23_we = 1'b0; b23_we = 1'b0;
    a01_ad = {1'b0, tk[7:0]};   b01_ad = {1'b1, tk[15:8]};
    a23_ad = {1'b0, tk[23:16]}; b23_ad = {1'b1, tk[31:24]};
    a01_wd = a01_q + 1'd1; b01_wd = b01_q + 1'd1; a23_wd = a23_q + 1'd1; b23_wd = b23_q + 1'd1;
    case (st)
      S_CLR: begin
        a01_we = 1'b1; b01_we = 1'b1; a23_we = 1'b1; b23_we = 1'b1;
        a01_ad = {1'b0, b[7:0]}; b01_ad = {1'b1, b[7:0]};
        a23_ad = {1'b0, b[7:0]}; b23_ad = {1'b1, b[7:0]};
        a01_wd = '0; b01_wd = '0; a23_wd = '0; b23_wd = '0;
      end
      S_HWR: begin
        a01_we = 1'b1; b01_we = 1'b1; a23_we = 1'b1; b23_we = 1'b1;
      end
      S_SCAN, S_ERD, S_EPOS: begin
        a01_ad = {k[0], rd_bin}; a23_ad = {k[0], rd_bin};
        b01_ad = {k[0], wr_bin}; b23_ad = {k[0], wr_bin};
        b01_wd = wr_val;         b23_wd = wr_val;
        if ((st == S_SCAN && b != 9'd0) || st == S_EPOS) begin
          b01_we = !k[1];
          b23_we = k[1];
        end
      end
      default: ;
    endcase
  end

  // ------------------------------------------------------------------ reads
  // Record mode: two single reads a record (w0, w1) for the records of the current segment.
  // Line mode: the lines of a work area. The queue takes the words in order.
  logic        rd_lines, rd_sub;
  logic [13:0] rd_n;
  logic [20:0] rd_la;
  logic        q_pop;
  logic [31:0] q_head;
  logic [4:0]  q_cnt, q_room;
  logic        wr_want;
  wire         rd_want = (rd_n != 0) && (q_room >= (rd_lines ? 5'd8 : 5'd1)) && !wr_want;
  wire         rd_take = rd_want && m_ready;

  g3d_rdq #(.DW(32), .AW(4)) rq (.clk, .rst, .push(m_rvalid), .din(m_rdata), .pop(q_pop),
      .dout(q_head), .count(q_cnt), .reserve(rd_take), .res_n(rd_lines ? 5'd8 : 5'd1), .room(q_room));

  // ------------------------------------------------------------------ writes
  logic [14:0] ord_off;
  logic [23:0] wr_addr;
  logic [31:0] wr_data;
  wire  [31:0] out1 = src_1w ? {w0[23:16], 8'h00, w0[15:0]}
                             : {byte_of(tk, nk1), has2 ? byte_of(tk, nk2) : 8'h00, 2'b00, id};
  wire  [25:0] work_dst = j[0] ? WORK1_BASE : WORK0_BASE;
  wire  [25:0] work_src = j[0] ? WORK0_BASE : WORK1_BASE;   // pass 0 reads the key list (area 1)
  always_comb begin
    ord_off = (st == S_COUNT) ? op : op + 15'd1 + pos;
    if (st == S_HKW) begin
      wr_addr = {WORK1_BASE[25:16], n[13:0]};
      wr_data = tk;
    end else if (st == S_COUNT) begin
      wr_addr = {ORDER_BASE[25:17], ord_off};
      wr_data = 32'(n);
    end else if (dst_ord) begin
      wr_addr = {ORDER_BASE[25:17], ord_off};
      wr_data = {11'd0, REC_BASE[25:19], id};
    end else if (dst_2w) begin
      wr_addr = {work_dst[25:16], pos[12:0], st == S_EW1};
      wr_data = (st == S_EW1) ? 32'(id) : tk;
    end else begin
      wr_addr = {work_dst[25:16], pos[13:0]};
      wr_data = out1;
    end
  end
  assign wr_want = (st == S_HKW) || (st == S_COUNT) || (st == S_EW0) || (st == S_EW1);
  wire wr_take = wr_want && m_ready;

  assign m_valid = wr_want || rd_want;
  assign m_write = wr_want;
  assign m_line  = !wr_want && rd_lines;
  assign m_addr  = wr_want ? wr_addr : rd_lines ? {rd_la, 3'b000} : {rd_la, 2'b00, rd_sub};
  assign m_wdata = wr_data;

  // ------------------------------------------------------------------ sequencing
  wire last_rec = (ri + 1'd1 == s_cnt);
  wire [15:0] src_words = src_2w ? {n, 1'b0} : {1'b0, n};

  always_comb begin
    case (st)
      S_HW0, S_HW1, S_ENT1, S_FLUSH: q_pop = (q_cnt != 0);
      S_ENT0:                        q_pop = (q_cnt != 0) && !(src_keys && ri == s_cnt);
      default:                       q_pop = 1'b0;
    endcase
  end

  always_ff @(posedge clk) begin
    done <= 1'b0;
    if (rd_take) begin
      if (rd_lines || rd_sub) begin
        rd_la <= rd_la + 1'd1;
        rd_n  <= rd_n - 1'd1;
      end
      rd_sub <= !rd_lines && !rd_sub;
    end
    if (rst) begin
      st <= S_IDLE;
      rd_n <= '0;
    end else case (st)
      S_IDLE:
        if (start) begin
          g <= '0;
          op <= '0;
          st <= S_GRP;
        end
      S_GRP:                                     // gt_addr = g is being read
        if (g == n_groups) st <= S_DONE;
        else st <= S_GRP1;
      S_GRP1: begin                              // the group's entry is here
        if (g == 0 || (g_above && !prev_above)) rk <= '0;
        prev_above <= g_above;
        n <= '0;
        b <= '0;
        st <= S_CLR;
      end
      S_CLR: begin                               // histograms to zero
        b <= b + 1'd1;
        if (b == 9'd255) begin
          si <= '0;
          hist <= 1'b1;
          st <= S_SEG;
        end
      end
      // ---- walks over the group's segments: the H pass, and the record numbers of pass 0
      S_SEG:                                     // st_addr = fseg + si is being read
        if (si == g_nseg) st <= hist ? S_CONST : S_FLUSH;
        else st <= S_SEG1;
      S_SEG1: begin
        ri <= '0;
        if (hist) begin
          rd_lines <= 1'b0;
          rd_sub <= 1'b0;
          rd_la <= s_line;
          rd_n <= s_cnt;
          st <= (s_cnt == 0) ? S_SEGEND : S_HW0;
        end else st <= S_ENT0;
      end
      S_HW0:
        if (q_cnt != 0) begin
          w0 <= q_head;
          st <= S_HW1;
        end
      S_HW1:
        if (q_cnt != 0) begin
          if (q_head[30]) w0 <= rk;
          st <= S_HRD;
        end
      S_HRD: st <= S_HWR;                        // the four counts are read
      S_HWR: st <= S_HKW;                        // ... and written back incremented
      S_HKW:                                     // the transformed key into the key list
        if (wr_take) begin
          n <= n + 1'd1;
          ri <= ri + 1'd1;
          st <= last_rec ? S_SEGEND : S_HW0;
        end
      S_SEGEND: begin
        if (s_lv && hist) rk <= s_lk;
        si <= si + 1'd1;
        st <= S_SEG;
      end
      // ---- which digits differ
      S_CONST: st <= S_CONST1;                   // the last key's four bins are read
      S_CONST1: begin
        nc <= {b23_q != n, a23_q != n, b01_q != n, a01_q != n};
        todo <= {b23_q != n, a23_q != n, b01_q != n, a01_q != n};
        if ({b23_q, a23_q, b01_q, a01_q} == {4{n}}) begin
          nc <= 4'b0001;                         // all keys equal: one pass keeps list order
          todo <= 4'b0001;
        end
        st <= S_COUNT;
      end
      S_COUNT:
        if (wr_take) begin
          if (n == 0) begin
            op <= op + 1'd1;
            g <= g + 1'd1;
            st <= S_GRP;
          end else st <= S_PASS;
        end
      // ---- the sort passes
      S_PASS:
        if (todo == 0) begin
          op <= op + 15'd1 + n;
          g <= g + 1'd1;
          st <= S_GRP;
        end else begin
          k <= todo[0] ? 2'd0 : todo[1] ? 2'd1 : todo[2] ? 2'd2 : 2'd3;
          todo <= todo & (todo - 1'd1);         // the lowest digit left is this pass's
          hist <= 1'b0;
          b <= '0;
          sum <= '0;
          st <= S_SCAN;
        end
      S_SCAN: begin                              // counts -> start positions
        b <= b + 1'd1;
        if (b != 0) sum <= sum + qk;
        if (b == 9'd256) st <= S_PSTART;
      end
      S_PSTART: begin
        ecnt <= '0;
        rd_lines <= 1'b1;
        rd_la <= {work_src[25:16], 11'd0};
        rd_n <= 14'((src_words + 16'd7) >> 3);
        si <= '0;
        st <= src_keys ? S_SEG : S_ENT0;
      end
      S_ENT0:
        if (src_keys && ri == s_cnt) begin       // the segment is used up: the next one
          si <= si + 1'd1;
          st <= S_SEG;
        end else if (q_cnt != 0) begin
          w0 <= q_head;
          st <= src_2w ? S_ENT1 : S_ERD;
        end
      S_ENT1:
        if (q_cnt != 0) begin
          w1 <= q_head[13:0];
          st <= S_ERD;
        end
      S_ERD: st <= S_EPOS;                       // start[digit] is read
      S_EPOS: begin                              // ... taken and incremented
        pos <= qk;
        st <= S_EW0;
      end
      S_EW0, S_EW1:
        if (wr_take) begin
          if (dst_2w && st == S_EW0) st <= S_EW1;
          else begin
            ri <= ri + 1'd1;
            ecnt <= ecnt + 1'd1;
            st <= (ecnt + 1'd1 == n) ? S_FLUSH : S_ENT0;
          end
        end
      S_FLUSH:                                   // the rest of the last line
        if (rd_n == 0 && q_room == 5'd16) st <= S_PASS;
      S_DONE: begin
        done <= 1'b1;
        st <= S_IDLE;
      end
      default: st <= S_IDLE;
    endcase
  end
endmodule
