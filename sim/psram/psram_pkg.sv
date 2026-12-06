// SPDX-License-Identifier: GPL-3.0-or-later
//
// psram_pkg: what the chip model and its testbench share: the contents a die holds before
// anything is written to it (so the testbench knows every word from the start).
package psram_pkg;
    function automatic logic [15:0] init_hw(input int die, input logic [21:0] adr);
        logic [31:0] x;
        x = {10'd0, adr} ^ (die != 0 ? 32'h9E3779B9 : 32'h7F4A7C15);
        x = x ^ (x << 13);
        x = x ^ (x >> 17);
        x = x ^ (x << 5);
        return x[15:0] ^ x[31:16];
    endfunction
endpackage
