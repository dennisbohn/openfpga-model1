// tb_eeset: rtl/m1/m1_eeset.sv on an EEPROM image behind a job port with a few clocks of latency (tools/sim_eeset.sh).
//   build/sim/eeset/ee.hex   the image (32 little-endian words) at BASE
//   build/sim/eeset/tab.hex  the table file's words 1..9 (the format word, the fields)
//   build/sim/eeset/def.hex  the default image (+def)
//   build/sim/eeset/val.hex  the core menu's values (8 bytes) and which of them it set (+apply=<mask>)
// Pass 1: the start (values set by the menu are written, the rest read). Prints the image and the values read
// back. Then a snoop: the game writes word +snk=<k> with +snd=<data> (into the image too, as the I/O board
// does); the values are printed again.
//   +stage                   build/sim/eeset/stage.hex is the save the Pocket loaded (at STAGE)
//   +apply2=<mask> +apply3=  a change in the core menu while the game runs (values 8.. and 16.. of val.hex) and
//                            the restart that follows: IMAGE2/VALUES2, IMAGE3/VALUES3
//   +reload                  then another game is loaded (clear; build/sim/eeset/stage2.hex is its save): IMAGER
//   +cut=<n> +cutmask=<m>    a second restart while the pass of +apply2 runs (see the task change)
`timescale 1ns/1ps
module tb_eeset;
  logic clk = 1'b0;
  always #5 clk = !clk;
  logic [31:0] mem [0:2047];
  logic run = 1'b0, mon = 1'b0, tab_we = 1'b0, val_we = 1'b0, snoop_we = 1'b0, clear = 1'b0;
  logic [3:0] tab_k = '0;
  logic [2:0] val_k = '0, rd_k = '0;
  logic [31:0] tab_data = '0, snoop_d = '0;
  logic [7:0] val_data = '0;
  logic [4:0] snoop_k = '0;
  wire  done, job_valid, job_write, has_mon, found_wide, mon_upd, mon_val;
  wire  [7:0] rd_val;
  wire  [25:2] job_addr;
  wire  [31:0] job_wdata;
  logic job_ready = 1'b0, rd_valid = 1'b0;
  logic [31:0] rd_data;
  m1_eeset #(.BASE(24'h501000), .STAGE(24'h501400)) dut (.clk, .run, .done, .clear,
      .tab_we, .tab_k, .tab_data, .val_we, .val_k, .val_data, .rd_k, .rd_val,
      .monitor(mon), .keep(1'b0), .has_monitor(has_mon), .found_wide, .mon_upd, .mon_val,
      .snoop_we, .snoop_k, .snoop_d, .snoop_m(4'b1111),
      .job_valid, .job_ready, .job_write, .job_addr, .job_wdata, .rd_valid, .rd_data);
  int lat = 0;
  logic [10:0] ra;
  always @(posedge clk) begin
    rd_valid <= 1'b0;
    job_ready <= $urandom_range(2) != 0 && lat == 0;
    if (job_valid && job_ready) begin
      if (job_write) mem[job_addr[12:2]] <= job_wdata;
      else begin lat <= 4; ra <= job_addr[12:2]; end
    end
    if (lat > 0) begin
      lat <= lat - 1;
      if (lat == 1) begin rd_valid <= 1'b1; rd_data <= mem[ra]; end
    end
  end
  logic [31:0] tab [0:8];          // the file's words 1..9
  logic [7:0]  val [0:23];
  int upd = 0;
  always @(posedge clk) if (mon_upd) upd <= upd + 1;
  task automatic image(string what);
    $write("%s", what);
    for (int i = 0; i < 32; i++) $write(" %08x", mem[i]);
    $display("");
  endtask
  // the core menu changes fields while the game runs: the values, and the system held in reset 255 clocks.
  // +cut=<n> (+cutmask=<fields>): the Pocket writes SEVERAL entries one after the other ("Reset all to defaults"):
  // the game is restarted a second time while this pass runs - n clocks after the pass wrote a changed word, before
  // its checksum - by the next entry: another field of the game (the fields of cutmask are written then, not at the
  // beginning), or one of the core's own entries, which brings nothing new for this circuit (cutmask 0)
  int cut = -1, cutmask = 0;
  task automatic change(input int mask, input int first);
    for (int k = 0; k < 8; k++) if (mask[k] && !(cut >= 0 && cutmask[k])) begin
      @(posedge clk); val_we <= 1'b1; val_k <= k[2:0]; val_data <= val[first + k]; run <= 1'b0;
    end
    @(posedge clk); val_we <= 1'b0; run <= 1'b0;
    repeat (255) @(posedge clk);
    run <= 1'b1;
    if (cut >= 0) begin
      do @(posedge clk); while (!(dut.st == 4'd8 && job_valid && job_ready));
      repeat (cut) @(posedge clk);
      $display("CUT in state %0d, word %0d, done %0d", dut.st, dut.k, done);
      for (int k = 0; k < 8; k++) if (mask[k] && cutmask[k]) begin
        @(posedge clk); val_we <= 1'b1; val_k <= k[2:0]; val_data <= val[first + k]; run <= 1'b0;
      end
      @(posedge clk); val_we <= 1'b0; run <= 1'b0;
      repeat (255) @(posedge clk);
      run <= 1'b1;
    end
    repeat (2) @(posedge clk);
    wait (done);
    repeat (5) @(posedge clk);
  endtask
  task automatic show(string what);
    $write("%s", what);
    for (int k = 0; k < 8; k++) begin rd_k = k[2:0]; #1; $write(" %02x", rd_val); end
    $display("");
  endtask
  initial begin
    int m, apply, apply2, apply3, snk, snd;
    m = 0; apply = 0; apply2 = 0; apply3 = 0; snk = -1; snd = 0;
    void'($value$plusargs("mon=%d", m));
    void'($value$plusargs("apply=%h", apply));
    void'($value$plusargs("apply2=%h", apply2));
    void'($value$plusargs("apply3=%h", apply3));
    void'($value$plusargs("snk=%d", snk));
    void'($value$plusargs("snd=%h", snd));
    void'($value$plusargs("cut=%d", cut));
    void'($value$plusargs("cutmask=%h", cutmask));
    mon = m[0];
    for (int i = 0; i < 2048; i++) mem[i] = 32'hFFFFFFFF;
    $readmemh("build/sim/eeset/ee.hex", mem, 0, 31);
    if ($test$plusargs("stage")) $readmemh("build/sim/eeset/stage.hex", mem, 'h400, 'h41F);       // the save (STAGE)
    if ($test$plusargs("def")) $readmemh("build/sim/eeset/def.hex", mem, 'h510, 'h52F);   // the default image (DEF)
    $readmemh("build/sim/eeset/tab.hex", tab);
    $readmemh("build/sim/eeset/val.hex", val);
    repeat (3) @(posedge clk);
    for (int k = 0; k < 9; k++) begin
      @(posedge clk); tab_we <= 1'b1; tab_k <= 4'(k + 1); tab_data <= tab[k];
    end
    @(posedge clk); tab_we <= 1'b0;
    for (int k = 0; k < 8; k++) if (apply[k]) begin
      @(posedge clk); val_we <= 1'b1; val_k <= k[2:0]; val_data <= val[k];
    end
    @(posedge clk); val_we <= 1'b0;
    repeat (3) @(posedge clk);
    run = 1'b1;
    wait (done);
    repeat (5) @(posedge clk);
    image("IMAGE");
    $display("MONITOR has %0d found %0d", has_mon, found_wide);
    show("VALUES");
    if (snk >= 0) begin
      @(posedge clk); snoop_we <= 1'b1; snoop_k <= snk[4:0]; snoop_d <= snd; mem[snk] <= snd;
      @(posedge clk); snoop_we <= 1'b0;
      repeat (20) @(posedge clk);
      show("SNOOPED");
      $display("MONUPD %0d %0d", upd, mon_val);
    end
    if (apply2 != 0) begin change(apply2, 8);  image("IMAGE2"); show("VALUES2"); end
    if (apply3 != 0) begin change(apply3, 16); image("IMAGE3"); show("VALUES3"); end
    if ($test$plusargs("reload")) begin
      // another game is chosen: reset_n falls (clear, run low), the Pocket loads its save, the table again
      @(posedge clk); run <= 1'b0; clear <= 1'b1;
      @(posedge clk); clear <= 1'b0;
      $readmemh("build/sim/eeset/stage2.hex", mem, 'h400, 'h41F);
      for (int k = 0; k < 9; k++) begin
        @(posedge clk); tab_we <= 1'b1; tab_k <= 4'(k + 1); tab_data <= tab[k];
      end
      @(posedge clk); tab_we <= 1'b0;
      repeat (20) @(posedge clk);
      run <= 1'b1;
      repeat (2) @(posedge clk);
      wait (done);
      repeat (5) @(posedge clk);
      image("IMAGER"); show("VALUESR");
    end
    $finish;
  end
endmodule
