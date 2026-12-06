// SPDX-License-Identifier: GPL-3.0-or-later
//
// The 2D layers alone (m1_video, as rtl/m1/m1_sys.sv instantiates it) on memory dumps of MAME
// (tools/mame/dump_mem.lua: tile RAM 700000, character RAM 780000, palette 900000), without a 3D
// layer: the third picture goes to build/sim/video/frame.ppm, to compare with tools/video_ref.py.
//   +dir=DIR +frame=N   the dumps DIR/mem_N_700000.bin ...
//   +full               the whole tile RAM behind the video (default: only the parts m1_sys keeps
//                       on the chip, with its address mapping)
`timescale 1ns/1ps
module tb_video;
  logic clk = 1'b0, rst = 1'b1;
  always #6.734 clk = ~clk;

  logic [7:0]  tile_b [0:65535];
  logic [7:0]  char_b [0:524287];
  logic [7:0]  pal_b  [0:16383];
  function automatic logic [15:0] tw(input int w); tw = {tile_b[2 * w + 1], tile_b[2 * w]}; endfunction

  logic [2:0] pix_div = '0;
  logic       ce_pix = 1'b0;
  always_ff @(posedge clk) begin
    pix_div <= (pix_div == 3'd4) ? 3'd0 : pix_div + 3'd1;
    ce_pix  <= pix_div == 3'd4 && !rst;
  end

  logic [14:0] tram_addr;
  logic [15:0] tram_data;
  logic        char_req, char_ack = 1'b0;
  logic [17:0] char_addr;
  logic [31:0] char_data;
  logic [11:0] pal_addr;
  logic [15:0] pal_data;
  logic [9:0]  hpos, vpos;
  logic [23:0] rgb;
  logic        hs, vs, hb, vb;
  bit          full;

  m1_video video (
    .clk, .ce_pix, .rst_n(!rst), .tim_rst_n(!rst), .h_short(1'b0),
    .tile_mask(14'h3fff),
    .tram_addr, .tram_data,
    .char_req, .char_addr, .char_data, .char_ack,
    .pal_addr, .pal_data,
    .poly_rgb(24'd0), .poly_hit(1'b0), .poly_above(1'b0),
    .vid_hpos(hpos), .vid_vpos(vpos),
    .vid_r(rgb[23:16]), .vid_g(rgb[15:8]), .vid_b(rgb[7:0]),
    .vid_hs(hs), .vid_vs(vs), .vid_hb(hb), .vid_vb(vb),
    .vblank_irq(), .ls_take(), .ls_line(),
    .dbg_fetches(), .dbg_overruns(), .dbg_layer_px(), .dbg_ctrl(), .dbg_layer_have()
  );
  defparam video.CFG_LATE = 1'b1;
  defparam video.timing.H_TOTAL = 632;
  defparam video.timing.V_TOTAL = 408;
  defparam video.V_LINES = 408;

  // the tile RAM: all of it, or as m1_sys has it on the chip (names 0000-3FFF; the line scroll tables
  // 4000-47FF; 6000-6FFF with 5000-5007 in its last eight words)
  wire tr_scr = tram_addr[14:12] == 3'b101;
  always_ff @(posedge clk) begin
    if (full)                 tram_data <= tw(int'(tram_addr));
    else if (!tram_addr[14])  tram_data <= tw(int'(tram_addr[13:0]));
    else if (tram_addr[14:11] == 4'b1000) tram_data <= tw(32'h4000 + int'(tram_addr[10:0]));
    else if (tr_scr)          tram_data <= tw(32'h5000 + int'(tram_addr[2:0]));
    else                      tram_data <= tw(32'h6000 + int'(tram_addr[11:0]));
    pal_data <= {pal_b[2 * int'(pal_addr) + 1], pal_b[2 * int'(pal_addr)]};
  end
  // the characters: a 32-bit word some clocks after the request
  int cw = 0;
  always_ff @(posedge clk) begin
    char_ack <= 1'b0;
    if (char_req && !char_ack) begin
      cw <= cw + 1;
      if (cw == 5) begin
        int ba;
        ba = 4 * int'(char_addr[17:1]);
        char_data <= {char_b[ba + 3], char_b[ba + 2], char_b[ba + 1], char_b[ba]};
        char_ack <= 1'b1;
        cw <= 0;
      end
    end else cw <= 0;
  end

  localparam int W = 496, H = 384;
  logic [23:0] pic [0:W * H - 1];
  int px = 0, frame = 0;
  logic vb_d = 1'b0;
  always @(posedge clk) if (!rst && ce_pix) begin
    vb_d <= vb;
    if (!hb && !vb && px < W * H) begin pic[px] <= rgb; px <= px + 1; end
    if (vb && !vb_d) begin
      frame <= frame + 1;
      if (frame == 2) begin
        int fd;
        fd = $fopen("build/sim/video/frame.ppm", "wb");
        $fwrite(fd, "P6\n%0d %0d\n255\n", W, H);
        for (int i = 0; i < W * H; i++) $fwrite(fd, "%c%c%c", pic[i][23:16], pic[i][15:8], pic[i][7:0]);
        $fclose(fd);
        $display("picture written (%0d dots)", px);
        $finish;
      end
      px <= 0;
    end
  end

  task automatic load(input string name, input int which);
    int fd, n;
    fd = $fopen(name, "rb");
    if (fd == 0) begin $display("cannot open %s", name); $finish; end
    if (which == 0) n = $fread(tile_b, fd);
    else if (which == 1) n = $fread(char_b, fd);
    else n = $fread(pal_b, fd);
    $fclose(fd);
  endtask

  initial begin
    string dir;
    int n;
    if (!$value$plusargs("dir=%s", dir)) dir = "build/mamerun_swa";
    if (!$value$plusargs("frame=%d", n)) n = 8750;
    full = $test$plusargs("full");
    load($sformatf("%s/mem_%0d_700000.bin", dir, n), 0);
    load($sformatf("%s/mem_%0d_780000.bin", dir, n), 1);
    load($sformatf("%s/mem_%0d_900000.bin", dir, n), 2);
    repeat (40) @(posedge clk);
    rst <= 1'b0;
  end
endmodule
