// Written by tools/mpeg_hw.py rtl: the constant tables of rtl/dsb/mpeg_l2.sv. Do not edit.
// From MAME's src/devices/sound/mpeg_audio.cpp (BSD-3-Clause, Olivier Galibert), in fixed point.
package mpeg_l2_pkg;

// cos(k pi / 64), k = 0..32, Q1.25
function automatic logic signed [26:0] cos_base(input logic [5:0] k);
  case (k)
    6'd0: cos_base = 27'sd33554432;
    6'd1: cos_base = 27'sd33514014;
    6'd2: cos_base = 27'sd33392858;
    6'd3: cos_base = 27'sd33191256;
    6'd4: cos_base = 27'sd32909693;
    6'd5: cos_base = 27'sd32548848;
    6'd6: cos_base = 27'sd32109589;
    6'd7: cos_base = 27'sd31592976;
    6'd8: cos_base = 27'sd31000253;
    6'd9: cos_base = 27'sd30332847;
    6'd10: cos_base = 27'sd29592367;
    6'd11: cos_base = 27'sd28780596;
    6'd12: cos_base = 27'sd27899491;
    6'd13: cos_base = 27'sd26951172;
    6'd14: cos_base = 27'sd25937927;
    6'd15: cos_base = 27'sd24862194;
    6'd16: cos_base = 27'sd23726566;
    6'd17: cos_base = 27'sd22533779;
    6'd18: cos_base = 27'sd21286706;
    6'd19: cos_base = 27'sd19988352;
    6'd20: cos_base = 27'sd18641844;
    6'd21: cos_base = 27'sd17250426;
    6'd22: cos_base = 27'sd15817450;
    6'd23: cos_base = 27'sd14346368;
    6'd24: cos_base = 27'sd12840725;
    6'd25: cos_base = 27'sd11304148;
    6'd26: cos_base = 27'sd9740337;
    6'd27: cos_base = 27'sd8153062;
    6'd28: cos_base = 27'sd6546145;
    6'd29: cos_base = 27'sd4923458;
    6'd30: cos_base = 27'sd3288909;
    6'd31: cos_base = 27'sd1646438;
    6'd32: cos_base = 27'sd0;
    default: cos_base = 27'sd0;
  endcase
endfunction

// MAME's scale factors, Q2.24 (63: 0)
function automatic logic signed [26:0] sf_tab(input logic [5:0] k);
  case (k)
    6'd0: sf_tab = 27'sd33554432;
    6'd1: sf_tab = 27'sd26632170;
    6'd2: sf_tab = 27'sd21137968;
    6'd3: sf_tab = 27'sd16777216;
    6'd4: sf_tab = 27'sd13316085;
    6'd5: sf_tab = 27'sd10568984;
    6'd6: sf_tab = 27'sd8388608;
    6'd7: sf_tab = 27'sd6658043;
    6'd8: sf_tab = 27'sd5284492;
    6'd9: sf_tab = 27'sd4194304;
    6'd10: sf_tab = 27'sd3329021;
    6'd11: sf_tab = 27'sd2642246;
    6'd12: sf_tab = 27'sd2097152;
    6'd13: sf_tab = 27'sd1664511;
    6'd14: sf_tab = 27'sd1321123;
    6'd15: sf_tab = 27'sd1048576;
    6'd16: sf_tab = 27'sd832255;
    6'd17: sf_tab = 27'sd660561;
    6'd18: sf_tab = 27'sd524288;
    6'd19: sf_tab = 27'sd416128;
    6'd20: sf_tab = 27'sd330281;
    6'd21: sf_tab = 27'sd262144;
    6'd22: sf_tab = 27'sd208064;
    6'd23: sf_tab = 27'sd165140;
    6'd24: sf_tab = 27'sd131072;
    6'd25: sf_tab = 27'sd104032;
    6'd26: sf_tab = 27'sd82570;
    6'd27: sf_tab = 27'sd65536;
    6'd28: sf_tab = 27'sd52016;
    6'd29: sf_tab = 27'sd41285;
    6'd30: sf_tab = 27'sd32768;
    6'd31: sf_tab = 27'sd26008;
    6'd32: sf_tab = 27'sd20643;
    6'd33: sf_tab = 27'sd16384;
    6'd34: sf_tab = 27'sd13004;
    6'd35: sf_tab = 27'sd10321;
    6'd36: sf_tab = 27'sd8192;
    6'd37: sf_tab = 27'sd6502;
    6'd38: sf_tab = 27'sd5161;
    6'd39: sf_tab = 27'sd4096;
    6'd40: sf_tab = 27'sd3251;
    6'd41: sf_tab = 27'sd2580;
    6'd42: sf_tab = 27'sd2048;
    6'd43: sf_tab = 27'sd1625;
    6'd44: sf_tab = 27'sd1290;
    6'd45: sf_tab = 27'sd1024;
    6'd46: sf_tab = 27'sd813;
    6'd47: sf_tab = 27'sd645;
    6'd48: sf_tab = 27'sd512;
    6'd49: sf_tab = 27'sd406;
    6'd50: sf_tab = 27'sd323;
    6'd51: sf_tab = 27'sd256;
    6'd52: sf_tab = 27'sd203;
    6'd53: sf_tab = 27'sd161;
    6'd54: sf_tab = 27'sd128;
    6'd55: sf_tab = 27'sd102;
    6'd56: sf_tab = 27'sd81;
    6'd57: sf_tab = 27'sd64;
    6'd58: sf_tab = 27'sd51;
    6'd59: sf_tab = 27'sd40;
    6'd60: sf_tab = 27'sd32;
    6'd61: sf_tab = 27'sd25;
    6'd62: sf_tab = 27'sd20;
    6'd63: sf_tab = 27'sd0;
    default: sf_tab = 27'sd0;
  endcase
endfunction

// the dequantisation's scale of a band parameter (1..17), Q1.24
function automatic logic signed [26:0] scale_tab(input logic [4:0] idx);
  case (idx)
    5'd1: scale_tab = 27'sd22369621;
    5'd2: scale_tab = 27'sd26843546;
    5'd3: scale_tab = 27'sd19173961;
    5'd4: scale_tab = 27'sd29826162;
    5'd5: scale_tab = 27'sd17895697;
    5'd6: scale_tab = 27'sd17318417;
    5'd7: scale_tab = 27'sd17043521;
    5'd8: scale_tab = 27'sd16909320;
    5'd9: scale_tab = 27'sd16843009;
    5'd10: scale_tab = 27'sd16810048;
    5'd11: scale_tab = 27'sd16793616;
    5'd12: scale_tab = 27'sd16785412;
    5'd13: scale_tab = 27'sd16781313;
    5'd14: scale_tab = 27'sd16779264;
    5'd15: scale_tab = 27'sd16778240;
    5'd16: scale_tab = 27'sd16777728;
    5'd17: scale_tab = 27'sd16777472;
    default: scale_tab = 27'sd0;
  endcase
endfunction

endpackage
