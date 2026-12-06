// SPDX-License-Identifier: GPL-3.0-or-later
// Written by tools/z80u_ucode.py: the microprogram of z80u. Do not edit.
package z80u_upkg;
  localparam int UAW = 9;
  localparam logic [UAW-1:0] U_RESET = 9'd0;
  localparam logic [UAW-1:0] U_RWAIT = 9'd8;
  localparam logic [UAW-1:0] U_FETCH = 9'd9;
  localparam logic [UAW-1:0] U_INTA = 9'd13;
  localparam logic [UAW-1:0] U_MEMHL = 9'd25;
  localparam logic [UAW-1:0] U_IMM36 = 9'd27;
  localparam logic [UAW-1:0] U_XYD = 9'd31;
  localparam logic [UAW-1:0] U_IMM = 9'd42;
  localparam logic [UAW-1:0] U_INT2 = 9'd293;
  localparam logic [UAW-1:0] U_CTX = 9'd21;
  localparam logic [4:0] RA_KEEP = 5'd0;
  localparam logic [4:0] RA_PCH = 5'd1;
  localparam logic [4:0] RA_PCL = 5'd2;
  localparam logic [4:0] RA_SP = 5'd3;
  localparam logic [4:0] RA_WZH = 5'd4;
  localparam logic [4:0] RA_WZL = 5'd5;
  localparam logic [4:0] RA_AF = 5'd6;
  localparam logic [4:0] RA_AFH = 5'd7;
  localparam logic [4:0] RA_SSS = 5'd8;
  localparam logic [4:0] RA_DDD = 5'd9;
  localparam logic [4:0] RA_RPH = 5'd10;
  localparam logic [4:0] RA_RPL = 5'd11;
  localparam logic [4:0] RA_RP2H = 5'd12;
  localparam logic [4:0] RA_RP2L = 5'd13;
  localparam logic [4:0] RA_HLH = 5'd14;
  localparam logic [4:0] RA_HLL = 5'd15;
  localparam logic [4:0] RA_BCH = 5'd16;
  localparam logic [4:0] RA_DE = 5'd17;
  localparam logic [4:0] RA_IREG = 5'd18;
  localparam logic [1:0] TS_NONE = 2'd0;
  localparam logic [1:0] TS_RFB = 2'd1;
  localparam logic [1:0] TS_DI = 2'd2;
  localparam logic [1:0] TS_SPEC = 2'd3;
  localparam logic [1:0] SPEC_F = 2'd0;
  localparam logic [1:0] SPEC_ZERO = 2'd1;
  localparam logic [1:0] SPEC_IR38 = 2'd2;
  localparam logic [2:0] WR_NONE = 3'd0;
  localparam logic [2:0] WR_RFB = 3'd1;
  localparam logic [2:0] WR_DOUT = 3'd2;
  localparam logic [2:0] WR_FONLY = 3'd3;
  localparam logic [2:0] WR_RF16 = 3'd4;
  localparam logic [2:0] WR_PC = 3'd5;
  localparam logic [2:0] WR_SP = 3'd6;
  localparam logic [2:0] WR_WZ = 3'd7;
  localparam logic [3:0] ALU_PASS = 4'd0;
  localparam logic [3:0] ALU_PASS16 = 4'd1;
  localparam logic [3:0] ALU_IRALU = 4'd2;
  localparam logic [3:0] ALU_UN = 4'd3;
  localparam logic [3:0] ALU_ACCOP = 4'd4;
  localparam logic [3:0] ALU_A16L = 4'd5;
  localparam logic [3:0] ALU_A16H = 4'd6;
  localparam logic [3:0] ALU_DECF = 4'd7;
  localparam logic [3:0] ALU_DECN = 4'd8;
  localparam logic [3:0] ALU_BT = 4'd9;
  localparam logic [3:0] ALU_CPB = 4'd10;
  localparam logic [3:0] ALU_INF = 4'd11;
  localparam logic [3:0] ALU_LDAI = 4'd12;
  localparam logic [3:0] ALU_RXDM = 4'd13;
  localparam logic [3:0] ALU_RXDA = 4'd14;
  localparam logic [2:0] K_K0 = 3'd0;
  localparam logic [2:0] K_INC = 3'd1;
  localparam logic [2:0] K_DEC = 3'd2;
  localparam logic [2:0] K_SX = 3'd3;
  localparam logic [2:0] K_PM = 3'd4;
  localparam logic [2:0] K_FINC = 3'd5;
  localparam logic [2:0] K_XYI = 3'd6;
  localparam logic [2:0] K_DEC2 = 3'd7;
  localparam logic [1:0] WT_IMM = 2'd0;
  localparam logic [1:0] WT_W = 2'd1;
  localparam logic [1:0] WT_WA = 2'd2;
  localparam logic [1:0] WT_WIR = 2'd3;
  localparam logic [2:0] NK_NONE = 3'd0;
  localparam logic [2:0] NK_RD = 3'd1;
  localparam logic [2:0] NK_WR = 3'd2;
  localparam logic [2:0] NK_IOR = 3'd3;
  localparam logic [2:0] NK_IOW = 3'd4;
  localparam logic [2:0] NK_INTA = 3'd5;
  localparam logic [2:0] NK_MEMX = 3'd6;
  localparam logic [2:0] NK_XY6 = 3'd7;
  localparam logic [2:0] SPC_NONE = 3'd0;
  localparam logic [2:0] SPC_AFX = 3'd1;
  localparam logic [2:0] SPC_EXX = 3'd2;
  localparam logic [2:0] SPC_EXDH = 3'd3;
  localparam logic [2:0] SPC_HALT = 3'd4;
  localparam logic [2:0] SPC_DI = 3'd5;
  localparam logic [2:0] SPC_RETN = 3'd6;
  localparam logic [2:0] SPC_IM = 3'd7;
  localparam logic [2:0] SEQ_NEXT = 3'd0;
  localparam logic [2:0] SEQ_JMP = 3'd1;
  localparam logic [2:0] SEQ_CJ = 3'd2;
  localparam logic [2:0] SEQ_CE = 3'd3;
  localparam logic [2:0] SEQ_END = 3'd4;
  localparam logic [2:0] SEQ_RET = 3'd5;
  localparam logic [2:0] SEQ_RET1 = 3'd6;
  localparam logic [2:0] SEQ_DISP = 3'd7;
endpackage

