#!/usr/bin/env python3
"""The bus behaviour of the real 68000's micro-instructions, read from its micro- and nanocode.

The 68000 is microcoded: every instruction is a sequence of micro-instructions of two clocks
each (stretched while a bus cycle waits for DTACK). What a micro-instruction does on the bus -
whether it puts out an address (starts a bus cycle), writes, waits for the cycle to end, where
the data read goes, whether IR takes IRC (the point at which the chip looks at a pending
interrupt) and the function code - is fixed by its micro- and nanoword. fx68k (the MiSTer core's
68000, third_party/sega-model1-mister/rtl/sound/fx68k) carries both ROMs as dumped from the die; this
module reads them, with fx68k's map from micro to nano address and its decoding of the bits.

tools/m68u_ucode.py names, for each of its sync words, the real micro-instruction it stands for
and takes these attributes from here, so that m68u's bus timing is the chip's by construction.

    tools/m68_urom.py 23b 34c ...      print the attributes of some micro addresses
"""
import os
import re
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
FX = os.path.join(ROOT, "third_party", "sega-model1-mister", "rtl", "sound", "fx68k")

_micro = None
_nano = None
_map = None


def _load():
    global _micro, _nano, _map
    if _micro is not None:
        return
    _micro = [int(s, 2) for s in open(os.path.join(FX, "microrom.mem")).read().split()]
    _nano = [int(s, 2) for s in open(os.path.join(FX, "nanorom.mem")).read().split()]
    src = open(os.path.join(FX, "fx68k.sv")).read()
    body = src[src.index("module microToNanoAddr"):]
    body = body[:body.index("endmodule")]
    _map = {int(a, 16): int(b, 16) for a, b in re.findall(r"'h([0-9A-F]+): orgBase = 7'h([0-9A-F]+) ;", body)}


class Micro:
    """the bus-related bits of the micro-instruction at a micro address"""

    def __init__(self, adr):
        _load()
        self.adr = adr
        u = _micro[adr]
        n = _nano[(_map[adr >> 2] << 2) | (adr & 3)]
        self.uword, self.nword = u, n

        def nb(k, w=1):
            return (n >> k) & ((1 << w) - 1)
        aob = nb(3, 2)
        dob = (nb(56) << 1) | nb(53)
        self.start = aob != 0                 # puts an address out: a bus cycle starts
        self.write = dob != 0
        self.to_irc = nb(66) == 1
        self.to_dbin = nb(60) == 1
        self.stop = self.to_irc or self.to_dbin or self.write   # waits for the cycle's end
        self.bus_byte = nb(42) == 1           # byte-sized if the instruction is
        self.no_low, self.no_high = nb(55) == 1, nb(54) == 1    # MOVEP
        self.ir2ird = nb(67) == 1
        self.ir_irc = (u & 1) == 1            # IR <- IRC at T1
        # the exception latches (interrupt pending among them) take their inputs at T3
        self.grp1 = self.ir_irc and (((u >> 1) & 1) == 1 or ((u >> 4) & 1) == 0)
        self.fc = (u >> 15) & 3               # 00 data (program if PC-relative), 01 data, 10 program

    def __repr__(self):
        f = []
        if self.start:
            f.append("start")
        if self.write:
            f.append("write")
        if self.to_irc:
            f.append("->irc")
        if self.to_dbin:
            f.append("->dbin")
        if self.stop:
            f.append("stop")
        if self.bus_byte:
            f.append("byte?")
        if self.ir_irc:
            f.append("ir<-irc")
        if self.grp1:
            f.append("irq")
        if self.no_low or self.no_high:
            f.append("movep")
        return f"{self.adr:03x}: fc={self.fc:02b} " + " ".join(f)


if __name__ == "__main__":
    for a in sys.argv[1:]:
        print(Micro(int(a, 16)))