// {t[4:0], seq[2:0], nk/spc[2:0], skip, wt[1:0], aux[3:0], wr[2:0], ts[1:0], ra[4:0]}
(* altera_attribute = "-name AUTO_ROM_RECOGNITION OFF" *)
module z80u_urom (input logic [8:0] a, output logic [27:0] q);
  always_comb begin
    case (a)
      9'd0: q = 28'bxxxxx_000_000_x_00_0000_000_11_00011;  // t=f ra=SP
      9'd1: q = 28'bxxxxx_000_000_x_00_0001_001_00_00110;  // wr=rfb:PASS16 ra=AF
      9'd2: q = 28'bxxxxx_000_001_x_00_0001_001_00_00000;  // wr=rfb:PASS16 spc=AFX
      9'd3: q = 28'bxxxxx_000_000_x_00_xxxx_000_00_00110;  // ra=AF
      9'd4: q = 28'bxxxxx_000_001_x_00_0001_001_00_00000;  // wr=rfb:PASS16 spc=AFX
      9'd5: q = 28'bxxxxx_000_000_x_00_0001_000_11_00001;  // t=0 ra=PCH
      9'd6: q = 28'bxxxxx_000_000_x_00_0001_001_00_10010;  // wr=rfb:PASS16 ra=IREG
      9'd7: q = 28'bxxxxx_000_000_x_00_0001_001_00_00000;  // wr=rfb:PASS16
      9'd8: q = 28'bxxxxx_100_000_0_01_xxxx_000_00_00000;  // W end
      9'd9: q = 28'bxxxxx_000_000_x_00_xxxx_000_00_00001;  // ra=PCH
      9'd10: q = 28'bxxxxx_000_000_x_00_0101_101_00_00000;  // wr=pc:FINC
      9'd11: q = 28'bxxxxx_000_000_1_11_xxxx_000_10_00000;  // WIR2 t=di
      9'd12: q = 28'bxxxxx_111_000_0_01_xxxx_000_00_00000;  // W disp
      9'd13: q = 28'bxxxxx_000_101_0_01_xxxx_000_00_00000;  // W nk=INTA
      9'd14: q = 28'b00000_001_101_0_01_xxxx_000_00_00000;  // W nk=INTA ->FETCH2
      9'd15: q = 28'bxxxxx_000_000_1_01_xxxx_000_00_00000;  // W2
      9'd16: q = 28'bxxxxx_000_000_1_01_xxxx_000_00_00000;  // W2
      9'd17: q = 28'bxxxxx_100_000_1_10_xxxx_000_00_00000;  // WA2 end
      9'd18: q = 28'b00001_001_000_0_01_xxxx_000_00_00000;  // W ->T4W
      9'd19: q = 28'b00010_001_000_0_01_xxxx_000_00_00000;  // W ->T2W
      9'd20: q = 28'bxxxxx_100_000_0_10_xxxx_000_00_00000;  // WA end
      9'd21: q = 28'bxxxxx_000_000_x_00_xxxx_000_00_00000;  // 
      9'd22: q = 28'bxxxxx_000_000_x_00_xxxx_000_00_00000;  // 
      9'd23: q = 28'bxxxxx_000_000_x_00_xxxx_000_00_00001;  // ra=PCH
      9'd24: q = 28'bxxxxx_100_000_0_10_xxxx_000_00_00000;  // WA end
      9'd25: q = 28'bxxxxx_000_000_x_00_xxxx_000_00_01110;  // ra=HLH
      9'd26: q = 28'bxxxxx_101_110_0_10_xxxx_000_00_00000;  // WA nk=MEMX ret
      9'd27: q = 28'bxxxxx_000_001_0_10_xxxx_000_00_00000;  // WA nk=RD
      9'd28: q = 28'bxxxxx_000_000_x_00_0001_101_00_01110;  // wr=pc:INC ra=HLH
      9'd29: q = 28'bxxxxx_000_000_1_01_xxxx_000_10_00000;  // W2 t=di
      9'd30: q = 28'bxxxxx_101_010_0_10_xxxx_000_00_00000;  // WA nk=WR ret
      9'd31: q = 28'bxxxxx_000_001_0_10_xxxx_000_00_00000;  // WA nk=RD
      9'd32: q = 28'bxxxxx_000_000_x_00_0001_101_00_01110;  // wr=pc:INC ra=HLH
      9'd33: q = 28'bxxxxx_000_000_1_01_xxxx_000_10_00000;  // W2 t=di
      9'd34: q = 28'bxxxxx_000_000_x_00_0011_111_00_00000;  // wr=wz:SX
      9'd35: q = 28'bxxxxx_000_000_x_00_xxxx_000_00_00001;  // ra=PCH
      9'd36: q = 28'bxxxxx_000_111_0_10_xxxx_000_00_00000;  // WA nk=XY6
      9'd37: q = 28'bxxxxx_000_000_x_00_0110_101_00_00000;  // wr=pc:XYI
      9'd38: q = 28'bxxxxx_000_000_1_01_xxxx_000_10_00000;  // W2 t=di
      9'd39: q = 28'bxxxxx_000_000_x_00_xxxx_000_00_00100;  // ra=WZH
      9'd40: q = 28'bxxxxx_000_000_1_01_xxxx_000_00_00000;  // W2
      9'd41: q = 28'bxxxxx_101_110_0_10_xxxx_000_00_00000;  // WA nk=MEMX ret
      9'd42: q = 28'bxxxxx_000_001_0_10_xxxx_000_00_00000;  // WA nk=RD
      9'd43: q = 28'bxxxxx_000_000_x_00_0001_101_00_00101;  // wr=pc:INC ra=WZL
      9'd44: q = 28'bxxxxx_110_000_1_01_xxxx_000_10_00000;  // W2 t=di ret1
      9'd45: q = 28'bxxxxx_000_000_x_00_0000_001_00_00001;  // wr=rfb:PASS ra=PCH
      9'd46: q = 28'bxxxxx_000_001_0_10_xxxx_000_00_00000;  // WA nk=RD
      9'd47: q = 28'bxxxxx_000_000_x_00_0001_101_00_00100;  // wr=pc:INC ra=WZH
      9'd48: q = 28'bxxxxx_000_000_1_01_xxxx_000_10_00000;  // W2 t=di
      9'd49: q = 28'bxxxxx_101_000_x_00_0000_001_00_00000;  // wr=rfb:PASS ret
      9'd50: q = 28'bxxxxx_000_000_x_00_xxxx_000_00_01000;  // ra=SSS
      9'd51: q = 28'bxxxxx_000_000_x_00_xxxx_000_01_01001;  // t=rfb ra=DDD
      9'd52: q = 28'b00011_001_000_x_00_0000_001_00_00001;  // wr=rfb:PASS ra=PCH ->T1W
      9'd53: q = 28'b00011_001_100_x_00_xxxx_000_00_00000;  // spc=HALT ->T1W
      9'd54: q = 28'bxxxxx_000_000_x_00_xxxx_000_00_01001;  // ra=DDD
      9'd55: q = 28'b00100_001_000_1_01_xxxx_000_10_00000;  // W2 t=di ->WRP1
      9'd56: q = 28'bxxxxx_000_000_x_00_xxxx_000_00_01000;  // ra=SSS
      9'd57: q = 28'bxxxxx_000_000_x_00_xxxx_000_01_00000;  // t=rfb
      9'd58: q = 28'b00010_001_000_0_01_0000_010_00_00001;  // W wr=dout:PASS ra=PCH ->T2W
      9'd59: q = 28'bxxxxx_000_000_x_00_xxxx_000_00_01000;  // ra=SSS
      9'd60: q = 28'bxxxxx_000_000_x_00_xxxx_000_01_00110;  // t=rfb ra=AF
      9'd61: q = 28'b00011_001_000_x_00_0010_001_00_00001;  // wr=rfb:IRALU ra=PCH ->T1W
      9'd62: q = 28'bxxxxx_000_000_x_00_xxxx_000_00_00110;  // ra=AF
      9'd63: q = 28'b00101_001_000_1_01_xxxx_000_10_00000;  // W2 t=di ->ALU1
      9'd64: q = 28'b00101_001_000_x_00_xxxx_000_00_00110;  // ra=AF ->ALU1
      9'd65: q = 28'b00100_001_000_x_00_xxxx_000_00_01001;  // ra=DDD ->WRP1
      9'd66: q = 28'bxxxxx_000_000_x_00_xxxx_000_00_01001;  // ra=DDD
      9'd67: q = 28'bxxxxx_000_000_x_00_xxxx_000_01_00000;  // t=rfb
      9'd68: q = 28'b00011_001_000_x_00_0011_001_00_00001;  // wr=rfb:UN ra=PCH ->T1W
      9'd69: q = 28'b00110_001_000_x_00_xxxx_000_00_01000;  // ra=SSS ->UNR
      9'd70: q = 28'bxxxxx_000_000_1_01_xxxx_000_10_00000;  // W2 t=di
      9'd71: q = 28'bxxxxx_000_010_1_01_xxxx_000_00_00000;  // W2 nk=WR
      9'd72: q = 28'b00010_001_000_0_01_0011_010_00_00001;  // W wr=dout:UN ra=PCH ->T2W
      9'd73: q = 28'bxxxxx_000_000_1_01_xxxx_000_10_00000;  // W2 t=di
      9'd74: q = 28'b00010_001_000_x_00_0011_011_00_00001;  // wr=fonly:UN ra=PCH ->T2W
      9'd75: q = 28'bxxxxx_000_000_x_00_xxxx_000_00_00110;  // ra=AF
      9'd76: q = 28'bxxxxx_000_000_x_00_xxxx_000_01_00000;  // t=rfb
      9'd77: q = 28'b00011_001_000_x_00_0100_001_00_00001;  // wr=rfb:ACCOP ra=PCH ->T1W
      9'd78: q = 28'bxxxxx_000_000_x_00_xxxx_000_00_01010;  // ra=RPH
      9'd79: q = 28'b00111_001_000_x_00_0100_100_00_00001;  // wr=rf16:PM ra=PCH ->T3W
      9'd80: q = 28'bxxxxx_000_000_x_00_xxxx_000_00_01011;  // ra=RPL
      9'd81: q = 28'bxxxxx_000_000_x_00_0000_001_00_00001;  // wr=rfb:PASS ra=PCH
      9'd82: q = 28'bxxxxx_000_001_0_10_xxxx_000_00_00000;  // WA nk=RD
      9'd83: q = 28'bxxxxx_000_000_x_00_0001_101_00_01010;  // wr=pc:INC ra=RPH
      9'd84: q = 28'b00100_001_000_1_01_xxxx_000_10_00000;  // W2 t=di ->WRP1
      9'd85: q = 28'bxxxxx_000_000_0_10_xxxx_000_00_00000;  // WA
      9'd86: q = 28'bxxxxx_000_000_x_00_xxxx_000_00_01011;  // ra=RPL
      9'd87: q = 28'bxxxxx_000_000_x_00_xxxx_000_01_01111;  // t=rfb ra=HLL
      9'd88: q = 28'bxxxxx_000_000_x_00_0101_001_00_01010;  // wr=rfb:A16L ra=RPH
      9'd89: q = 28'bxxxxx_000_000_0_01_xxxx_000_00_00000;  // W
      9'd90: q = 28'bxxxxx_000_000_x_00_xxxx_000_01_01110;  // t=rfb ra=HLH
      9'd91: q = 28'b01000_001_000_x_00_0110_001_00_00001;  // wr=rfb:A16H ra=PCH ->T6W
      9'd92: q = 28'bxxxxx_000_000_x_00_xxxx_000_00_00110;  // ra=AF
      9'd93: q = 28'bxxxxx_000_000_x_00_xxxx_000_01_01010;  // t=rfb ra=RPH
      9'd94: q = 28'b01001_001_010_0_10_xxxx_000_00_00000;  // WA nk=WR ->WRM
      9'd95: q = 28'bxxxxx_000_000_x_00_xxxx_000_00_01010;  // ra=RPH
      9'd96: q = 28'bxxxxx_000_001_0_10_xxxx_000_00_00000;  // WA nk=RD
      9'd97: q = 28'b01010_001_000_x_00_xxxx_000_00_00110;  // ra=AF ->RDM
      9'd98: q = 28'bxxxxx_000_000_x_00_xxxx_000_00_01011;  // ra=RPL
      9'd99: q = 28'bxxxxx_000_000_x_00_xxxx_000_01_00100;  // t=rfb ra=WZH
      9'd100: q = 28'bxxxxx_000_010_0_10_xxxx_000_00_00000;  // WA nk=WR
      9'd101: q = 28'bxxxxx_000_000_x_00_0001_100_00_01010;  // wr=rf16:INC ra=RPH
      9'd102: q = 28'bxxxxx_000_000_0_01_0000_010_00_00000;  // W wr=dout:PASS
      9'd103: q = 28'bxxxxx_000_000_x_00_xxxx_000_01_00100;  // t=rfb ra=WZH
      9'd104: q = 28'b01011_001_000_0_01_xxxx_000_00_00000;  // W ->WRA
      9'd105: q = 28'bxxxxx_000_001_0_10_xxxx_000_00_00000;  // WA nk=RD
      9'd106: q = 28'bxxxxx_000_000_x_00_0001_100_00_01011;  // wr=rf16:INC ra=RPL
      9'd107: q = 28'bxxxxx_000_000_1_01_xxxx_000_10_00000;  // W2 t=di
      9'd108: q = 28'bxxxxx_000_000_x_00_0000_001_00_00100;  // wr=rfb:PASS ra=WZH
      9'd109: q = 28'bxxxxx_000_001_0_10_xxxx_000_00_00000;  // WA nk=RD
      9'd110: q = 28'b01010_001_000_x_00_xxxx_000_00_01010;  // ra=RPH ->RDM
      9'd111: q = 28'bxxxxx_000_000_x_00_xxxx_000_00_00110;  // ra=AF
      9'd112: q = 28'b01011_001_000_x_00_xxxx_000_01_00100;  // t=rfb ra=WZH ->WRA
      9'd113: q = 28'b01100_010_000_x_00_xxxx_000_00_00000;  // cj>CALLNT
      9'd114: q = 28'b00011_001_000_x_00_0000_101_00_00000;  // wr=pc:K0 ->T1W
      9'd115: q = 28'b01100_010_000_x_00_xxxx_000_00_00011;  // cj>CALLNT ra=SP
      9'd116: q = 28'bxxxxx_000_000_x_00_0010_110_00_00001;  // wr=sp:DEC ra=PCH
      9'd117: q = 28'bxxxxx_000_000_0_01_xxxx_000_00_00000;  // W
      9'd118: q = 28'bxxxxx_000_000_x_00_xxxx_000_01_00011;  // t=rfb ra=SP
      9'd119: q = 28'bxxxxx_000_010_0_10_xxxx_000_00_00000;  // WA nk=WR
      9'd120: q = 28'bxxxxx_000_000_x_00_0010_110_00_00010;  // wr=sp:DEC ra=PCL
      9'd121: q = 28'bxxxxx_000_000_0_01_0000_010_00_00000;  // W wr=dout:PASS
      9'd122: q = 28'bxxxxx_000_000_x_00_xxxx_000_01_00011;  // t=rfb ra=SP
      9'd123: q = 28'bxxxxx_000_010_1_10_xxxx_000_00_00000;  // WA2 nk=WR
      9'd124: q = 28'bxxxxx_000_000_x_00_xxxx_000_00_00100;  // ra=WZH
      9'd125: q = 28'bxxxxx_000_000_0_01_0000_010_00_00000;  // W wr=dout:PASS
      9'd126: q = 28'b00010_001_000_x_00_0000_101_00_00000;  // wr=pc:K0 ->T2W
      9'd127: q = 28'b00011_001_000_x_00_xxxx_000_00_00001;  // ra=PCH ->T1W
      9'd128: q = 28'bxxxxx_000_000_x_00_0001_000_11_00100;  // t=0 ra=WZH
      9'd129: q = 28'bxxxxx_000_000_x_00_0000_001_00_00101;  // wr=rfb:PASS ra=WZL
      9'd130: q = 28'bxxxxx_000_000_x_00_0010_000_11_00000;  // t=ir38
      9'd131: q = 28'bxxxxx_000_000_0_01_xxxx_000_00_00000;  // W
      9'd132: q = 28'bxxxxx_000_000_x_00_0000_001_00_00011;  // wr=rfb:PASS ra=SP
      9'd133: q = 28'bxxxxx_000_000_x_00_0010_110_00_00001;  // wr=sp:DEC ra=PCH
      9'd134: q = 28'b01101_001_000_x_00_xxxx_000_01_00011;  // t=rfb ra=SP ->PUSHPC
      9'd135: q = 28'b00010_010_000_x_00_xxxx_000_00_00000;  // cj>T2W
      9'd136: q = 28'bxxxxx_000_000_0_01_xxxx_000_00_00000;  // W
      9'd137: q = 28'bxxxxx_000_000_x_00_xxxx_000_00_00011;  // ra=SP
      9'd138: q = 28'bxxxxx_000_001_0_10_xxxx_000_00_00000;  // WA nk=RD
      9'd139: q = 28'bxxxxx_000_000_x_00_0001_110_00_00101;  // wr=sp:INC ra=WZL
      9'd140: q = 28'bxxxxx_000_000_1_01_xxxx_000_10_00000;  // W2 t=di
      9'd141: q = 28'bxxxxx_000_000_x_00_0000_001_00_00011;  // wr=rfb:PASS ra=SP
      9'd142: q = 28'bxxxxx_000_001_0_10_xxxx_000_00_00000;  // WA nk=RD
      9'd143: q = 28'bxxxxx_000_000_x_00_0001_110_00_00100;  // wr=sp:INC ra=WZH
      9'd144: q = 28'bxxxxx_000_000_1_01_xxxx_000_10_00000;  // W2 t=di
      9'd145: q = 28'bxxxxx_000_000_x_00_0000_001_00_00000;  // wr=rfb:PASS
      9'd146: q = 28'bxxxxx_000_000_x_00_xxxx_000_00_00100;  // ra=WZH
      9'd147: q = 28'b00011_001_000_x_00_0000_101_00_00000;  // wr=pc:K0 ->T1W
      9'd148: q = 28'b01110_001_110_x_00_xxxx_000_00_00000;  // spc=RETN ->RET
      9'd149: q = 28'bxxxxx_000_000_x_00_xxxx_000_00_00011;  // ra=SP
      9'd150: q = 28'bxxxxx_000_001_0_10_xxxx_000_00_00000;  // WA nk=RD
      9'd151: q = 28'bxxxxx_000_000_x_00_0001_110_00_01101;  // wr=sp:INC ra=RP2L
      9'd152: q = 28'bxxxxx_000_000_1_01_xxxx_000_10_00000;  // W2 t=di
      9'd153: q = 28'bxxxxx_000_000_x_00_0000_001_00_00011;  // wr=rfb:PASS ra=SP
      9'd154: q = 28'bxxxxx_000_001_0_10_xxxx_000_00_00000;  // WA nk=RD
      9'd155: q = 28'b01010_001_000_x_00_0001_110_00_01100;  // wr=sp:INC ra=RP2H ->RDM
      9'd156: q = 28'bxxxxx_000_000_x_00_xxxx_000_00_00011;  // ra=SP
      9'd157: q = 28'bxxxxx_000_000_x_00_0010_110_00_01100;  // wr=sp:DEC ra=RP2H
      9'd158: q = 28'bxxxxx_000_000_x_00_xxxx_000_01_00011;  // t=rfb ra=SP
      9'd159: q = 28'bxxxxx_000_010_1_10_xxxx_000_00_00000;  // WA2 nk=WR
      9'd160: q = 28'bxxxxx_000_000_x_00_0010_110_00_01101;  // wr=sp:DEC ra=RP2L
      9'd161: q = 28'bxxxxx_000_000_0_01_0000_010_00_00000;  // W wr=dout:PASS
      9'd162: q = 28'bxxxxx_000_000_x_00_xxxx_000_01_00011;  // t=rfb ra=SP
      9'd163: q = 28'b01011_001_000_0_01_xxxx_000_00_00000;  // W ->WRA
      9'd164: q = 28'b00011_001_001_x_00_xxxx_000_00_00000;  // spc=AFX ->T1W
      9'd165: q = 28'b00011_001_010_x_00_xxxx_000_00_00000;  // spc=EXX ->T1W
      9'd166: q = 28'b00011_001_011_x_00_xxxx_000_00_00000;  // spc=EXDH ->T1W
      9'd167: q = 28'b00011_001_101_x_00_xxxx_000_00_00000;  // spc=DI ->T1W
      9'd168: q = 28'bxxxxx_000_000_x_00_xxxx_000_00_01110;  // ra=HLH
      9'd169: q = 28'b00011_001_000_x_00_0000_101_00_00000;  // wr=pc:K0 ->T1W
      9'd170: q = 28'bxxxxx_000_000_x_00_xxxx_000_00_01110;  // ra=HLH
      9'd171: q = 28'b00111_001_000_x_00_0000_110_00_00001;  // wr=sp:K0 ra=PCH ->T3W
      9'd172: q = 28'bxxxxx_000_000_x_00_xxxx_000_00_00110;  // ra=AF
      9'd173: q = 28'bxxxxx_000_000_x_00_xxxx_000_01_00100;  // t=rfb ra=WZH
      9'd174: q = 28'bxxxxx_000_000_x_00_0000_001_00_00001;  // wr=rfb:PASS ra=PCH
      9'd175: q = 28'bxxxxx_000_001_0_10_xxxx_000_00_00000;  // WA nk=RD
      9'd176: q = 28'bxxxxx_000_000_x_00_0001_101_00_00101;  // wr=pc:INC ra=WZL
      9'd177: q = 28'bxxxxx_000_000_1_01_xxxx_000_10_00000;  // W2 t=di
      9'd178: q = 28'bxxxxx_000_000_x_00_0000_001_00_00110;  // wr=rfb:PASS ra=AF
      9'd179: q = 28'bxxxxx_000_000_x_00_xxxx_000_01_00100;  // t=rfb ra=WZH
      9'd180: q = 28'bxxxxx_000_100_0_10_xxxx_000_00_00000;  // WA nk=IOW
      9'd181: q = 28'b00111_001_100_0_01_0000_010_00_00001;  // W nk=IOW wr=dout:PASS ra=PCH ->T3W
      9'd182: q = 28'bxxxxx_000_000_x_00_xxxx_000_00_00110;  // ra=AF
      9'd183: q = 28'bxxxxx_000_000_x_00_xxxx_000_01_00100;  // t=rfb ra=WZH
      9'd184: q = 28'bxxxxx_000_000_x_00_0000_001_00_00001;  // wr=rfb:PASS ra=PCH
      9'd185: q = 28'bxxxxx_000_001_0_10_xxxx_000_00_00000;  // WA nk=RD
      9'd186: q = 28'bxxxxx_000_000_x_00_0001_101_00_00101;  // wr=pc:INC ra=WZL
      9'd187: q = 28'bxxxxx_000_000_1_01_xxxx_000_10_00000;  // W2 t=di
      9'd188: q = 28'bxxxxx_000_000_x_00_0000_001_00_00100;  // wr=rfb:PASS ra=WZH
      9'd189: q = 28'bxxxxx_000_011_0_10_xxxx_000_00_00000;  // WA nk=IOR
      9'd190: q = 28'b01010_001_011_0_01_xxxx_000_00_00110;  // W nk=IOR ra=AF ->RDM
      9'd191: q = 28'bxxxxx_000_000_x_00_xxxx_000_00_00011;  // ra=SP
      9'd192: q = 28'bxxxxx_000_001_0_10_xxxx_000_00_00000;  // WA nk=RD
      9'd193: q = 28'bxxxxx_000_000_x_00_xxxx_000_00_00101;  // ra=WZL
      9'd194: q = 28'bxxxxx_000_000_1_01_xxxx_000_10_00000;  // W2 t=di
      9'd195: q = 28'bxxxxx_000_000_x_00_0000_001_00_01111;  // wr=rfb:PASS ra=HLL
      9'd196: q = 28'bxxxxx_000_000_x_00_xxxx_000_01_00000;  // t=rfb
      9'd197: q = 28'bxxxxx_000_010_0_01_xxxx_000_00_00000;  // W nk=WR
      9'd198: q = 28'bxxxxx_000_000_x_00_xxxx_000_00_00101;  // ra=WZL
      9'd199: q = 28'bxxxxx_000_000_0_01_0000_010_00_00000;  // W wr=dout:PASS
      9'd200: q = 28'bxxxxx_000_000_x_00_xxxx_000_01_01111;  // t=rfb ra=HLL
      9'd201: q = 28'bxxxxx_000_000_x_00_0000_001_00_00011;  // wr=rfb:PASS ra=SP
      9'd202: q = 28'bxxxxx_000_000_x_00_0001_110_00_00000;  // wr=sp:INC
      9'd203: q = 28'bxxxxx_000_000_1_01_xxxx_000_00_00000;  // W2
      9'd204: q = 28'bxxxxx_000_001_0_10_xxxx_000_00_00000;  // WA nk=RD
      9'd205: q = 28'bxxxxx_000_000_x_00_xxxx_000_00_00101;  // ra=WZL
      9'd206: q = 28'bxxxxx_000_000_1_01_xxxx_000_10_00000;  // W2 t=di
      9'd207: q = 28'bxxxxx_000_000_x_00_0000_001_00_01110;  // wr=rfb:PASS ra=HLH
      9'd208: q = 28'bxxxxx_000_000_x_00_xxxx_000_01_00000;  // t=rfb
      9'd209: q = 28'bxxxxx_000_010_0_01_xxxx_000_00_00000;  // W nk=WR
      9'd210: q = 28'bxxxxx_000_000_x_00_xxxx_000_00_00101;  // ra=WZL
      9'd211: q = 28'bxxxxx_000_000_0_01_0000_010_00_00000;  // W wr=dout:PASS
      9'd212: q = 28'bxxxxx_000_000_x_00_xxxx_000_01_01110;  // t=rfb ra=HLH
      9'd213: q = 28'bxxxxx_000_000_x_00_0000_001_00_00011;  // wr=rfb:PASS ra=SP
      9'd214: q = 28'b00001_001_000_x_00_0010_110_00_00001;  // wr=sp:DEC ra=PCH ->T4W
      9'd215: q = 28'bxxxxx_000_000_x_00_xxxx_000_00_10000;  // ra=BCH
      9'd216: q = 28'bxxxxx_000_000_x_00_xxxx_000_01_00000;  // t=rfb
      9'd217: q = 28'bxxxxx_000_000_x_00_1000_001_00_00001;  // wr=rfb:DECN ra=PCH
      9'd218: q = 28'bxxxxx_000_001_1_10_xxxx_000_00_00000;  // WA2 nk=RD
      9'd219: q = 28'bxxxxx_000_000_x_00_0001_101_00_00000;  // wr=pc:INC
      9'd220: q = 28'bxxxxx_000_000_1_01_xxxx_000_10_00000;  // W2 t=di
      9'd221: q = 28'bxxxxx_000_000_x_00_xxxx_000_00_00001;  // ra=PCH
      9'd222: q = 28'bxxxxx_011_000_0_10_xxxx_000_00_00000;  // WA ce
      9'd223: q = 28'b01111_001_000_x_00_0011_101_00_00000;  // wr=pc:SX ->T5W
      9'd224: q = 28'bxxxxx_000_000_x_00_xxxx_000_00_10000;  // ra=BCH
      9'd225: q = 28'bxxxxx_000_011_0_10_xxxx_000_00_00000;  // WA nk=IOR
      9'd226: q = 28'bxxxxx_000_011_0_01_xxxx_000_00_01001;  // W nk=IOR ra=DDD
      9'd227: q = 28'bxxxxx_000_000_1_01_xxxx_000_10_00000;  // W2 t=di
      9'd228: q = 28'b00011_001_000_x_00_1011_001_00_00001;  // wr=rfb:INF ra=PCH ->T1W
      9'd229: q = 28'bxxxxx_000_000_x_00_xxxx_000_00_01001;  // ra=DDD
      9'd230: q = 28'bxxxxx_000_000_x_00_xxxx_000_01_10000;  // t=rfb ra=BCH
      9'd231: q = 28'b10000_001_100_0_10_xxxx_000_00_00000;  // WA nk=IOW ->IOWR
      9'd232: q = 28'b00011_001_111_x_00_xxxx_000_00_00000;  // spc=IM ->T1W
      9'd233: q = 28'bxxxxx_000_000_x_00_xxxx_000_00_00110;  // ra=AF
      9'd234: q = 28'bxxxxx_000_000_x_00_xxxx_000_01_10010;  // t=rfb ra=IREG
      9'd235: q = 28'b00010_001_000_x_00_0000_001_00_00001;  // wr=rfb:PASS ra=PCH ->T2W
      9'd236: q = 28'bxxxxx_000_000_x_00_xxxx_000_00_10010;  // ra=IREG
      9'd237: q = 28'bxxxxx_000_000_x_00_xxxx_000_01_00110;  // t=rfb ra=AF
      9'd238: q = 28'b00010_001_000_x_00_1100_001_00_00001;  // wr=rfb:LDAI ra=PCH ->T2W
      9'd239: q = 28'bxxxxx_000_000_x_00_xxxx_000_00_10010;  // ra=IREG
      9'd240: q = 28'bxxxxx_000_000_x_00_xxxx_000_01_00110;  // t=rfb ra=AF
      9'd241: q = 28'bxxxxx_000_000_x_00_1100_011_00_00000;  // wr=fonly:LDAI
      9'd242: q = 28'bxxxxx_000_000_0_01_xxxx_000_00_00000;  // W
      9'd243: q = 28'bxxxxx_000_000_x_00_0001_000_11_00000;  // t=0
      9'd244: q = 28'b00011_001_000_x_00_0000_001_00_00001;  // wr=rfb:PASS ra=PCH ->T1W
      9'd245: q = 28'b10001_001_001_0_10_xxxx_000_00_00000;  // WA nk=RD ->RXD
      9'd246: q = 28'bxxxxx_000_000_0_10_xxxx_000_00_00000;  // WA
      9'd247: q = 28'bxxxxx_000_000_x_00_xxxx_000_00_01110;  // ra=HLH
      9'd248: q = 28'bxxxxx_000_000_1_01_xxxx_000_00_00000;  // W2
      9'd249: q = 28'bxxxxx_000_001_0_10_xxxx_000_00_00000;  // WA nk=RD
      9'd250: q = 28'bxxxxx_000_000_x_00_xxxx_000_00_00110;  // ra=AF
      9'd251: q = 28'bxxxxx_000_000_1_01_xxxx_000_10_00000;  // W2 t=di
      9'd252: q = 28'bxxxxx_000_010_1_01_xxxx_000_00_00000;  // W2 nk=WR
      9'd253: q = 28'bxxxxx_000_000_0_01_1101_010_00_00000;  // W wr=dout:RXDM
      9'd254: q = 28'b00010_001_000_x_00_1110_001_00_00001;  // wr=rfb:RXDA ra=PCH ->T2W
      9'd255: q = 28'bxxxxx_000_000_x_00_xxxx_000_00_10000;  // ra=BCH
      9'd256: q = 28'bxxxxx_000_000_x_00_0010_100_00_01110;  // wr=rf16:DEC ra=HLH
      9'd257: q = 28'bxxxxx_000_001_0_10_xxxx_000_00_00000;  // WA nk=RD
      9'd258: q = 28'bxxxxx_000_000_x_00_0100_100_00_00110;  // wr=rf16:PM ra=AF
      9'd259: q = 28'bxxxxx_000_000_1_01_xxxx_000_10_00000;  // W2 t=di
      9'd260: q = 28'bxxxxx_000_000_x_00_1001_011_00_10001;  // wr=fonly:BT ra=DE
      9'd261: q = 28'bxxxxx_000_010_0_10_xxxx_000_00_00000;  // WA nk=WR
      9'd262: q = 28'bxxxxx_000_000_x_00_0100_100_00_00000;  // wr=rf16:PM
      9'd263: q = 28'bxxxxx_000_000_0_01_0000_010_00_00001;  // W wr=dout:PASS ra=PCH
      9'd264: q = 28'bxxxxx_000_000_1_01_xxxx_000_00_00000;  // W2
      9'd265: q = 28'bxxxxx_011_000_1_10_xxxx_000_00_00000;  // WA2 ce
      9'd266: q = 28'b01111_001_000_x_00_0111_101_00_00000;  // wr=pc:DEC2 ->T5W
      9'd267: q = 28'b10010_001_000_0_01_xxxx_000_00_00000;  // W ->BLK2
      9'd268: q = 28'bxxxxx_000_000_x_00_xxxx_000_00_10000;  // ra=BCH
      9'd269: q = 28'bxxxxx_000_000_x_00_0010_100_00_01110;  // wr=rf16:DEC ra=HLH
      9'd270: q = 28'bxxxxx_000_001_0_10_xxxx_000_00_00000;  // WA nk=RD
      9'd271: q = 28'bxxxxx_000_000_x_00_0100_100_00_00110;  // wr=rf16:PM ra=AF
      9'd272: q = 28'bxxxxx_000_000_1_01_xxxx_000_10_00000;  // W2 t=di
      9'd273: q = 28'bxxxxx_000_000_x_00_1010_011_00_00001;  // wr=fonly:CPB ra=PCH
      9'd274: q = 28'bxxxxx_000_000_0_10_xxxx_000_00_00000;  // WA
      9'd275: q = 28'b10011_001_000_0_01_xxxx_000_00_00000;  // W ->BLK4
      9'd276: q = 28'bxxxxx_000_000_x_00_xxxx_000_00_10000;  // ra=BCH
      9'd277: q = 28'bxxxxx_000_011_0_10_xxxx_000_00_00000;  // WA nk=IOR
      9'd278: q = 28'bxxxxx_000_000_x_00_xxxx_000_01_00000;  // t=rfb
      9'd279: q = 28'bxxxxx_000_000_x_00_0111_001_00_01110;  // wr=rfb:DECF ra=HLH
      9'd280: q = 28'bxxxxx_000_011_0_01_xxxx_000_00_00000;  // W nk=IOR
      9'd281: q = 28'bxxxxx_000_000_1_01_xxxx_000_10_00000;  // W2 t=di
      9'd282: q = 28'bxxxxx_000_010_0_10_xxxx_000_00_00000;  // WA nk=WR
      9'd283: q = 28'bxxxxx_000_000_x_00_0100_100_00_00000;  // wr=rf16:PM
      9'd284: q = 28'b10100_001_000_0_01_0000_010_00_00001;  // W wr=dout:PASS ra=PCH ->BLK3
      9'd285: q = 28'bxxxxx_000_000_x_00_xxxx_000_00_10000;  // ra=BCH
      9'd286: q = 28'bxxxxx_000_000_x_00_xxxx_000_01_00000;  // t=rfb
      9'd287: q = 28'bxxxxx_000_000_x_00_0111_001_00_01110;  // wr=rfb:DECF ra=HLH
      9'd288: q = 28'bxxxxx_000_001_1_10_xxxx_000_00_00000;  // WA2 nk=RD
      9'd289: q = 28'bxxxxx_000_000_x_00_0100_100_00_10000;  // wr=rf16:PM ra=BCH
      9'd290: q = 28'bxxxxx_000_000_1_01_xxxx_000_10_00000;  // W2 t=di
      9'd291: q = 28'bxxxxx_000_100_0_10_xxxx_000_00_00000;  // WA nk=IOW
      9'd292: q = 28'b10100_001_100_0_01_0000_010_00_00001;  // W nk=IOW wr=dout:PASS ra=PCH ->BLK3
      9'd293: q = 28'bxxxxx_000_000_x_00_xxxx_000_00_00101;  // ra=WZL
      9'd294: q = 28'bxxxxx_000_000_x_00_0000_001_00_10010;  // wr=rfb:PASS ra=IREG
      9'd295: q = 28'bxxxxx_000_000_x_00_xxxx_000_01_00100;  // t=rfb ra=WZH
      9'd296: q = 28'bxxxxx_000_000_0_01_xxxx_000_00_00000;  // W
      9'd297: q = 28'bxxxxx_000_000_x_00_0000_001_00_00011;  // wr=rfb:PASS ra=SP
      9'd298: q = 28'bxxxxx_000_000_x_00_0010_110_00_00001;  // wr=sp:DEC ra=PCH
      9'd299: q = 28'bxxxxx_000_000_x_00_xxxx_000_01_00011;  // t=rfb ra=SP
      9'd300: q = 28'bxxxxx_000_010_0_10_xxxx_000_00_00000;  // WA nk=WR
      9'd301: q = 28'bxxxxx_000_000_x_00_0010_110_00_00010;  // wr=sp:DEC ra=PCL
      9'd302: q = 28'bxxxxx_000_000_0_01_0000_010_00_00000;  // W wr=dout:PASS
      9'd303: q = 28'bxxxxx_000_000_x_00_xxxx_000_01_00100;  // t=rfb ra=WZH
      9'd304: q = 28'bxxxxx_000_000_x_00_0000_101_00_00000;  // wr=pc:K0
      9'd305: q = 28'bxxxxx_000_000_x_00_xxxx_000_00_00011;  // ra=SP
      9'd306: q = 28'bxxxxx_000_000_1_01_xxxx_000_00_00000;  // W2
      9'd307: q = 28'bxxxxx_000_010_0_10_xxxx_000_00_00000;  // WA nk=WR
      9'd308: q = 28'bxxxxx_000_000_x_00_xxxx_000_00_00001;  // ra=PCH
      9'd309: q = 28'bxxxxx_000_000_0_01_0000_010_00_00000;  // W wr=dout:PASS
      9'd310: q = 28'bxxxxx_000_000_1_01_xxxx_000_00_00000;  // W2
      9'd311: q = 28'b10101_001_001_0_10_xxxx_000_00_00000;  // WA nk=RD ->IMMB
      default: q = 28'bxxxxx_xxx_xxx_x_xx_xxxx_xxx_xx_xxxxx;
    endcase
  end
endmodule

module z80u_tgt (input logic [4:0] t, output logic [8:0] a);
  always_comb begin
    case (t)
      5'd0: a = 9'd11;  // FETCH2
      5'd1: a = 9'd16;  // T4W
      5'd2: a = 9'd17;  // T2W
      5'd3: a = 9'd20;  // T1W
      5'd4: a = 9'd52;  // WRP1
      5'd5: a = 9'd61;  // ALU1
      5'd6: a = 9'd67;  // UNR
      5'd7: a = 9'd19;  // T3W
      5'd8: a = 9'd15;  // T6W
      5'd9: a = 9'd58;  // WRM
      5'd10: a = 9'd55;  // RDM
      5'd11: a = 9'd94;  // WRA
      5'd12: a = 9'd127;  // CALLNT
      5'd13: a = 9'd119;  // PUSHPC
      5'd14: a = 9'd137;  // RET
      5'd15: a = 9'd18;  // T5W
      5'd16: a = 9'd181;  // IOWR
      5'd17: a = 9'd247;  // RXD
      5'd18: a = 9'd265;  // BLK2
      5'd19: a = 9'd264;  // BLK4
      5'd20: a = 9'd267;  // BLK3
      5'd21: a = 9'd43;  // IMMB
      default: a = 9'bx;
    endcase
  end
endmodule

// pre: 0 none, 1 an instruction with (HL), 2 one immediate byte, 3 two
(* altera_attribute = "-name AUTO_ROM_RECOGNITION OFF" *)
module z80u_disp (input logic [1:0] iset, input logic [7:0] ir,
                  output logic [1:0] pre, output logic [8:0] ent);
  always_comb begin
    case ({iset, ir})
      10'h000: begin pre = 2'd0; ent = 9'd20; end  // T1W
      10'h001: begin pre = 2'd2; ent = 9'd80; end  // LDRPN
      10'h002: begin pre = 2'd0; ent = 9'd92; end  // LDPA
      10'h003: begin pre = 2'd0; ent = 9'd78; end  // INCRP
      10'h004: begin pre = 2'd0; ent = 9'd66; end  // INCR
      10'h005: begin pre = 2'd0; ent = 9'd66; end  // INCR
      10'h006: begin pre = 2'd2; ent = 9'd65; end  // LDRN
      10'h007: begin pre = 2'd0; ent = 9'd75; end  // ACCOP
      10'h008: begin pre = 2'd0; ent = 9'd164; end  // EXAF
      10'h009: begin pre = 2'd0; ent = 9'd85; end  // ADDHL
      10'h00a: begin pre = 2'd0; ent = 9'd95; end  // LDAP
      10'h00b: begin pre = 2'd0; ent = 9'd78; end  // INCRP
      10'h00c: begin pre = 2'd0; ent = 9'd66; end  // INCR
      10'h00d: begin pre = 2'd0; ent = 9'd66; end  // INCR
      10'h00e: begin pre = 2'd2; ent = 9'd65; end  // LDRN
      10'h00f: begin pre = 2'd0; ent = 9'd75; end  // ACCOP
      10'h010: begin pre = 2'd0; ent = 9'd215; end  // DJNZ
      10'h011: begin pre = 2'd2; ent = 9'd80; end  // LDRPN
      10'h012: begin pre = 2'd0; ent = 9'd92; end  // LDPA
      10'h013: begin pre = 2'd0; ent = 9'd78; end  // INCRP
      10'h014: begin pre = 2'd0; ent = 9'd66; end  // INCR
      10'h015: begin pre = 2'd0; ent = 9'd66; end  // INCR
      10'h016: begin pre = 2'd2; ent = 9'd65; end  // LDRN
      10'h017: begin pre = 2'd0; ent = 9'd75; end  // ACCOP
      10'h018: begin pre = 2'd2; ent = 9'd221; end  // JRX
      10'h019: begin pre = 2'd0; ent = 9'd85; end  // ADDHL
      10'h01a: begin pre = 2'd0; ent = 9'd95; end  // LDAP
      10'h01b: begin pre = 2'd0; ent = 9'd78; end  // INCRP
      10'h01c: begin pre = 2'd0; ent = 9'd66; end  // INCR
      10'h01d: begin pre = 2'd0; ent = 9'd66; end  // INCR
      10'h01e: begin pre = 2'd2; ent = 9'd65; end  // LDRN
      10'h01f: begin pre = 2'd0; ent = 9'd75; end  // ACCOP
      10'h020: begin pre = 2'd2; ent = 9'd221; end  // JRX
      10'h021: begin pre = 2'd2; ent = 9'd80; end  // LDRPN
      10'h022: begin pre = 2'd3; ent = 9'd98; end  // LDNRP
      10'h023: begin pre = 2'd0; ent = 9'd78; end  // INCRP
      10'h024: begin pre = 2'd0; ent = 9'd66; end  // INCR
      10'h025: begin pre = 2'd0; ent = 9'd66; end  // INCR
      10'h026: begin pre = 2'd2; ent = 9'd65; end  // LDRN
      10'h027: begin pre = 2'd0; ent = 9'd75; end  // ACCOP
      10'h028: begin pre = 2'd2; ent = 9'd221; end  // JRX
      10'h029: begin pre = 2'd0; ent = 9'd85; end  // ADDHL
      10'h02a: begin pre = 2'd3; ent = 9'd105; end  // LDRPNN
      10'h02b: begin pre = 2'd0; ent = 9'd78; end  // INCRP
      10'h02c: begin pre = 2'd0; ent = 9'd66; end  // INCR
      10'h02d: begin pre = 2'd0; ent = 9'd66; end  // INCR
      10'h02e: begin pre = 2'd2; ent = 9'd65; end  // LDRN
      10'h02f: begin pre = 2'd0; ent = 9'd75; end  // ACCOP
      10'h030: begin pre = 2'd2; ent = 9'd221; end  // JRX
      10'h031: begin pre = 2'd2; ent = 9'd80; end  // LDRPN
      10'h032: begin pre = 2'd3; ent = 9'd111; end  // LDNA
      10'h033: begin pre = 2'd0; ent = 9'd78; end  // INCRP
      10'h034: begin pre = 2'd1; ent = 9'd70; end  // UNM
      10'h035: begin pre = 2'd1; ent = 9'd70; end  // UNM
      10'h036: begin pre = 2'd1; ent = 9'd58; end  // WRM
      10'h037: begin pre = 2'd0; ent = 9'd75; end  // ACCOP
      10'h038: begin pre = 2'd2; ent = 9'd221; end  // JRX
      10'h039: begin pre = 2'd0; ent = 9'd85; end  // ADDHL
      10'h03a: begin pre = 2'd3; ent = 9'd96; end  // RDA
      10'h03b: begin pre = 2'd0; ent = 9'd78; end  // INCRP
      10'h03c: begin pre = 2'd0; ent = 9'd66; end  // INCR
      10'h03d: begin pre = 2'd0; ent = 9'd66; end  // INCR
      10'h03e: begin pre = 2'd2; ent = 9'd65; end  // LDRN
      10'h03f: begin pre = 2'd0; ent = 9'd75; end  // ACCOP
      10'h040: begin pre = 2'd0; ent = 9'd50; end  // LDRR
      10'h041: begin pre = 2'd0; ent = 9'd50; end  // LDRR
      10'h042: begin pre = 2'd0; ent = 9'd50; end  // LDRR
      10'h043: begin pre = 2'd0; ent = 9'd50; end  // LDRR
      10'h044: begin pre = 2'd0; ent = 9'd50; end  // LDRR
      10'h045: begin pre = 2'd0; ent = 9'd50; end  // LDRR
      10'h046: begin pre = 2'd1; ent = 9'd54; end  // LDRM
      10'h047: begin pre = 2'd0; ent = 9'd50; end  // LDRR
      10'h048: begin pre = 2'd0; ent = 9'd50; end  // LDRR
      10'h049: begin pre = 2'd0; ent = 9'd50; end  // LDRR
      10'h04a: begin pre = 2'd0; ent = 9'd50; end  // LDRR
      10'h04b: begin pre = 2'd0; ent = 9'd50; end  // LDRR
      10'h04c: begin pre = 2'd0; ent = 9'd50; end  // LDRR
      10'h04d: begin pre = 2'd0; ent = 9'd50; end  // LDRR
      10'h04e: begin pre = 2'd1; ent = 9'd54; end  // LDRM
      10'h04f: begin pre = 2'd0; ent = 9'd50; end  // LDRR
      10'h050: begin pre = 2'd0; ent = 9'd50; end  // LDRR
      10'h051: begin pre = 2'd0; ent = 9'd50; end  // LDRR
      10'h052: begin pre = 2'd0; ent = 9'd50; end  // LDRR
      10'h053: begin pre = 2'd0; ent = 9'd50; end  // LDRR
      10'h054: begin pre = 2'd0; ent = 9'd50; end  // LDRR
      10'h055: begin pre = 2'd0; ent = 9'd50; end  // LDRR
      10'h056: begin pre = 2'd1; ent = 9'd54; end  // LDRM
      10'h057: begin pre = 2'd0; ent = 9'd50; end  // LDRR
      10'h058: begin pre = 2'd0; ent = 9'd50; end  // LDRR
      10'h059: begin pre = 2'd0; ent = 9'd50; end  // LDRR
      10'h05a: begin pre = 2'd0; ent = 9'd50; end  // LDRR
      10'h05b: begin pre = 2'd0; ent = 9'd50; end  // LDRR
      10'h05c: begin pre = 2'd0; ent = 9'd50; end  // LDRR
      10'h05d: begin pre = 2'd0; ent = 9'd50; end  // LDRR
      10'h05e: begin pre = 2'd1; ent = 9'd54; end  // LDRM
      10'h05f: begin pre = 2'd0; ent = 9'd50; end  // LDRR
      10'h060: begin pre = 2'd0; ent = 9'd50; end  // LDRR
      10'h061: begin pre = 2'd0; ent = 9'd50; end  // LDRR
      10'h062: begin pre = 2'd0; ent = 9'd50; end  // LDRR
      10'h063: begin pre = 2'd0; ent = 9'd50; end  // LDRR
      10'h064: begin pre = 2'd0; ent = 9'd50; end  // LDRR
      10'h065: begin pre = 2'd0; ent = 9'd50; end  // LDRR
      10'h066: begin pre = 2'd1; ent = 9'd54; end  // LDRM
      10'h067: begin pre = 2'd0; ent = 9'd50; end  // LDRR
      10'h068: begin pre = 2'd0; ent = 9'd50; end  // LDRR
      10'h069: begin pre = 2'd0; ent = 9'd50; end  // LDRR
      10'h06a: begin pre = 2'd0; ent = 9'd50; end  // LDRR
      10'h06b: begin pre = 2'd0; ent = 9'd50; end  // LDRR
      10'h06c: begin pre = 2'd0; ent = 9'd50; end  // LDRR
      10'h06d: begin pre = 2'd0; ent = 9'd50; end  // LDRR
      10'h06e: begin pre = 2'd1; ent = 9'd54; end  // LDRM
      10'h06f: begin pre = 2'd0; ent = 9'd50; end  // LDRR
      10'h070: begin pre = 2'd1; ent = 9'd56; end  // LDMR
      10'h071: begin pre = 2'd1; ent = 9'd56; end  // LDMR
      10'h072: begin pre = 2'd1; ent = 9'd56; end  // LDMR
      10'h073: begin pre = 2'd1; ent = 9'd56; end  // LDMR
      10'h074: begin pre = 2'd1; ent = 9'd56; end  // LDMR
      10'h075: begin pre = 2'd1; ent = 9'd56; end  // LDMR
      10'h076: begin pre = 2'd0; ent = 9'd53; end  // HALT
      10'h077: begin pre = 2'd1; ent = 9'd56; end  // LDMR
      10'h078: begin pre = 2'd0; ent = 9'd50; end  // LDRR
      10'h079: begin pre = 2'd0; ent = 9'd50; end  // LDRR
      10'h07a: begin pre = 2'd0; ent = 9'd50; end  // LDRR
      10'h07b: begin pre = 2'd0; ent = 9'd50; end  // LDRR
      10'h07c: begin pre = 2'd0; ent = 9'd50; end  // LDRR
      10'h07d: begin pre = 2'd0; ent = 9'd50; end  // LDRR
      10'h07e: begin pre = 2'd1; ent = 9'd54; end  // LDRM
      10'h07f: begin pre = 2'd0; ent = 9'd50; end  // LDRR
      10'h080: begin pre = 2'd0; ent = 9'd59; end  // ALUR
      10'h081: begin pre = 2'd0; ent = 9'd59; end  // ALUR
      10'h082: begin pre = 2'd0; ent = 9'd59; end  // ALUR
      10'h083: begin pre = 2'd0; ent = 9'd59; end  // ALUR
      10'h084: begin pre = 2'd0; ent = 9'd59; end  // ALUR
      10'h085: begin pre = 2'd0; ent = 9'd59; end  // ALUR
      10'h086: begin pre = 2'd1; ent = 9'd62; end  // ALUM
      10'h087: begin pre = 2'd0; ent = 9'd59; end  // ALUR
      10'h088: begin pre = 2'd0; ent = 9'd59; end  // ALUR
      10'h089: begin pre = 2'd0; ent = 9'd59; end  // ALUR
      10'h08a: begin pre = 2'd0; ent = 9'd59; end  // ALUR
      10'h08b: begin pre = 2'd0; ent = 9'd59; end  // ALUR
      10'h08c: begin pre = 2'd0; ent = 9'd59; end  // ALUR
      10'h08d: begin pre = 2'd0; ent = 9'd59; end  // ALUR
      10'h08e: begin pre = 2'd1; ent = 9'd62; end  // ALUM
      10'h08f: begin pre = 2'd0; ent = 9'd59; end  // ALUR
      10'h090: begin pre = 2'd0; ent = 9'd59; end  // ALUR
      10'h091: begin pre = 2'd0; ent = 9'd59; end  // ALUR
      10'h092: begin pre = 2'd0; ent = 9'd59; end  // ALUR
      10'h093: begin pre = 2'd0; ent = 9'd59; end  // ALUR
      10'h094: begin pre = 2'd0; ent = 9'd59; end  // ALUR
      10'h095: begin pre = 2'd0; ent = 9'd59; end  // ALUR
      10'h096: begin pre = 2'd1; ent = 9'd62; end  // ALUM
      10'h097: begin pre = 2'd0; ent = 9'd59; end  // ALUR
      10'h098: begin pre = 2'd0; ent = 9'd59; end  // ALUR
      10'h099: begin pre = 2'd0; ent = 9'd59; end  // ALUR
      10'h09a: begin pre = 2'd0; ent = 9'd59; end  // ALUR
      10'h09b: begin pre = 2'd0; ent = 9'd59; end  // ALUR
      10'h09c: begin pre = 2'd0; ent = 9'd59; end  // ALUR
      10'h09d: begin pre = 2'd0; ent = 9'd59; end  // ALUR
      10'h09e: begin pre = 2'd1; ent = 9'd62; end  // ALUM
      10'h09f: begin pre = 2'd0; ent = 9'd59; end  // ALUR
      10'h0a0: begin pre = 2'd0; ent = 9'd59; end  // ALUR
      10'h0a1: begin pre = 2'd0; ent = 9'd59; end  // ALUR
      10'h0a2: begin pre = 2'd0; ent = 9'd59; end  // ALUR
      10'h0a3: begin pre = 2'd0; ent = 9'd59; end  // ALUR
      10'h0a4: begin pre = 2'd0; ent = 9'd59; end  // ALUR
      10'h0a5: begin pre = 2'd0; ent = 9'd59; end  // ALUR
      10'h0a6: begin pre = 2'd1; ent = 9'd62; end  // ALUM
      10'h0a7: begin pre = 2'd0; ent = 9'd59; end  // ALUR
      10'h0a8: begin pre = 2'd0; ent = 9'd59; end  // ALUR
      10'h0a9: begin pre = 2'd0; ent = 9'd59; end  // ALUR
      10'h0aa: begin pre = 2'd0; ent = 9'd59; end  // ALUR
      10'h0ab: begin pre = 2'd0; ent = 9'd59; end  // ALUR
      10'h0ac: begin pre = 2'd0; ent = 9'd59; end  // ALUR
      10'h0ad: begin pre = 2'd0; ent = 9'd59; end  // ALUR
      10'h0ae: begin pre = 2'd1; ent = 9'd62; end  // ALUM
      10'h0af: begin pre = 2'd0; ent = 9'd59; end  // ALUR
      10'h0b0: begin pre = 2'd0; ent = 9'd59; end  // ALUR
      10'h0b1: begin pre = 2'd0; ent = 9'd59; end  // ALUR
      10'h0b2: begin pre = 2'd0; ent = 9'd59; end  // ALUR
      10'h0b3: begin pre = 2'd0; ent = 9'd59; end  // ALUR
      10'h0b4: begin pre = 2'd0; ent = 9'd59; end  // ALUR
      10'h0b5: begin pre = 2'd0; ent = 9'd59; end  // ALUR
      10'h0b6: begin pre = 2'd1; ent = 9'd62; end  // ALUM
      10'h0b7: begin pre = 2'd0; ent = 9'd59; end  // ALUR
      10'h0b8: begin pre = 2'd0; ent = 9'd59; end  // ALUR
      10'h0b9: begin pre = 2'd0; ent = 9'd59; end  // ALUR
      10'h0ba: begin pre = 2'd0; ent = 9'd59; end  // ALUR
      10'h0bb: begin pre = 2'd0; ent = 9'd59; end  // ALUR
      10'h0bc: begin pre = 2'd0; ent = 9'd59; end  // ALUR
      10'h0bd: begin pre = 2'd0; ent = 9'd59; end  // ALUR
      10'h0be: begin pre = 2'd1; ent = 9'd62; end  // ALUM
      10'h0bf: begin pre = 2'd0; ent = 9'd59; end  // ALUR
      10'h0c0: begin pre = 2'd0; ent = 9'd135; end  // RETCC
      10'h0c1: begin pre = 2'd0; ent = 9'd149; end  // POP
      10'h0c2: begin pre = 2'd3; ent = 9'd113; end  // JPCC
      10'h0c3: begin pre = 2'd3; ent = 9'd113; end  // JPCC
      10'h0c4: begin pre = 2'd3; ent = 9'd115; end  // CALLCC
      10'h0c5: begin pre = 2'd0; ent = 9'd156; end  // PUSH
      10'h0c6: begin pre = 2'd2; ent = 9'd64; end  // ALUN
      10'h0c7: begin pre = 2'd0; ent = 9'd128; end  // RSTP
      10'h0c8: begin pre = 2'd0; ent = 9'd135; end  // RETCC
      10'h0c9: begin pre = 2'd0; ent = 9'd137; end  // RET
      10'h0ca: begin pre = 2'd3; ent = 9'd113; end  // JPCC
      10'h0cb: begin pre = 2'd0; ent = 9'd20; end  // T1W
      10'h0cc: begin pre = 2'd3; ent = 9'd115; end  // CALLCC
      10'h0cd: begin pre = 2'd3; ent = 9'd115; end  // CALLCC
      10'h0ce: begin pre = 2'd2; ent = 9'd64; end  // ALUN
      10'h0cf: begin pre = 2'd0; ent = 9'd128; end  // RSTP
      10'h0d0: begin pre = 2'd0; ent = 9'd135; end  // RETCC
      10'h0d1: begin pre = 2'd0; ent = 9'd149; end  // POP
      10'h0d2: begin pre = 2'd3; ent = 9'd113; end  // JPCC
      10'h0d3: begin pre = 2'd0; ent = 9'd172; end  // OUTNA
      10'h0d4: begin pre = 2'd3; ent = 9'd115; end  // CALLCC
      10'h0d5: begin pre = 2'd0; ent = 9'd156; end  // PUSH
      10'h0d6: begin pre = 2'd2; ent = 9'd64; end  // ALUN
      10'h0d7: begin pre = 2'd0; ent = 9'd128; end  // RSTP
      10'h0d8: begin pre = 2'd0; ent = 9'd135; end  // RETCC
      10'h0d9: begin pre = 2'd0; ent = 9'd165; end  // EXX
      10'h0da: begin pre = 2'd3; ent = 9'd113; end  // JPCC
      10'h0db: begin pre = 2'd0; ent = 9'd182; end  // INAN
      10'h0dc: begin pre = 2'd3; ent = 9'd115; end  // CALLCC
      10'h0dd: begin pre = 2'd0; ent = 9'd20; end  // T1W
      10'h0de: begin pre = 2'd2; ent = 9'd64; end  // ALUN
      10'h0df: begin pre = 2'd0; ent = 9'd128; end  // RSTP
      10'h0e0: begin pre = 2'd0; ent = 9'd135; end  // RETCC
      10'h0e1: begin pre = 2'd0; ent = 9'd149; end  // POP
      10'h0e2: begin pre = 2'd3; ent = 9'd113; end  // JPCC
      10'h0e3: begin pre = 2'd0; ent = 9'd191; end  // EXSP
      10'h0e4: begin pre = 2'd3; ent = 9'd115; end  // CALLCC
      10'h0e5: begin pre = 2'd0; ent = 9'd156; end  // PUSH
      10'h0e6: begin pre = 2'd2; ent = 9'd64; end  // ALUN
      10'h0e7: begin pre = 2'd0; ent = 9'd128; end  // RSTP
      10'h0e8: begin pre = 2'd0; ent = 9'd135; end  // RETCC
      10'h0e9: begin pre = 2'd0; ent = 9'd168; end  // JPHL
      10'h0ea: begin pre = 2'd3; ent = 9'd113; end  // JPCC
      10'h0eb: begin pre = 2'd0; ent = 9'd166; end  // EXDH
      10'h0ec: begin pre = 2'd3; ent = 9'd115; end  // CALLCC
      10'h0ed: begin pre = 2'd0; ent = 9'd20; end  // T1W
      10'h0ee: begin pre = 2'd2; ent = 9'd64; end  // ALUN
      10'h0ef: begin pre = 2'd0; ent = 9'd128; end  // RSTP
      10'h0f0: begin pre = 2'd0; ent = 9'd135; end  // RETCC
      10'h0f1: begin pre = 2'd0; ent = 9'd149; end  // POP
      10'h0f2: begin pre = 2'd3; ent = 9'd113; end  // JPCC
      10'h0f3: begin pre = 2'd0; ent = 9'd167; end  // DI
      10'h0f4: begin pre = 2'd3; ent = 9'd115; end  // CALLCC
      10'h0f5: begin pre = 2'd0; ent = 9'd156; end  // PUSH
      10'h0f6: begin pre = 2'd2; ent = 9'd64; end  // ALUN
      10'h0f7: begin pre = 2'd0; ent = 9'd128; end  // RSTP
      10'h0f8: begin pre = 2'd0; ent = 9'd135; end  // RETCC
      10'h0f9: begin pre = 2'd0; ent = 9'd170; end  // LDSPHL
      10'h0fa: begin pre = 2'd3; ent = 9'd113; end  // JPCC
      10'h0fb: begin pre = 2'd0; ent = 9'd20; end  // T1W
      10'h0fc: begin pre = 2'd3; ent = 9'd115; end  // CALLCC
      10'h0fd: begin pre = 2'd0; ent = 9'd20; end  // T1W
      10'h0fe: begin pre = 2'd2; ent = 9'd64; end  // ALUN
      10'h0ff: begin pre = 2'd0; ent = 9'd128; end  // RSTP
      10'h100: begin pre = 2'd0; ent = 9'd69; end  // CBR
      10'h101: begin pre = 2'd0; ent = 9'd69; end  // CBR
      10'h102: begin pre = 2'd0; ent = 9'd69; end  // CBR
      10'h103: begin pre = 2'd0; ent = 9'd69; end  // CBR
      10'h104: begin pre = 2'd0; ent = 9'd69; end  // CBR
      10'h105: begin pre = 2'd0; ent = 9'd69; end  // CBR
      10'h106: begin pre = 2'd1; ent = 9'd70; end  // UNM
      10'h107: begin pre = 2'd0; ent = 9'd69; end  // CBR
      10'h108: begin pre = 2'd0; ent = 9'd69; end  // CBR
      10'h109: begin pre = 2'd0; ent = 9'd69; end  // CBR
      10'h10a: begin pre = 2'd0; ent = 9'd69; end  // CBR
      10'h10b: begin pre = 2'd0; ent = 9'd69; end  // CBR
      10'h10c: begin pre = 2'd0; ent = 9'd69; end  // CBR
      10'h10d: begin pre = 2'd0; ent = 9'd69; end  // CBR
      10'h10e: begin pre = 2'd1; ent = 9'd70; end  // UNM
      10'h10f: begin pre = 2'd0; ent = 9'd69; end  // CBR
      10'h110: begin pre = 2'd0; ent = 9'd69; end  // CBR
      10'h111: begin pre = 2'd0; ent = 9'd69; end  // CBR
      10'h112: begin pre = 2'd0; ent = 9'd69; end  // CBR
      10'h113: begin pre = 2'd0; ent = 9'd69; end  // CBR
      10'h114: begin pre = 2'd0; ent = 9'd69; end  // CBR
      10'h115: begin pre = 2'd0; ent = 9'd69; end  // CBR
      10'h116: begin pre = 2'd1; ent = 9'd70; end  // UNM
      10'h117: begin pre = 2'd0; ent = 9'd69; end  // CBR
      10'h118: begin pre = 2'd0; ent = 9'd69; end  // CBR
      10'h119: begin pre = 2'd0; ent = 9'd69; end  // CBR
      10'h11a: begin pre = 2'd0; ent = 9'd69; end  // CBR
      10'h11b: begin pre = 2'd0; ent = 9'd69; end  // CBR
      10'h11c: begin pre = 2'd0; ent = 9'd69; end  // CBR
      10'h11d: begin pre = 2'd0; ent = 9'd69; end  // CBR
      10'h11e: begin pre = 2'd1; ent = 9'd70; end  // UNM
      10'h11f: begin pre = 2'd0; ent = 9'd69; end  // CBR
      10'h120: begin pre = 2'd0; ent = 9'd69; end  // CBR
      10'h121: begin pre = 2'd0; ent = 9'd69; end  // CBR
      10'h122: begin pre = 2'd0; ent = 9'd69; end  // CBR
      10'h123: begin pre = 2'd0; ent = 9'd69; end  // CBR
      10'h124: begin pre = 2'd0; ent = 9'd69; end  // CBR
      10'h125: begin pre = 2'd0; ent = 9'd69; end  // CBR
      10'h126: begin pre = 2'd1; ent = 9'd70; end  // UNM
      10'h127: begin pre = 2'd0; ent = 9'd69; end  // CBR
      10'h128: begin pre = 2'd0; ent = 9'd69; end  // CBR
      10'h129: begin pre = 2'd0; ent = 9'd69; end  // CBR
      10'h12a: begin pre = 2'd0; ent = 9'd69; end  // CBR
      10'h12b: begin pre = 2'd0; ent = 9'd69; end  // CBR
      10'h12c: begin pre = 2'd0; ent = 9'd69; end  // CBR
      10'h12d: begin pre = 2'd0; ent = 9'd69; end  // CBR
      10'h12e: begin pre = 2'd1; ent = 9'd70; end  // UNM
      10'h12f: begin pre = 2'd0; ent = 9'd69; end  // CBR
      10'h130: begin pre = 2'd0; ent = 9'd69; end  // CBR
      10'h131: begin pre = 2'd0; ent = 9'd69; end  // CBR
      10'h132: begin pre = 2'd0; ent = 9'd69; end  // CBR
      10'h133: begin pre = 2'd0; ent = 9'd69; end  // CBR
      10'h134: begin pre = 2'd0; ent = 9'd69; end  // CBR
      10'h135: begin pre = 2'd0; ent = 9'd69; end  // CBR
      10'h136: begin pre = 2'd1; ent = 9'd70; end  // UNM
      10'h137: begin pre = 2'd0; ent = 9'd69; end  // CBR
      10'h138: begin pre = 2'd0; ent = 9'd69; end  // CBR
      10'h139: begin pre = 2'd0; ent = 9'd69; end  // CBR
      10'h13a: begin pre = 2'd0; ent = 9'd69; end  // CBR
      10'h13b: begin pre = 2'd0; ent = 9'd69; end  // CBR
      10'h13c: begin pre = 2'd0; ent = 9'd69; end  // CBR
      10'h13d: begin pre = 2'd0; ent = 9'd69; end  // CBR
      10'h13e: begin pre = 2'd1; ent = 9'd70; end  // UNM
      10'h13f: begin pre = 2'd0; ent = 9'd69; end  // CBR
      10'h140: begin pre = 2'd0; ent = 9'd69; end  // CBR
      10'h141: begin pre = 2'd0; ent = 9'd69; end  // CBR
      10'h142: begin pre = 2'd0; ent = 9'd69; end  // CBR
      10'h143: begin pre = 2'd0; ent = 9'd69; end  // CBR
      10'h144: begin pre = 2'd0; ent = 9'd69; end  // CBR
      10'h145: begin pre = 2'd0; ent = 9'd69; end  // CBR
      10'h146: begin pre = 2'd1; ent = 9'd73; end  // BITM
      10'h147: begin pre = 2'd0; ent = 9'd69; end  // CBR
      10'h148: begin pre = 2'd0; ent = 9'd69; end  // CBR
      10'h149: begin pre = 2'd0; ent = 9'd69; end  // CBR
      10'h14a: begin pre = 2'd0; ent = 9'd69; end  // CBR
      10'h14b: begin pre = 2'd0; ent = 9'd69; end  // CBR
      10'h14c: begin pre = 2'd0; ent = 9'd69; end  // CBR
      10'h14d: begin pre = 2'd0; ent = 9'd69; end  // CBR
      10'h14e: begin pre = 2'd1; ent = 9'd73; end  // BITM
      10'h14f: begin pre = 2'd0; ent = 9'd69; end  // CBR
      10'h150: begin pre = 2'd0; ent = 9'd69; end  // CBR
      10'h151: begin pre = 2'd0; ent = 9'd69; end  // CBR
      10'h152: begin pre = 2'd0; ent = 9'd69; end  // CBR
      10'h153: begin pre = 2'd0; ent = 9'd69; end  // CBR
      10'h154: begin pre = 2'd0; ent = 9'd69; end  // CBR
      10'h155: begin pre = 2'd0; ent = 9'd69; end  // CBR
      10'h156: begin pre = 2'd1; ent = 9'd73; end  // BITM
      10'h157: begin pre = 2'd0; ent = 9'd69; end  // CBR
      10'h158: begin pre = 2'd0; ent = 9'd69; end  // CBR
      10'h159: begin pre = 2'd0; ent = 9'd69; end  // CBR
      10'h15a: begin pre = 2'd0; ent = 9'd69; end  // CBR
      10'h15b: begin pre = 2'd0; ent = 9'd69; end  // CBR
      10'h15c: begin pre = 2'd0; ent = 9'd69; end  // CBR
      10'h15d: begin pre = 2'd0; ent = 9'd69; end  // CBR
      10'h15e: begin pre = 2'd1; ent = 9'd73; end  // BITM
      10'h15f: begin pre = 2'd0; ent = 9'd69; end  // CBR
      10'h160: begin pre = 2'd0; ent = 9'd69; end  // CBR
      10'h161: begin pre = 2'd0; ent = 9'd69; end  // CBR
      10'h162: begin pre = 2'd0; ent = 9'd69; end  // CBR
      10'h163: begin pre = 2'd0; ent = 9'd69; end  // CBR
      10'h164: begin pre = 2'd0; ent = 9'd69; end  // CBR
      10'h165: begin pre = 2'd0; ent = 9'd69; end  // CBR
      10'h166: begin pre = 2'd1; ent = 9'd73; end  // BITM
      10'h167: begin pre = 2'd0; ent = 9'd69; end  // CBR
      10'h168: begin pre = 2'd0; ent = 9'd69; end  // CBR
      10'h169: begin pre = 2'd0; ent = 9'd69; end  // CBR
      10'h16a: begin pre = 2'd0; ent = 9'd69; end  // CBR
      10'h16b: begin pre = 2'd0; ent = 9'd69; end  // CBR
      10'h16c: begin pre = 2'd0; ent = 9'd69; end  // CBR
      10'h16d: begin pre = 2'd0; ent = 9'd69; end  // CBR
      10'h16e: begin pre = 2'd1; ent = 9'd73; end  // BITM
      10'h16f: begin pre = 2'd0; ent = 9'd69; end  // CBR
      10'h170: begin pre = 2'd0; ent = 9'd69; end  // CBR
      10'h171: begin pre = 2'd0; ent = 9'd69; end  // CBR
      10'h172: begin pre = 2'd0; ent = 9'd69; end  // CBR
      10'h173: begin pre = 2'd0; ent = 9'd69; end  // CBR
      10'h174: begin pre = 2'd0; ent = 9'd69; end  // CBR
      10'h175: begin pre = 2'd0; ent = 9'd69; end  // CBR
      10'h176: begin pre = 2'd1; ent = 9'd73; end  // BITM
      10'h177: begin pre = 2'd0; ent = 9'd69; end  // CBR
      10'h178: begin pre = 2'd0; ent = 9'd69; end  // CBR
      10'h179: begin pre = 2'd0; ent = 9'd69; end  // CBR
      10'h17a: begin pre = 2'd0; ent = 9'd69; end  // CBR
      10'h17b: begin pre = 2'd0; ent = 9'd69; end  // CBR
      10'h17c: begin pre = 2'd0; ent = 9'd69; end  // CBR
      10'h17d: begin pre = 2'd0; ent = 9'd69; end  // CBR
      10'h17e: begin pre = 2'd1; ent = 9'd73; end  // BITM
      10'h17f: begin pre = 2'd0; ent = 9'd69; end  // CBR
      10'h180: begin pre = 2'd0; ent = 9'd69; end  // CBR
      10'h181: begin pre = 2'd0; ent = 9'd69; end  // CBR
      10'h182: begin pre = 2'd0; ent = 9'd69; end  // CBR
      10'h183: begin pre = 2'd0; ent = 9'd69; end  // CBR
      10'h184: begin pre = 2'd0; ent = 9'd69; end  // CBR
      10'h185: begin pre = 2'd0; ent = 9'd69; end  // CBR
      10'h186: begin pre = 2'd1; ent = 9'd70; end  // UNM
      10'h187: begin pre = 2'd0; ent = 9'd69; end  // CBR
      10'h188: begin pre = 2'd0; ent = 9'd69; end  // CBR
      10'h189: begin pre = 2'd0; ent = 9'd69; end  // CBR
      10'h18a: begin pre = 2'd0; ent = 9'd69; end  // CBR
      10'h18b: begin pre = 2'd0; ent = 9'd69; end  // CBR
      10'h18c: begin pre = 2'd0; ent = 9'd69; end  // CBR
      10'h18d: begin pre = 2'd0; ent = 9'd69; end  // CBR
      10'h18e: begin pre = 2'd1; ent = 9'd70; end  // UNM
      10'h18f: begin pre = 2'd0; ent = 9'd69; end  // CBR
      10'h190: begin pre = 2'd0; ent = 9'd69; end  // CBR
      10'h191: begin pre = 2'd0; ent = 9'd69; end  // CBR
      10'h192: begin pre = 2'd0; ent = 9'd69; end  // CBR
      10'h193: begin pre = 2'd0; ent = 9'd69; end  // CBR
      10'h194: begin pre = 2'd0; ent = 9'd69; end  // CBR
      10'h195: begin pre = 2'd0; ent = 9'd69; end  // CBR
      10'h196: begin pre = 2'd1; ent = 9'd70; end  // UNM
      10'h197: begin pre = 2'd0; ent = 9'd69; end  // CBR
      10'h198: begin pre = 2'd0; ent = 9'd69; end  // CBR
      10'h199: begin pre = 2'd0; ent = 9'd69; end  // CBR
      10'h19a: begin pre = 2'd0; ent = 9'd69; end  // CBR
      10'h19b: begin pre = 2'd0; ent = 9'd69; end  // CBR
      10'h19c: begin pre = 2'd0; ent = 9'd69; end  // CBR
      10'h19d: begin pre = 2'd0; ent = 9'd69; end  // CBR
      10'h19e: begin pre = 2'd1; ent = 9'd70; end  // UNM
      10'h19f: begin pre = 2'd0; ent = 9'd69; end  // CBR
      10'h1a0: begin pre = 2'd0; ent = 9'd69; end  // CBR
      10'h1a1: begin pre = 2'd0; ent = 9'd69; end  // CBR
      10'h1a2: begin pre = 2'd0; ent = 9'd69; end  // CBR
      10'h1a3: begin pre = 2'd0; ent = 9'd69; end  // CBR
      10'h1a4: begin pre = 2'd0; ent = 9'd69; end  // CBR
      10'h1a5: begin pre = 2'd0; ent = 9'd69; end  // CBR
      10'h1a6: begin pre = 2'd1; ent = 9'd70; end  // UNM
      10'h1a7: begin pre = 2'd0; ent = 9'd69; end  // CBR
      10'h1a8: begin pre = 2'd0; ent = 9'd69; end  // CBR
      10'h1a9: begin pre = 2'd0; ent = 9'd69; end  // CBR
      10'h1aa: begin pre = 2'd0; ent = 9'd69; end  // CBR
      10'h1ab: begin pre = 2'd0; ent = 9'd69; end  // CBR
      10'h1ac: begin pre = 2'd0; ent = 9'd69; end  // CBR
      10'h1ad: begin pre = 2'd0; ent = 9'd69; end  // CBR
      10'h1ae: begin pre = 2'd1; ent = 9'd70; end  // UNM
      10'h1af: begin pre = 2'd0; ent = 9'd69; end  // CBR
      10'h1b0: begin pre = 2'd0; ent = 9'd69; end  // CBR
      10'h1b1: begin pre = 2'd0; ent = 9'd69; end  // CBR
      10'h1b2: begin pre = 2'd0; ent = 9'd69; end  // CBR
      10'h1b3: begin pre = 2'd0; ent = 9'd69; end  // CBR
      10'h1b4: begin pre = 2'd0; ent = 9'd69; end  // CBR
      10'h1b5: begin pre = 2'd0; ent = 9'd69; end  // CBR
      10'h1b6: begin pre = 2'd1; ent = 9'd70; end  // UNM
      10'h1b7: begin pre = 2'd0; ent = 9'd69; end  // CBR
      10'h1b8: begin pre = 2'd0; ent = 9'd69; end  // CBR
      10'h1b9: begin pre = 2'd0; ent = 9'd69; end  // CBR
      10'h1ba: begin pre = 2'd0; ent = 9'd69; end  // CBR
      10'h1bb: begin pre = 2'd0; ent = 9'd69; end  // CBR
      10'h1bc: begin pre = 2'd0; ent = 9'd69; end  // CBR
      10'h1bd: begin pre = 2'd0; ent = 9'd69; end  // CBR
      10'h1be: begin pre = 2'd1; ent = 9'd70; end  // UNM
      10'h1bf: begin pre = 2'd0; ent = 9'd69; end  // CBR
      10'h1c0: begin pre = 2'd0; ent = 9'd69; end  // CBR
      10'h1c1: begin pre = 2'd0; ent = 9'd69; end  // CBR
      10'h1c2: begin pre = 2'd0; ent = 9'd69; end  // CBR
      10'h1c3: begin pre = 2'd0; ent = 9'd69; end  // CBR
      10'h1c4: begin pre = 2'd0; ent = 9'd69; end  // CBR
      10'h1c5: begin pre = 2'd0; ent = 9'd69; end  // CBR
      10'h1c6: begin pre = 2'd1; ent = 9'd70; end  // UNM
      10'h1c7: begin pre = 2'd0; ent = 9'd69; end  // CBR
      10'h1c8: begin pre = 2'd0; ent = 9'd69; end  // CBR
      10'h1c9: begin pre = 2'd0; ent = 9'd69; end  // CBR
      10'h1ca: begin pre = 2'd0; ent = 9'd69; end  // CBR
      10'h1cb: begin pre = 2'd0; ent = 9'd69; end  // CBR
      10'h1cc: begin pre = 2'd0; ent = 9'd69; end  // CBR
      10'h1cd: begin pre = 2'd0; ent = 9'd69; end  // CBR
      10'h1ce: begin pre = 2'd1; ent = 9'd70; end  // UNM
      10'h1cf: begin pre = 2'd0; ent = 9'd69; end  // CBR
      10'h1d0: begin pre = 2'd0; ent = 9'd69; end  // CBR
      10'h1d1: begin pre = 2'd0; ent = 9'd69; end  // CBR
      10'h1d2: begin pre = 2'd0; ent = 9'd69; end  // CBR
      10'h1d3: begin pre = 2'd0; ent = 9'd69; end  // CBR
      10'h1d4: begin pre = 2'd0; ent = 9'd69; end  // CBR
      10'h1d5: begin pre = 2'd0; ent = 9'd69; end  // CBR
      10'h1d6: begin pre = 2'd1; ent = 9'd70; end  // UNM
      10'h1d7: begin pre = 2'd0; ent = 9'd69; end  // CBR
      10'h1d8: begin pre = 2'd0; ent = 9'd69; end  // CBR
      10'h1d9: begin pre = 2'd0; ent = 9'd69; end  // CBR
      10'h1da: begin pre = 2'd0; ent = 9'd69; end  // CBR
      10'h1db: begin pre = 2'd0; ent = 9'd69; end  // CBR
      10'h1dc: begin pre = 2'd0; ent = 9'd69; end  // CBR
      10'h1dd: begin pre = 2'd0; ent = 9'd69; end  // CBR
      10'h1de: begin pre = 2'd1; ent = 9'd70; end  // UNM
      10'h1df: begin pre = 2'd0; ent = 9'd69; end  // CBR
      10'h1e0: begin pre = 2'd0; ent = 9'd69; end  // CBR
      10'h1e1: begin pre = 2'd0; ent = 9'd69; end  // CBR
      10'h1e2: begin pre = 2'd0; ent = 9'd69; end  // CBR
      10'h1e3: begin pre = 2'd0; ent = 9'd69; end  // CBR
      10'h1e4: begin pre = 2'd0; ent = 9'd69; end  // CBR
      10'h1e5: begin pre = 2'd0; ent = 9'd69; end  // CBR
      10'h1e6: begin pre = 2'd1; ent = 9'd70; end  // UNM
      10'h1e7: begin pre = 2'd0; ent = 9'd69; end  // CBR
      10'h1e8: begin pre = 2'd0; ent = 9'd69; end  // CBR
      10'h1e9: begin pre = 2'd0; ent = 9'd69; end  // CBR
      10'h1ea: begin pre = 2'd0; ent = 9'd69; end  // CBR
      10'h1eb: begin pre = 2'd0; ent = 9'd69; end  // CBR
      10'h1ec: begin pre = 2'd0; ent = 9'd69; end  // CBR
      10'h1ed: begin pre = 2'd0; ent = 9'd69; end  // CBR
      10'h1ee: begin pre = 2'd1; ent = 9'd70; end  // UNM
      10'h1ef: begin pre = 2'd0; ent = 9'd69; end  // CBR
      10'h1f0: begin pre = 2'd0; ent = 9'd69; end  // CBR
      10'h1f1: begin pre = 2'd0; ent = 9'd69; end  // CBR
      10'h1f2: begin pre = 2'd0; ent = 9'd69; end  // CBR
      10'h1f3: begin pre = 2'd0; ent = 9'd69; end  // CBR
      10'h1f4: begin pre = 2'd0; ent = 9'd69; end  // CBR
      10'h1f5: begin pre = 2'd0; ent = 9'd69; end  // CBR
      10'h1f6: begin pre = 2'd1; ent = 9'd70; end  // UNM
      10'h1f7: begin pre = 2'd0; ent = 9'd69; end  // CBR
      10'h1f8: begin pre = 2'd0; ent = 9'd69; end  // CBR
      10'h1f9: begin pre = 2'd0; ent = 9'd69; end  // CBR
      10'h1fa: begin pre = 2'd0; ent = 9'd69; end  // CBR
      10'h1fb: begin pre = 2'd0; ent = 9'd69; end  // CBR
      10'h1fc: begin pre = 2'd0; ent = 9'd69; end  // CBR
      10'h1fd: begin pre = 2'd0; ent = 9'd69; end  // CBR
      10'h1fe: begin pre = 2'd1; ent = 9'd70; end  // UNM
      10'h1ff: begin pre = 2'd0; ent = 9'd69; end  // CBR
      10'h200: begin pre = 2'd0; ent = 9'd20; end  // T1W
      10'h201: begin pre = 2'd0; ent = 9'd20; end  // T1W
      10'h202: begin pre = 2'd0; ent = 9'd20; end  // T1W
      10'h203: begin pre = 2'd0; ent = 9'd20; end  // T1W
      10'h204: begin pre = 2'd0; ent = 9'd20; end  // T1W
      10'h205: begin pre = 2'd0; ent = 9'd20; end  // T1W
      10'h206: begin pre = 2'd0; ent = 9'd20; end  // T1W
      10'h207: begin pre = 2'd0; ent = 9'd20; end  // T1W
      10'h208: begin pre = 2'd0; ent = 9'd20; end  // T1W
      10'h209: begin pre = 2'd0; ent = 9'd20; end  // T1W
      10'h20a: begin pre = 2'd0; ent = 9'd20; end  // T1W
      10'h20b: begin pre = 2'd0; ent = 9'd20; end  // T1W
      10'h20c: begin pre = 2'd0; ent = 9'd20; end  // T1W
      10'h20d: begin pre = 2'd0; ent = 9'd20; end  // T1W
      10'h20e: begin pre = 2'd0; ent = 9'd20; end  // T1W
      10'h20f: begin pre = 2'd0; ent = 9'd20; end  // T1W
      10'h210: begin pre = 2'd0; ent = 9'd20; end  // T1W
      10'h211: begin pre = 2'd0; ent = 9'd20; end  // T1W
      10'h212: begin pre = 2'd0; ent = 9'd20; end  // T1W
      10'h213: begin pre = 2'd0; ent = 9'd20; end  // T1W
      10'h214: begin pre = 2'd0; ent = 9'd20; end  // T1W
      10'h215: begin pre = 2'd0; ent = 9'd20; end  // T1W
      10'h216: begin pre = 2'd0; ent = 9'd20; end  // T1W
      10'h217: begin pre = 2'd0; ent = 9'd20; end  // T1W
      10'h218: begin pre = 2'd0; ent = 9'd20; end  // T1W
      10'h219: begin pre = 2'd0; ent = 9'd20; end  // T1W
      10'h21a: begin pre = 2'd0; ent = 9'd20; end  // T1W
      10'h21b: begin pre = 2'd0; ent = 9'd20; end  // T1W
      10'h21c: begin pre = 2'd0; ent = 9'd20; end  // T1W
      10'h21d: begin pre = 2'd0; ent = 9'd20; end  // T1W
      10'h21e: begin pre = 2'd0; ent = 9'd20; end  // T1W
      10'h21f: begin pre = 2'd0; ent = 9'd20; end  // T1W
      10'h220: begin pre = 2'd0; ent = 9'd20; end  // T1W
      10'h221: begin pre = 2'd0; ent = 9'd20; end  // T1W
      10'h222: begin pre = 2'd0; ent = 9'd20; end  // T1W
      10'h223: begin pre = 2'd0; ent = 9'd20; end  // T1W
      10'h224: begin pre = 2'd0; ent = 9'd20; end  // T1W
      10'h225: begin pre = 2'd0; ent = 9'd20; end  // T1W
      10'h226: begin pre = 2'd0; ent = 9'd20; end  // T1W
      10'h227: begin pre = 2'd0; ent = 9'd20; end  // T1W
      10'h228: begin pre = 2'd0; ent = 9'd20; end  // T1W
      10'h229: begin pre = 2'd0; ent = 9'd20; end  // T1W
      10'h22a: begin pre = 2'd0; ent = 9'd20; end  // T1W
      10'h22b: begin pre = 2'd0; ent = 9'd20; end  // T1W
      10'h22c: begin pre = 2'd0; ent = 9'd20; end  // T1W
      10'h22d: begin pre = 2'd0; ent = 9'd20; end  // T1W
      10'h22e: begin pre = 2'd0; ent = 9'd20; end  // T1W
      10'h22f: begin pre = 2'd0; ent = 9'd20; end  // T1W
      10'h230: begin pre = 2'd0; ent = 9'd20; end  // T1W
      10'h231: begin pre = 2'd0; ent = 9'd20; end  // T1W
      10'h232: begin pre = 2'd0; ent = 9'd20; end  // T1W
      10'h233: begin pre = 2'd0; ent = 9'd20; end  // T1W
      10'h234: begin pre = 2'd0; ent = 9'd20; end  // T1W
      10'h235: begin pre = 2'd0; ent = 9'd20; end  // T1W
      10'h236: begin pre = 2'd0; ent = 9'd20; end  // T1W
      10'h237: begin pre = 2'd0; ent = 9'd20; end  // T1W
      10'h238: begin pre = 2'd0; ent = 9'd20; end  // T1W
      10'h239: begin pre = 2'd0; ent = 9'd20; end  // T1W
      10'h23a: begin pre = 2'd0; ent = 9'd20; end  // T1W
      10'h23b: begin pre = 2'd0; ent = 9'd20; end  // T1W
      10'h23c: begin pre = 2'd0; ent = 9'd20; end  // T1W
      10'h23d: begin pre = 2'd0; ent = 9'd20; end  // T1W
      10'h23e: begin pre = 2'd0; ent = 9'd20; end  // T1W
      10'h23f: begin pre = 2'd0; ent = 9'd20; end  // T1W
      10'h240: begin pre = 2'd0; ent = 9'd224; end  // INRC
      10'h241: begin pre = 2'd0; ent = 9'd229; end  // OUTCR
      10'h242: begin pre = 2'd0; ent = 9'd85; end  // ADDHL
      10'h243: begin pre = 2'd3; ent = 9'd98; end  // LDNRP
      10'h244: begin pre = 2'd0; ent = 9'd75; end  // ACCOP
      10'h245: begin pre = 2'd0; ent = 9'd148; end  // RETN
      10'h246: begin pre = 2'd0; ent = 9'd232; end  // IM
      10'h247: begin pre = 2'd0; ent = 9'd233; end  // LDIA
      10'h248: begin pre = 2'd0; ent = 9'd224; end  // INRC
      10'h249: begin pre = 2'd0; ent = 9'd229; end  // OUTCR
      10'h24a: begin pre = 2'd0; ent = 9'd85; end  // ADDHL
      10'h24b: begin pre = 2'd3; ent = 9'd105; end  // LDRPNN
      10'h24c: begin pre = 2'd0; ent = 9'd75; end  // ACCOP
      10'h24d: begin pre = 2'd0; ent = 9'd148; end  // RETN
      10'h24e: begin pre = 2'd0; ent = 9'd232; end  // IM
      10'h24f: begin pre = 2'd0; ent = 9'd17; end  // T2W
      10'h250: begin pre = 2'd0; ent = 9'd224; end  // INRC
      10'h251: begin pre = 2'd0; ent = 9'd229; end  // OUTCR
      10'h252: begin pre = 2'd0; ent = 9'd85; end  // ADDHL
      10'h253: begin pre = 2'd3; ent = 9'd98; end  // LDNRP
      10'h254: begin pre = 2'd0; ent = 9'd75; end  // ACCOP
      10'h255: begin pre = 2'd0; ent = 9'd148; end  // RETN
      10'h256: begin pre = 2'd0; ent = 9'd232; end  // IM
      10'h257: begin pre = 2'd0; ent = 9'd236; end  // LDAI
      10'h258: begin pre = 2'd0; ent = 9'd224; end  // INRC
      10'h259: begin pre = 2'd0; ent = 9'd229; end  // OUTCR
      10'h25a: begin pre = 2'd0; ent = 9'd85; end  // ADDHL
      10'h25b: begin pre = 2'd3; ent = 9'd105; end  // LDRPNN
      10'h25c: begin pre = 2'd0; ent = 9'd75; end  // ACCOP
      10'h25d: begin pre = 2'd0; ent = 9'd148; end  // RETN
      10'h25e: begin pre = 2'd0; ent = 9'd232; end  // IM
      10'h25f: begin pre = 2'd0; ent = 9'd239; end  // LDAR
      10'h260: begin pre = 2'd0; ent = 9'd224; end  // INRC
      10'h261: begin pre = 2'd0; ent = 9'd229; end  // OUTCR
      10'h262: begin pre = 2'd0; ent = 9'd85; end  // ADDHL
      10'h263: begin pre = 2'd3; ent = 9'd98; end  // LDNRP
      10'h264: begin pre = 2'd0; ent = 9'd75; end  // ACCOP
      10'h265: begin pre = 2'd0; ent = 9'd148; end  // RETN
      10'h266: begin pre = 2'd0; ent = 9'd232; end  // IM
      10'h267: begin pre = 2'd0; ent = 9'd245; end  // RRD
      10'h268: begin pre = 2'd0; ent = 9'd224; end  // INRC
      10'h269: begin pre = 2'd0; ent = 9'd229; end  // OUTCR
      10'h26a: begin pre = 2'd0; ent = 9'd85; end  // ADDHL
      10'h26b: begin pre = 2'd3; ent = 9'd105; end  // LDRPNN
      10'h26c: begin pre = 2'd0; ent = 9'd75; end  // ACCOP
      10'h26d: begin pre = 2'd0; ent = 9'd148; end  // RETN
      10'h26e: begin pre = 2'd0; ent = 9'd232; end  // IM
      10'h26f: begin pre = 2'd0; ent = 9'd246; end  // RLD
      10'h270: begin pre = 2'd0; ent = 9'd224; end  // INRC
      10'h271: begin pre = 2'd0; ent = 9'd229; end  // OUTCR
      10'h272: begin pre = 2'd0; ent = 9'd85; end  // ADDHL
      10'h273: begin pre = 2'd3; ent = 9'd98; end  // LDNRP
      10'h274: begin pre = 2'd0; ent = 9'd75; end  // ACCOP
      10'h275: begin pre = 2'd0; ent = 9'd148; end  // RETN
      10'h276: begin pre = 2'd0; ent = 9'd232; end  // IM
      10'h277: begin pre = 2'd0; ent = 9'd232; end  // IM
      10'h278: begin pre = 2'd0; ent = 9'd224; end  // INRC
      10'h279: begin pre = 2'd0; ent = 9'd229; end  // OUTCR
      10'h27a: begin pre = 2'd0; ent = 9'd85; end  // ADDHL
      10'h27b: begin pre = 2'd3; ent = 9'd105; end  // LDRPNN
      10'h27c: begin pre = 2'd0; ent = 9'd75; end  // ACCOP
      10'h27d: begin pre = 2'd0; ent = 9'd148; end  // RETN
      10'h27e: begin pre = 2'd0; ent = 9'd20; end  // T1W
      10'h27f: begin pre = 2'd0; ent = 9'd20; end  // T1W
      10'h280: begin pre = 2'd0; ent = 9'd20; end  // T1W
      10'h281: begin pre = 2'd0; ent = 9'd20; end  // T1W
      10'h282: begin pre = 2'd0; ent = 9'd20; end  // T1W
      10'h283: begin pre = 2'd0; ent = 9'd20; end  // T1W
      10'h284: begin pre = 2'd0; ent = 9'd20; end  // T1W
      10'h285: begin pre = 2'd0; ent = 9'd20; end  // T1W
      10'h286: begin pre = 2'd0; ent = 9'd20; end  // T1W
      10'h287: begin pre = 2'd0; ent = 9'd20; end  // T1W
      10'h288: begin pre = 2'd0; ent = 9'd20; end  // T1W
      10'h289: begin pre = 2'd0; ent = 9'd20; end  // T1W
      10'h28a: begin pre = 2'd0; ent = 9'd20; end  // T1W
      10'h28b: begin pre = 2'd0; ent = 9'd20; end  // T1W
      10'h28c: begin pre = 2'd0; ent = 9'd20; end  // T1W
      10'h28d: begin pre = 2'd0; ent = 9'd20; end  // T1W
      10'h28e: begin pre = 2'd0; ent = 9'd20; end  // T1W
      10'h28f: begin pre = 2'd0; ent = 9'd20; end  // T1W
      10'h290: begin pre = 2'd0; ent = 9'd20; end  // T1W
      10'h291: begin pre = 2'd0; ent = 9'd20; end  // T1W
      10'h292: begin pre = 2'd0; ent = 9'd20; end  // T1W
      10'h293: begin pre = 2'd0; ent = 9'd20; end  // T1W
      10'h294: begin pre = 2'd0; ent = 9'd20; end  // T1W
      10'h295: begin pre = 2'd0; ent = 9'd20; end  // T1W
      10'h296: begin pre = 2'd0; ent = 9'd20; end  // T1W
      10'h297: begin pre = 2'd0; ent = 9'd20; end  // T1W
      10'h298: begin pre = 2'd0; ent = 9'd20; end  // T1W
      10'h299: begin pre = 2'd0; ent = 9'd20; end  // T1W
      10'h29a: begin pre = 2'd0; ent = 9'd20; end  // T1W
      10'h29b: begin pre = 2'd0; ent = 9'd20; end  // T1W
      10'h29c: begin pre = 2'd0; ent = 9'd20; end  // T1W
      10'h29d: begin pre = 2'd0; ent = 9'd20; end  // T1W
      10'h29e: begin pre = 2'd0; ent = 9'd20; end  // T1W
      10'h29f: begin pre = 2'd0; ent = 9'd20; end  // T1W
      10'h2a0: begin pre = 2'd0; ent = 9'd255; end  // LDX
      10'h2a1: begin pre = 2'd0; ent = 9'd268; end  // CPX
      10'h2a2: begin pre = 2'd0; ent = 9'd276; end  // INX
      10'h2a3: begin pre = 2'd0; ent = 9'd285; end  // OUTX
      10'h2a4: begin pre = 2'd0; ent = 9'd20; end  // T1W
      10'h2a5: begin pre = 2'd0; ent = 9'd20; end  // T1W
      10'h2a6: begin pre = 2'd0; ent = 9'd20; end  // T1W
      10'h2a7: begin pre = 2'd0; ent = 9'd20; end  // T1W
      10'h2a8: begin pre = 2'd0; ent = 9'd255; end  // LDX
      10'h2a9: begin pre = 2'd0; ent = 9'd268; end  // CPX
      10'h2aa: begin pre = 2'd0; ent = 9'd276; end  // INX
      10'h2ab: begin pre = 2'd0; ent = 9'd285; end  // OUTX
      10'h2ac: begin pre = 2'd0; ent = 9'd20; end  // T1W
      10'h2ad: begin pre = 2'd0; ent = 9'd20; end  // T1W
      10'h2ae: begin pre = 2'd0; ent = 9'd20; end  // T1W
      10'h2af: begin pre = 2'd0; ent = 9'd20; end  // T1W
      10'h2b0: begin pre = 2'd0; ent = 9'd255; end  // LDX
      10'h2b1: begin pre = 2'd0; ent = 9'd268; end  // CPX
      10'h2b2: begin pre = 2'd0; ent = 9'd276; end  // INX
      10'h2b3: begin pre = 2'd0; ent = 9'd285; end  // OUTX
      10'h2b4: begin pre = 2'd0; ent = 9'd20; end  // T1W
      10'h2b5: begin pre = 2'd0; ent = 9'd20; end  // T1W
      10'h2b6: begin pre = 2'd0; ent = 9'd20; end  // T1W
      10'h2b7: begin pre = 2'd0; ent = 9'd20; end  // T1W
      10'h2b8: begin pre = 2'd0; ent = 9'd255; end  // LDX
      10'h2b9: begin pre = 2'd0; ent = 9'd268; end  // CPX
      10'h2ba: begin pre = 2'd0; ent = 9'd276; end  // INX
      10'h2bb: begin pre = 2'd0; ent = 9'd285; end  // OUTX
      10'h2bc: begin pre = 2'd0; ent = 9'd20; end  // T1W
      10'h2bd: begin pre = 2'd0; ent = 9'd20; end  // T1W
      10'h2be: begin pre = 2'd0; ent = 9'd20; end  // T1W
      10'h2bf: begin pre = 2'd0; ent = 9'd20; end  // T1W
      10'h2c0: begin pre = 2'd0; ent = 9'd20; end  // T1W
      10'h2c1: begin pre = 2'd0; ent = 9'd20; end  // T1W
      10'h2c2: begin pre = 2'd0; ent = 9'd20; end  // T1W
      10'h2c3: begin pre = 2'd0; ent = 9'd20; end  // T1W
      10'h2c4: begin pre = 2'd0; ent = 9'd20; end  // T1W
      10'h2c5: begin pre = 2'd0; ent = 9'd20; end  // T1W
      10'h2c6: begin pre = 2'd0; ent = 9'd20; end  // T1W
      10'h2c7: begin pre = 2'd0; ent = 9'd20; end  // T1W
      10'h2c8: begin pre = 2'd0; ent = 9'd20; end  // T1W
      10'h2c9: begin pre = 2'd0; ent = 9'd20; end  // T1W
      10'h2ca: begin pre = 2'd0; ent = 9'd20; end  // T1W
      10'h2cb: begin pre = 2'd0; ent = 9'd20; end  // T1W
      10'h2cc: begin pre = 2'd0; ent = 9'd20; end  // T1W
      10'h2cd: begin pre = 2'd0; ent = 9'd20; end  // T1W
      10'h2ce: begin pre = 2'd0; ent = 9'd20; end  // T1W
      10'h2cf: begin pre = 2'd0; ent = 9'd20; end  // T1W
      10'h2d0: begin pre = 2'd0; ent = 9'd20; end  // T1W
      10'h2d1: begin pre = 2'd0; ent = 9'd20; end  // T1W
      10'h2d2: begin pre = 2'd0; ent = 9'd20; end  // T1W
      10'h2d3: begin pre = 2'd0; ent = 9'd20; end  // T1W
      10'h2d4: begin pre = 2'd0; ent = 9'd20; end  // T1W
      10'h2d5: begin pre = 2'd0; ent = 9'd20; end  // T1W
      10'h2d6: begin pre = 2'd0; ent = 9'd20; end  // T1W
      10'h2d7: begin pre = 2'd0; ent = 9'd20; end  // T1W
      10'h2d8: begin pre = 2'd0; ent = 9'd20; end  // T1W
      10'h2d9: begin pre = 2'd0; ent = 9'd20; end  // T1W
      10'h2da: begin pre = 2'd0; ent = 9'd20; end  // T1W
      10'h2db: begin pre = 2'd0; ent = 9'd20; end  // T1W
      10'h2dc: begin pre = 2'd0; ent = 9'd20; end  // T1W
      10'h2dd: begin pre = 2'd0; ent = 9'd20; end  // T1W
      10'h2de: begin pre = 2'd0; ent = 9'd20; end  // T1W
      10'h2df: begin pre = 2'd0; ent = 9'd20; end  // T1W
      10'h2e0: begin pre = 2'd0; ent = 9'd20; end  // T1W
      10'h2e1: begin pre = 2'd0; ent = 9'd20; end  // T1W
      10'h2e2: begin pre = 2'd0; ent = 9'd20; end  // T1W
      10'h2e3: begin pre = 2'd0; ent = 9'd20; end  // T1W
      10'h2e4: begin pre = 2'd0; ent = 9'd20; end  // T1W
      10'h2e5: begin pre = 2'd0; ent = 9'd20; end  // T1W
      10'h2e6: begin pre = 2'd0; ent = 9'd20; end  // T1W
      10'h2e7: begin pre = 2'd0; ent = 9'd20; end  // T1W
      10'h2e8: begin pre = 2'd0; ent = 9'd20; end  // T1W
      10'h2e9: begin pre = 2'd0; ent = 9'd20; end  // T1W
      10'h2ea: begin pre = 2'd0; ent = 9'd20; end  // T1W
      10'h2eb: begin pre = 2'd0; ent = 9'd20; end  // T1W
      10'h2ec: begin pre = 2'd0; ent = 9'd20; end  // T1W
      10'h2ed: begin pre = 2'd0; ent = 9'd20; end  // T1W
      10'h2ee: begin pre = 2'd0; ent = 9'd20; end  // T1W
      10'h2ef: begin pre = 2'd0; ent = 9'd20; end  // T1W
      10'h2f0: begin pre = 2'd0; ent = 9'd20; end  // T1W
      10'h2f1: begin pre = 2'd0; ent = 9'd20; end  // T1W
      10'h2f2: begin pre = 2'd0; ent = 9'd20; end  // T1W
      10'h2f3: begin pre = 2'd0; ent = 9'd20; end  // T1W
      10'h2f4: begin pre = 2'd0; ent = 9'd20; end  // T1W
      10'h2f5: begin pre = 2'd0; ent = 9'd20; end  // T1W
      10'h2f6: begin pre = 2'd0; ent = 9'd20; end  // T1W
      10'h2f7: begin pre = 2'd0; ent = 9'd20; end  // T1W
      10'h2f8: begin pre = 2'd0; ent = 9'd20; end  // T1W
      10'h2f9: begin pre = 2'd0; ent = 9'd20; end  // T1W
      10'h2fa: begin pre = 2'd0; ent = 9'd20; end  // T1W
      10'h2fb: begin pre = 2'd0; ent = 9'd20; end  // T1W
      10'h2fc: begin pre = 2'd0; ent = 9'd20; end  // T1W
      10'h2fd: begin pre = 2'd0; ent = 9'd20; end  // T1W
      10'h2fe: begin pre = 2'd0; ent = 9'd20; end  // T1W
      10'h2ff: begin pre = 2'd0; ent = 9'd20; end  // T1W
      default: begin pre = 2'bx; ent = 9'bx; end
    endcase
  end
endmodule

module z80u_urom_r (input logic clk, input logic en, input logic [8:0] a, output logic [27:0] q);
  (* ramstyle = "M10K" *) logic [27:0] m [0:511];
  initial begin
    m[0] = 28'b00000_000_000_0_00_0000_000_11_00011;  // t=f ra=SP
    m[1] = 28'b00000_000_000_0_00_0001_001_00_00110;  // wr=rfb:PASS16 ra=AF
    m[2] = 28'b00000_000_001_0_00_0001_001_00_00000;  // wr=rfb:PASS16 spc=AFX
    m[3] = 28'b00000_000_000_0_00_0000_000_00_00110;  // ra=AF
    m[4] = 28'b00000_000_001_0_00_0001_001_00_00000;  // wr=rfb:PASS16 spc=AFX
    m[5] = 28'b00000_000_000_0_00_0001_000_11_00001;  // t=0 ra=PCH
    m[6] = 28'b00000_000_000_0_00_0001_001_00_10010;  // wr=rfb:PASS16 ra=IREG
    m[7] = 28'b00000_000_000_0_00_0001_001_00_00000;  // wr=rfb:PASS16
    m[8] = 28'b00000_100_000_0_01_0000_000_00_00000;  // W end
    m[9] = 28'b00000_000_000_0_00_0000_000_00_00001;  // ra=PCH
    m[10] = 28'b00000_000_000_0_00_0101_101_00_00000;  // wr=pc:FINC
    m[11] = 28'b00000_000_000_1_11_0000_000_10_00000;  // WIR2 t=di
    m[12] = 28'b00000_111_000_0_01_0000_000_00_00000;  // W disp
    m[13] = 28'b00000_000_101_0_01_0000_000_00_00000;  // W nk=INTA
    m[14] = 28'b00000_001_101_0_01_0000_000_00_00000;  // W nk=INTA ->FETCH2
    m[15] = 28'b00000_000_000_1_01_0000_000_00_00000;  // W2
    m[16] = 28'b00000_000_000_1_01_0000_000_00_00000;  // W2
    m[17] = 28'b00000_100_000_1_10_0000_000_00_00000;  // WA2 end
    m[18] = 28'b00001_001_000_0_01_0000_000_00_00000;  // W ->T4W
    m[19] = 28'b00010_001_000_0_01_0000_000_00_00000;  // W ->T2W
    m[20] = 28'b00000_100_000_0_10_0000_000_00_00000;  // WA end
    m[21] = 28'b00000_000_000_0_00_0000_000_00_00000;  // 
    m[22] = 28'b00000_000_000_0_00_0000_000_00_00000;  // 
    m[23] = 28'b00000_000_000_0_00_0000_000_00_00001;  // ra=PCH
    m[24] = 28'b00000_100_000_0_10_0000_000_00_00000;  // WA end
    m[25] = 28'b00000_000_000_0_00_0000_000_00_01110;  // ra=HLH
    m[26] = 28'b00000_101_110_0_10_0000_000_00_00000;  // WA nk=MEMX ret
    m[27] = 28'b00000_000_001_0_10_0000_000_00_00000;  // WA nk=RD
    m[28] = 28'b00000_000_000_0_00_0001_101_00_01110;  // wr=pc:INC ra=HLH
    m[29] = 28'b00000_000_000_1_01_0000_000_10_00000;  // W2 t=di
    m[30] = 28'b00000_101_010_0_10_0000_000_00_00000;  // WA nk=WR ret
    m[31] = 28'b00000_000_001_0_10_0000_000_00_00000;  // WA nk=RD
    m[32] = 28'b00000_000_000_0_00_0001_101_00_01110;  // wr=pc:INC ra=HLH
    m[33] = 28'b00000_000_000_1_01_0000_000_10_00000;  // W2 t=di
    m[34] = 28'b00000_000_000_0_00_0011_111_00_00000;  // wr=wz:SX
    m[35] = 28'b00000_000_000_0_00_0000_000_00_00001;  // ra=PCH
    m[36] = 28'b00000_000_111_0_10_0000_000_00_00000;  // WA nk=XY6
    m[37] = 28'b00000_000_000_0_00_0110_101_00_00000;  // wr=pc:XYI
    m[38] = 28'b00000_000_000_1_01_0000_000_10_00000;  // W2 t=di
    m[39] = 28'b00000_000_000_0_00_0000_000_00_00100;  // ra=WZH
    m[40] = 28'b00000_000_000_1_01_0000_000_00_00000;  // W2
    m[41] = 28'b00000_101_110_0_10_0000_000_00_00000;  // WA nk=MEMX ret
    m[42] = 28'b00000_000_001_0_10_0000_000_00_00000;  // WA nk=RD
    m[43] = 28'b00000_000_000_0_00_0001_101_00_00101;  // wr=pc:INC ra=WZL
    m[44] = 28'b00000_110_000_1_01_0000_000_10_00000;  // W2 t=di ret1
    m[45] = 28'b00000_000_000_0_00_0000_001_00_00001;  // wr=rfb:PASS ra=PCH
    m[46] = 28'b00000_000_001_0_10_0000_000_00_00000;  // WA nk=RD
    m[47] = 28'b00000_000_000_0_00_0001_101_00_00100;  // wr=pc:INC ra=WZH
    m[48] = 28'b00000_000_000_1_01_0000_000_10_00000;  // W2 t=di
    m[49] = 28'b00000_101_000_0_00_0000_001_00_00000;  // wr=rfb:PASS ret
    m[50] = 28'b00000_000_000_0_00_0000_000_00_01000;  // ra=SSS
    m[51] = 28'b00000_000_000_0_00_0000_000_01_01001;  // t=rfb ra=DDD
    m[52] = 28'b00011_001_000_0_00_0000_001_00_00001;  // wr=rfb:PASS ra=PCH ->T1W
    m[53] = 28'b00011_001_100_0_00_0000_000_00_00000;  // spc=HALT ->T1W
    m[54] = 28'b00000_000_000_0_00_0000_000_00_01001;  // ra=DDD
    m[55] = 28'b00100_001_000_1_01_0000_000_10_00000;  // W2 t=di ->WRP1
    m[56] = 28'b00000_000_000_0_00_0000_000_00_01000;  // ra=SSS
    m[57] = 28'b00000_000_000_0_00_0000_000_01_00000;  // t=rfb
    m[58] = 28'b00010_001_000_0_01_0000_010_00_00001;  // W wr=dout:PASS ra=PCH ->T2W
    m[59] = 28'b00000_000_000_0_00_0000_000_00_01000;  // ra=SSS
    m[60] = 28'b00000_000_000_0_00_0000_000_01_00110;  // t=rfb ra=AF
    m[61] = 28'b00011_001_000_0_00_0010_001_00_00001;  // wr=rfb:IRALU ra=PCH ->T1W
    m[62] = 28'b00000_000_000_0_00_0000_000_00_00110;  // ra=AF
    m[63] = 28'b00101_001_000_1_01_0000_000_10_00000;  // W2 t=di ->ALU1
    m[64] = 28'b00101_001_000_0_00_0000_000_00_00110;  // ra=AF ->ALU1
    m[65] = 28'b00100_001_000_0_00_0000_000_00_01001;  // ra=DDD ->WRP1
    m[66] = 28'b00000_000_000_0_00_0000_000_00_01001;  // ra=DDD
    m[67] = 28'b00000_000_000_0_00_0000_000_01_00000;  // t=rfb
    m[68] = 28'b00011_001_000_0_00_0011_001_00_00001;  // wr=rfb:UN ra=PCH ->T1W
    m[69] = 28'b00110_001_000_0_00_0000_000_00_01000;  // ra=SSS ->UNR
    m[70] = 28'b00000_000_000_1_01_0000_000_10_00000;  // W2 t=di
    m[71] = 28'b00000_000_010_1_01_0000_000_00_00000;  // W2 nk=WR
    m[72] = 28'b00010_001_000_0_01_0011_010_00_00001;  // W wr=dout:UN ra=PCH ->T2W
    m[73] = 28'b00000_000_000_1_01_0000_000_10_00000;  // W2 t=di
    m[74] = 28'b00010_001_000_0_00_0011_011_00_00001;  // wr=fonly:UN ra=PCH ->T2W
    m[75] = 28'b00000_000_000_0_00_0000_000_00_00110;  // ra=AF
    m[76] = 28'b00000_000_000_0_00_0000_000_01_00000;  // t=rfb
    m[77] = 28'b00011_001_000_0_00_0100_001_00_00001;  // wr=rfb:ACCOP ra=PCH ->T1W
    m[78] = 28'b00000_000_000_0_00_0000_000_00_01010;  // ra=RPH
    m[79] = 28'b00111_001_000_0_00_0100_100_00_00001;  // wr=rf16:PM ra=PCH ->T3W
    m[80] = 28'b00000_000_000_0_00_0000_000_00_01011;  // ra=RPL
    m[81] = 28'b00000_000_000_0_00_0000_001_00_00001;  // wr=rfb:PASS ra=PCH
    m[82] = 28'b00000_000_001_0_10_0000_000_00_00000;  // WA nk=RD
    m[83] = 28'b00000_000_000_0_00_0001_101_00_01010;  // wr=pc:INC ra=RPH
    m[84] = 28'b00100_001_000_1_01_0000_000_10_00000;  // W2 t=di ->WRP1
    m[85] = 28'b00000_000_000_0_10_0000_000_00_00000;  // WA
    m[86] = 28'b00000_000_000_0_00_0000_000_00_01011;  // ra=RPL
    m[87] = 28'b00000_000_000_0_00_0000_000_01_01111;  // t=rfb ra=HLL
    m[88] = 28'b00000_000_000_0_00_0101_001_00_01010;  // wr=rfb:A16L ra=RPH
    m[89] = 28'b00000_000_000_0_01_0000_000_00_00000;  // W
    m[90] = 28'b00000_000_000_0_00_0000_000_01_01110;  // t=rfb ra=HLH
    m[91] = 28'b01000_001_000_0_00_0110_001_00_00001;  // wr=rfb:A16H ra=PCH ->T6W
    m[92] = 28'b00000_000_000_0_00_0000_000_00_00110;  // ra=AF
    m[93] = 28'b00000_000_000_0_00_0000_000_01_01010;  // t=rfb ra=RPH
    m[94] = 28'b01001_001_010_0_10_0000_000_00_00000;  // WA nk=WR ->WRM
    m[95] = 28'b00000_000_000_0_00_0000_000_00_01010;  // ra=RPH
    m[96] = 28'b00000_000_001_0_10_0000_000_00_00000;  // WA nk=RD
    m[97] = 28'b01010_001_000_0_00_0000_000_00_00110;  // ra=AF ->RDM
    m[98] = 28'b00000_000_000_0_00_0000_000_00_01011;  // ra=RPL
    m[99] = 28'b00000_000_000_0_00_0000_000_01_00100;  // t=rfb ra=WZH
    m[100] = 28'b00000_000_010_0_10_0000_000_00_00000;  // WA nk=WR
    m[101] = 28'b00000_000_000_0_00_0001_100_00_01010;  // wr=rf16:INC ra=RPH
    m[102] = 28'b00000_000_000_0_01_0000_010_00_00000;  // W wr=dout:PASS
    m[103] = 28'b00000_000_000_0_00_0000_000_01_00100;  // t=rfb ra=WZH
    m[104] = 28'b01011_001_000_0_01_0000_000_00_00000;  // W ->WRA
    m[105] = 28'b00000_000_001_0_10_0000_000_00_00000;  // WA nk=RD
    m[106] = 28'b00000_000_000_0_00_0001_100_00_01011;  // wr=rf16:INC ra=RPL
    m[107] = 28'b00000_000_000_1_01_0000_000_10_00000;  // W2 t=di
    m[108] = 28'b00000_000_000_0_00_0000_001_00_00100;  // wr=rfb:PASS ra=WZH
    m[109] = 28'b00000_000_001_0_10_0000_000_00_00000;  // WA nk=RD
    m[110] = 28'b01010_001_000_0_00_0000_000_00_01010;  // ra=RPH ->RDM
    m[111] = 28'b00000_000_000_0_00_0000_000_00_00110;  // ra=AF
    m[112] = 28'b01011_001_000_0_00_0000_000_01_00100;  // t=rfb ra=WZH ->WRA
    m[113] = 28'b01100_010_000_0_00_0000_000_00_00000;  // cj>CALLNT
    m[114] = 28'b00011_001_000_0_00_0000_101_00_00000;  // wr=pc:K0 ->T1W
    m[115] = 28'b01100_010_000_0_00_0000_000_00_00011;  // cj>CALLNT ra=SP
    m[116] = 28'b00000_000_000_0_00_0010_110_00_00001;  // wr=sp:DEC ra=PCH
    m[117] = 28'b00000_000_000_0_01_0000_000_00_00000;  // W
    m[118] = 28'b00000_000_000_0_00_0000_000_01_00011;  // t=rfb ra=SP
    m[119] = 28'b00000_000_010_0_10_0000_000_00_00000;  // WA nk=WR
    m[120] = 28'b00000_000_000_0_00_0010_110_00_00010;  // wr=sp:DEC ra=PCL
    m[121] = 28'b00000_000_000_0_01_0000_010_00_00000;  // W wr=dout:PASS
    m[122] = 28'b00000_000_000_0_00_0000_000_01_00011;  // t=rfb ra=SP
    m[123] = 28'b00000_000_010_1_10_0000_000_00_00000;  // WA2 nk=WR
    m[124] = 28'b00000_000_000_0_00_0000_000_00_00100;  // ra=WZH
    m[125] = 28'b00000_000_000_0_01_0000_010_00_00000;  // W wr=dout:PASS
    m[126] = 28'b00010_001_000_0_00_0000_101_00_00000;  // wr=pc:K0 ->T2W
    m[127] = 28'b00011_001_000_0_00_0000_000_00_00001;  // ra=PCH ->T1W
    m[128] = 28'b00000_000_000_0_00_0001_000_11_00100;  // t=0 ra=WZH
    m[129] = 28'b00000_000_000_0_00_0000_001_00_00101;  // wr=rfb:PASS ra=WZL
    m[130] = 28'b00000_000_000_0_00_0010_000_11_00000;  // t=ir38
    m[131] = 28'b00000_000_000_0_01_0000_000_00_00000;  // W
    m[132] = 28'b00000_000_000_0_00_0000_001_00_00011;  // wr=rfb:PASS ra=SP
    m[133] = 28'b00000_000_000_0_00_0010_110_00_00001;  // wr=sp:DEC ra=PCH
    m[134] = 28'b01101_001_000_0_00_0000_000_01_00011;  // t=rfb ra=SP ->PUSHPC
    m[135] = 28'b00010_010_000_0_00_0000_000_00_00000;  // cj>T2W
    m[136] = 28'b00000_000_000_0_01_0000_000_00_00000;  // W
    m[137] = 28'b00000_000_000_0_00_0000_000_00_00011;  // ra=SP
    m[138] = 28'b00000_000_001_0_10_0000_000_00_00000;  // WA nk=RD
    m[139] = 28'b00000_000_000_0_00_0001_110_00_00101;  // wr=sp:INC ra=WZL
    m[140] = 28'b00000_000_000_1_01_0000_000_10_00000;  // W2 t=di
    m[141] = 28'b00000_000_000_0_00_0000_001_00_00011;  // wr=rfb:PASS ra=SP
    m[142] = 28'b00000_000_001_0_10_0000_000_00_00000;  // WA nk=RD
    m[143] = 28'b00000_000_000_0_00_0001_110_00_00100;  // wr=sp:INC ra=WZH
    m[144] = 28'b00000_000_000_1_01_0000_000_10_00000;  // W2 t=di
    m[145] = 28'b00000_000_000_0_00_0000_001_00_00000;  // wr=rfb:PASS
    m[146] = 28'b00000_000_000_0_00_0000_000_00_00100;  // ra=WZH
    m[147] = 28'b00011_001_000_0_00_0000_101_00_00000;  // wr=pc:K0 ->T1W
    m[148] = 28'b01110_001_110_0_00_0000_000_00_00000;  // spc=RETN ->RET
    m[149] = 28'b00000_000_000_0_00_0000_000_00_00011;  // ra=SP
    m[150] = 28'b00000_000_001_0_10_0000_000_00_00000;  // WA nk=RD
    m[151] = 28'b00000_000_000_0_00_0001_110_00_01101;  // wr=sp:INC ra=RP2L
    m[152] = 28'b00000_000_000_1_01_0000_000_10_00000;  // W2 t=di
    m[153] = 28'b00000_000_000_0_00_0000_001_00_00011;  // wr=rfb:PASS ra=SP
    m[154] = 28'b00000_000_001_0_10_0000_000_00_00000;  // WA nk=RD
    m[155] = 28'b01010_001_000_0_00_0001_110_00_01100;  // wr=sp:INC ra=RP2H ->RDM
    m[156] = 28'b00000_000_000_0_00_0000_000_00_00011;  // ra=SP
    m[157] = 28'b00000_000_000_0_00_0010_110_00_01100;  // wr=sp:DEC ra=RP2H
    m[158] = 28'b00000_000_000_0_00_0000_000_01_00011;  // t=rfb ra=SP
    m[159] = 28'b00000_000_010_1_10_0000_000_00_00000;  // WA2 nk=WR
    m[160] = 28'b00000_000_000_0_00_0010_110_00_01101;  // wr=sp:DEC ra=RP2L
    m[161] = 28'b00000_000_000_0_01_0000_010_00_00000;  // W wr=dout:PASS
    m[162] = 28'b00000_000_000_0_00_0000_000_01_00011;  // t=rfb ra=SP
    m[163] = 28'b01011_001_000_0_01_0000_000_00_00000;  // W ->WRA
    m[164] = 28'b00011_001_001_0_00_0000_000_00_00000;  // spc=AFX ->T1W
    m[165] = 28'b00011_001_010_0_00_0000_000_00_00000;  // spc=EXX ->T1W
    m[166] = 28'b00011_001_011_0_00_0000_000_00_00000;  // spc=EXDH ->T1W
    m[167] = 28'b00011_001_101_0_00_0000_000_00_00000;  // spc=DI ->T1W
    m[168] = 28'b00000_000_000_0_00_0000_000_00_01110;  // ra=HLH
    m[169] = 28'b00011_001_000_0_00_0000_101_00_00000;  // wr=pc:K0 ->T1W
    m[170] = 28'b00000_000_000_0_00_0000_000_00_01110;  // ra=HLH
    m[171] = 28'b00111_001_000_0_00_0000_110_00_00001;  // wr=sp:K0 ra=PCH ->T3W
    m[172] = 28'b00000_000_000_0_00_0000_000_00_00110;  // ra=AF
    m[173] = 28'b00000_000_000_0_00_0000_000_01_00100;  // t=rfb ra=WZH
    m[174] = 28'b00000_000_000_0_00_0000_001_00_00001;  // wr=rfb:PASS ra=PCH
    m[175] = 28'b00000_000_001_0_10_0000_000_00_00000;  // WA nk=RD
    m[176] = 28'b00000_000_000_0_00_0001_101_00_00101;  // wr=pc:INC ra=WZL
    m[177] = 28'b00000_000_000_1_01_0000_000_10_00000;  // W2 t=di
    m[178] = 28'b00000_000_000_0_00_0000_001_00_00110;  // wr=rfb:PASS ra=AF
    m[179] = 28'b00000_000_000_0_00_0000_000_01_00100;  // t=rfb ra=WZH
    m[180] = 28'b00000_000_100_0_10_0000_000_00_00000;  // WA nk=IOW
    m[181] = 28'b00111_001_100_0_01_0000_010_00_00001;  // W nk=IOW wr=dout:PASS ra=PCH ->T3W
    m[182] = 28'b00000_000_000_0_00_0000_000_00_00110;  // ra=AF
    m[183] = 28'b00000_000_000_0_00_0000_000_01_00100;  // t=rfb ra=WZH
    m[184] = 28'b00000_000_000_0_00_0000_001_00_00001;  // wr=rfb:PASS ra=PCH
    m[185] = 28'b00000_000_001_0_10_0000_000_00_00000;  // WA nk=RD
    m[186] = 28'b00000_000_000_0_00_0001_101_00_00101;  // wr=pc:INC ra=WZL
    m[187] = 28'b00000_000_000_1_01_0000_000_10_00000;  // W2 t=di
    m[188] = 28'b00000_000_000_0_00_0000_001_00_00100;  // wr=rfb:PASS ra=WZH
    m[189] = 28'b00000_000_011_0_10_0000_000_00_00000;  // WA nk=IOR
    m[190] = 28'b01010_001_011_0_01_0000_000_00_00110;  // W nk=IOR ra=AF ->RDM
    m[191] = 28'b00000_000_000_0_00_0000_000_00_00011;  // ra=SP
    m[192] = 28'b00000_000_001_0_10_0000_000_00_00000;  // WA nk=RD
    m[193] = 28'b00000_000_000_0_00_0000_000_00_00101;  // ra=WZL
    m[194] = 28'b00000_000_000_1_01_0000_000_10_00000;  // W2 t=di
    m[195] = 28'b00000_000_000_0_00_0000_001_00_01111;  // wr=rfb:PASS ra=HLL
    m[196] = 28'b00000_000_000_0_00_0000_000_01_00000;  // t=rfb
    m[197] = 28'b00000_000_010_0_01_0000_000_00_00000;  // W nk=WR
    m[198] = 28'b00000_000_000_0_00_0000_000_00_00101;  // ra=WZL
    m[199] = 28'b00000_000_000_0_01_0000_010_00_00000;  // W wr=dout:PASS
    m[200] = 28'b00000_000_000_0_00_0000_000_01_01111;  // t=rfb ra=HLL
    m[201] = 28'b00000_000_000_0_00_0000_001_00_00011;  // wr=rfb:PASS ra=SP
    m[202] = 28'b00000_000_000_0_00_0001_110_00_00000;  // wr=sp:INC
    m[203] = 28'b00000_000_000_1_01_0000_000_00_00000;  // W2
    m[204] = 28'b00000_000_001_0_10_0000_000_00_00000;  // WA nk=RD
    m[205] = 28'b00000_000_000_0_00_0000_000_00_00101;  // ra=WZL
    m[206] = 28'b00000_000_000_1_01_0000_000_10_00000;  // W2 t=di
    m[207] = 28'b00000_000_000_0_00_0000_001_00_01110;  // wr=rfb:PASS ra=HLH
    m[208] = 28'b00000_000_000_0_00_0000_000_01_00000;  // t=rfb
    m[209] = 28'b00000_000_010_0_01_0000_000_00_00000;  // W nk=WR
    m[210] = 28'b00000_000_000_0_00_0000_000_00_00101;  // ra=WZL
    m[211] = 28'b00000_000_000_0_01_0000_010_00_00000;  // W wr=dout:PASS
    m[212] = 28'b00000_000_000_0_00_0000_000_01_01110;  // t=rfb ra=HLH
    m[213] = 28'b00000_000_000_0_00_0000_001_00_00011;  // wr=rfb:PASS ra=SP
    m[214] = 28'b00001_001_000_0_00_0010_110_00_00001;  // wr=sp:DEC ra=PCH ->T4W
    m[215] = 28'b00000_000_000_0_00_0000_000_00_10000;  // ra=BCH
    m[216] = 28'b00000_000_000_0_00_0000_000_01_00000;  // t=rfb
    m[217] = 28'b00000_000_000_0_00_1000_001_00_00001;  // wr=rfb:DECN ra=PCH
    m[218] = 28'b00000_000_001_1_10_0000_000_00_00000;  // WA2 nk=RD
    m[219] = 28'b00000_000_000_0_00_0001_101_00_00000;  // wr=pc:INC
    m[220] = 28'b00000_000_000_1_01_0000_000_10_00000;  // W2 t=di
    m[221] = 28'b00000_000_000_0_00_0000_000_00_00001;  // ra=PCH
    m[222] = 28'b00000_011_000_0_10_0000_000_00_00000;  // WA ce
    m[223] = 28'b01111_001_000_0_00_0011_101_00_00000;  // wr=pc:SX ->T5W
    m[224] = 28'b00000_000_000_0_00_0000_000_00_10000;  // ra=BCH
    m[225] = 28'b00000_000_011_0_10_0000_000_00_00000;  // WA nk=IOR
    m[226] = 28'b00000_000_011_0_01_0000_000_00_01001;  // W nk=IOR ra=DDD
    m[227] = 28'b00000_000_000_1_01_0000_000_10_00000;  // W2 t=di
    m[228] = 28'b00011_001_000_0_00_1011_001_00_00001;  // wr=rfb:INF ra=PCH ->T1W
    m[229] = 28'b00000_000_000_0_00_0000_000_00_01001;  // ra=DDD
    m[230] = 28'b00000_000_000_0_00_0000_000_01_10000;  // t=rfb ra=BCH
    m[231] = 28'b10000_001_100_0_10_0000_000_00_00000;  // WA nk=IOW ->IOWR
    m[232] = 28'b00011_001_111_0_00_0000_000_00_00000;  // spc=IM ->T1W
    m[233] = 28'b00000_000_000_0_00_0000_000_00_00110;  // ra=AF
    m[234] = 28'b00000_000_000_0_00_0000_000_01_10010;  // t=rfb ra=IREG
    m[235] = 28'b00010_001_000_0_00_0000_001_00_00001;  // wr=rfb:PASS ra=PCH ->T2W
    m[236] = 28'b00000_000_000_0_00_0000_000_00_10010;  // ra=IREG
    m[237] = 28'b00000_000_000_0_00_0000_000_01_00110;  // t=rfb ra=AF
    m[238] = 28'b00010_001_000_0_00_1100_001_00_00001;  // wr=rfb:LDAI ra=PCH ->T2W
    m[239] = 28'b00000_000_000_0_00_0000_000_00_10010;  // ra=IREG
    m[240] = 28'b00000_000_000_0_00_0000_000_01_00110;  // t=rfb ra=AF
    m[241] = 28'b00000_000_000_0_00_1100_011_00_00000;  // wr=fonly:LDAI
    m[242] = 28'b00000_000_000_0_01_0000_000_00_00000;  // W
    m[243] = 28'b00000_000_000_0_00_0001_000_11_00000;  // t=0
    m[244] = 28'b00011_001_000_0_00_0000_001_00_00001;  // wr=rfb:PASS ra=PCH ->T1W
    m[245] = 28'b10001_001_001_0_10_0000_000_00_00000;  // WA nk=RD ->RXD
    m[246] = 28'b00000_000_000_0_10_0000_000_00_00000;  // WA
    m[247] = 28'b00000_000_000_0_00_0000_000_00_01110;  // ra=HLH
    m[248] = 28'b00000_000_000_1_01_0000_000_00_00000;  // W2
    m[249] = 28'b00000_000_001_0_10_0000_000_00_00000;  // WA nk=RD
    m[250] = 28'b00000_000_000_0_00_0000_000_00_00110;  // ra=AF
    m[251] = 28'b00000_000_000_1_01_0000_000_10_00000;  // W2 t=di
    m[252] = 28'b00000_000_010_1_01_0000_000_00_00000;  // W2 nk=WR
    m[253] = 28'b00000_000_000_0_01_1101_010_00_00000;  // W wr=dout:RXDM
    m[254] = 28'b00010_001_000_0_00_1110_001_00_00001;  // wr=rfb:RXDA ra=PCH ->T2W
    m[255] = 28'b00000_000_000_0_00_0000_000_00_10000;  // ra=BCH
    m[256] = 28'b00000_000_000_0_00_0010_100_00_01110;  // wr=rf16:DEC ra=HLH
    m[257] = 28'b00000_000_001_0_10_0000_000_00_00000;  // WA nk=RD
    m[258] = 28'b00000_000_000_0_00_0100_100_00_00110;  // wr=rf16:PM ra=AF
    m[259] = 28'b00000_000_000_1_01_0000_000_10_00000;  // W2 t=di
    m[260] = 28'b00000_000_000_0_00_1001_011_00_10001;  // wr=fonly:BT ra=DE
    m[261] = 28'b00000_000_010_0_10_0000_000_00_00000;  // WA nk=WR
    m[262] = 28'b00000_000_000_0_00_0100_100_00_00000;  // wr=rf16:PM
    m[263] = 28'b00000_000_000_0_01_0000_010_00_00001;  // W wr=dout:PASS ra=PCH
    m[264] = 28'b00000_000_000_1_01_0000_000_00_00000;  // W2
    m[265] = 28'b00000_011_000_1_10_0000_000_00_00000;  // WA2 ce
    m[266] = 28'b01111_001_000_0_00_0111_101_00_00000;  // wr=pc:DEC2 ->T5W
    m[267] = 28'b10010_001_000_0_01_0000_000_00_00000;  // W ->BLK2
    m[268] = 28'b00000_000_000_0_00_0000_000_00_10000;  // ra=BCH
    m[269] = 28'b00000_000_000_0_00_0010_100_00_01110;  // wr=rf16:DEC ra=HLH
    m[270] = 28'b00000_000_001_0_10_0000_000_00_00000;  // WA nk=RD
    m[271] = 28'b00000_000_000_0_00_0100_100_00_00110;  // wr=rf16:PM ra=AF
    m[272] = 28'b00000_000_000_1_01_0000_000_10_00000;  // W2 t=di
    m[273] = 28'b00000_000_000_0_00_1010_011_00_00001;  // wr=fonly:CPB ra=PCH
    m[274] = 28'b00000_000_000_0_10_0000_000_00_00000;  // WA
    m[275] = 28'b10011_001_000_0_01_0000_000_00_00000;  // W ->BLK4
    m[276] = 28'b00000_000_000_0_00_0000_000_00_10000;  // ra=BCH
    m[277] = 28'b00000_000_011_0_10_0000_000_00_00000;  // WA nk=IOR
    m[278] = 28'b00000_000_000_0_00_0000_000_01_00000;  // t=rfb
    m[279] = 28'b00000_000_000_0_00_0111_001_00_01110;  // wr=rfb:DECF ra=HLH
    m[280] = 28'b00000_000_011_0_01_0000_000_00_00000;  // W nk=IOR
    m[281] = 28'b00000_000_000_1_01_0000_000_10_00000;  // W2 t=di
    m[282] = 28'b00000_000_010_0_10_0000_000_00_00000;  // WA nk=WR
    m[283] = 28'b00000_000_000_0_00_0100_100_00_00000;  // wr=rf16:PM
    m[284] = 28'b10100_001_000_0_01_0000_010_00_00001;  // W wr=dout:PASS ra=PCH ->BLK3
    m[285] = 28'b00000_000_000_0_00_0000_000_00_10000;  // ra=BCH
    m[286] = 28'b00000_000_000_0_00_0000_000_01_00000;  // t=rfb
    m[287] = 28'b00000_000_000_0_00_0111_001_00_01110;  // wr=rfb:DECF ra=HLH
    m[288] = 28'b00000_000_001_1_10_0000_000_00_00000;  // WA2 nk=RD
    m[289] = 28'b00000_000_000_0_00_0100_100_00_10000;  // wr=rf16:PM ra=BCH
    m[290] = 28'b00000_000_000_1_01_0000_000_10_00000;  // W2 t=di
    m[291] = 28'b00000_000_100_0_10_0000_000_00_00000;  // WA nk=IOW
    m[292] = 28'b10100_001_100_0_01_0000_010_00_00001;  // W nk=IOW wr=dout:PASS ra=PCH ->BLK3
    m[293] = 28'b00000_000_000_0_00_0000_000_00_00101;  // ra=WZL
    m[294] = 28'b00000_000_000_0_00_0000_001_00_10010;  // wr=rfb:PASS ra=IREG
    m[295] = 28'b00000_000_000_0_00_0000_000_01_00100;  // t=rfb ra=WZH
    m[296] = 28'b00000_000_000_0_01_0000_000_00_00000;  // W
    m[297] = 28'b00000_000_000_0_00_0000_001_00_00011;  // wr=rfb:PASS ra=SP
    m[298] = 28'b00000_000_000_0_00_0010_110_00_00001;  // wr=sp:DEC ra=PCH
    m[299] = 28'b00000_000_000_0_00_0000_000_01_00011;  // t=rfb ra=SP
    m[300] = 28'b00000_000_010_0_10_0000_000_00_00000;  // WA nk=WR
    m[301] = 28'b00000_000_000_0_00_0010_110_00_00010;  // wr=sp:DEC ra=PCL
    m[302] = 28'b00000_000_000_0_01_0000_010_00_00000;  // W wr=dout:PASS
    m[303] = 28'b00000_000_000_0_00_0000_000_01_00100;  // t=rfb ra=WZH
    m[304] = 28'b00000_000_000_0_00_0000_101_00_00000;  // wr=pc:K0
    m[305] = 28'b00000_000_000_0_00_0000_000_00_00011;  // ra=SP
    m[306] = 28'b00000_000_000_1_01_0000_000_00_00000;  // W2
    m[307] = 28'b00000_000_010_0_10_0000_000_00_00000;  // WA nk=WR
    m[308] = 28'b00000_000_000_0_00_0000_000_00_00001;  // ra=PCH
    m[309] = 28'b00000_000_000_0_01_0000_010_00_00000;  // W wr=dout:PASS
    m[310] = 28'b00000_000_000_1_01_0000_000_00_00000;  // W2
    m[311] = 28'b10101_001_001_0_10_0000_000_00_00000;  // WA nk=RD ->IMMB
    m[312] = 28'd0;
    m[313] = 28'd0;
    m[314] = 28'd0;
    m[315] = 28'd0;
    m[316] = 28'd0;
    m[317] = 28'd0;
    m[318] = 28'd0;
    m[319] = 28'd0;
    m[320] = 28'd0;
    m[321] = 28'd0;
    m[322] = 28'd0;
    m[323] = 28'd0;
    m[324] = 28'd0;
    m[325] = 28'd0;
    m[326] = 28'd0;
    m[327] = 28'd0;
    m[328] = 28'd0;
    m[329] = 28'd0;
    m[330] = 28'd0;
    m[331] = 28'd0;
    m[332] = 28'd0;
    m[333] = 28'd0;
    m[334] = 28'd0;
    m[335] = 28'd0;
    m[336] = 28'd0;
    m[337] = 28'd0;
    m[338] = 28'd0;
    m[339] = 28'd0;
    m[340] = 28'd0;
    m[341] = 28'd0;
    m[342] = 28'd0;
    m[343] = 28'd0;
    m[344] = 28'd0;
    m[345] = 28'd0;
    m[346] = 28'd0;
    m[347] = 28'd0;
    m[348] = 28'd0;
    m[349] = 28'd0;
    m[350] = 28'd0;
    m[351] = 28'd0;
    m[352] = 28'd0;
    m[353] = 28'd0;
    m[354] = 28'd0;
    m[355] = 28'd0;
    m[356] = 28'd0;
    m[357] = 28'd0;
    m[358] = 28'd0;
    m[359] = 28'd0;
    m[360] = 28'd0;
    m[361] = 28'd0;
    m[362] = 28'd0;
    m[363] = 28'd0;
    m[364] = 28'd0;
    m[365] = 28'd0;
    m[366] = 28'd0;
    m[367] = 28'd0;
    m[368] = 28'd0;
    m[369] = 28'd0;
    m[370] = 28'd0;
    m[371] = 28'd0;
    m[372] = 28'd0;
    m[373] = 28'd0;
    m[374] = 28'd0;
    m[375] = 28'd0;
    m[376] = 28'd0;
    m[377] = 28'd0;
    m[378] = 28'd0;
    m[379] = 28'd0;
    m[380] = 28'd0;
    m[381] = 28'd0;
    m[382] = 28'd0;
    m[383] = 28'd0;
    m[384] = 28'd0;
    m[385] = 28'd0;
    m[386] = 28'd0;
    m[387] = 28'd0;
    m[388] = 28'd0;
    m[389] = 28'd0;
    m[390] = 28'd0;
    m[391] = 28'd0;
    m[392] = 28'd0;
    m[393] = 28'd0;
    m[394] = 28'd0;
    m[395] = 28'd0;
    m[396] = 28'd0;
    m[397] = 28'd0;
    m[398] = 28'd0;
    m[399] = 28'd0;
    m[400] = 28'd0;
    m[401] = 28'd0;
    m[402] = 28'd0;
    m[403] = 28'd0;
    m[404] = 28'd0;
    m[405] = 28'd0;
    m[406] = 28'd0;
    m[407] = 28'd0;
    m[408] = 28'd0;
    m[409] = 28'd0;
    m[410] = 28'd0;
    m[411] = 28'd0;
    m[412] = 28'd0;
    m[413] = 28'd0;
    m[414] = 28'd0;
    m[415] = 28'd0;
    m[416] = 28'd0;
    m[417] = 28'd0;
    m[418] = 28'd0;
    m[419] = 28'd0;
    m[420] = 28'd0;
    m[421] = 28'd0;
    m[422] = 28'd0;
    m[423] = 28'd0;
    m[424] = 28'd0;
    m[425] = 28'd0;
    m[426] = 28'd0;
    m[427] = 28'd0;
    m[428] = 28'd0;
    m[429] = 28'd0;
    m[430] = 28'd0;
    m[431] = 28'd0;
    m[432] = 28'd0;
    m[433] = 28'd0;
    m[434] = 28'd0;
    m[435] = 28'd0;
    m[436] = 28'd0;
    m[437] = 28'd0;
    m[438] = 28'd0;
    m[439] = 28'd0;
    m[440] = 28'd0;
    m[441] = 28'd0;
    m[442] = 28'd0;
    m[443] = 28'd0;
    m[444] = 28'd0;
    m[445] = 28'd0;
    m[446] = 28'd0;
    m[447] = 28'd0;
    m[448] = 28'd0;
    m[449] = 28'd0;
    m[450] = 28'd0;
    m[451] = 28'd0;
    m[452] = 28'd0;
    m[453] = 28'd0;
    m[454] = 28'd0;
    m[455] = 28'd0;
    m[456] = 28'd0;
    m[457] = 28'd0;
    m[458] = 28'd0;
    m[459] = 28'd0;
    m[460] = 28'd0;
    m[461] = 28'd0;
    m[462] = 28'd0;
    m[463] = 28'd0;
    m[464] = 28'd0;
    m[465] = 28'd0;
    m[466] = 28'd0;
    m[467] = 28'd0;
    m[468] = 28'd0;
    m[469] = 28'd0;
    m[470] = 28'd0;
    m[471] = 28'd0;
    m[472] = 28'd0;
    m[473] = 28'd0;
    m[474] = 28'd0;
    m[475] = 28'd0;
    m[476] = 28'd0;
    m[477] = 28'd0;
    m[478] = 28'd0;
    m[479] = 28'd0;
    m[480] = 28'd0;
    m[481] = 28'd0;
    m[482] = 28'd0;
    m[483] = 28'd0;
    m[484] = 28'd0;
    m[485] = 28'd0;
    m[486] = 28'd0;
    m[487] = 28'd0;
    m[488] = 28'd0;
    m[489] = 28'd0;
    m[490] = 28'd0;
    m[491] = 28'd0;
    m[492] = 28'd0;
    m[493] = 28'd0;
    m[494] = 28'd0;
    m[495] = 28'd0;
    m[496] = 28'd0;
    m[497] = 28'd0;
    m[498] = 28'd0;
    m[499] = 28'd0;
    m[500] = 28'd0;
    m[501] = 28'd0;
    m[502] = 28'd0;
    m[503] = 28'd0;
    m[504] = 28'd0;
    m[505] = 28'd0;
    m[506] = 28'd0;
    m[507] = 28'd0;
    m[508] = 28'd0;
    m[509] = 28'd0;
    m[510] = 28'd0;
    m[511] = 28'd0;
  end
  always_ff @(posedge clk) if (en) q <= m[a];
endmodule
