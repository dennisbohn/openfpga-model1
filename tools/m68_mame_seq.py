#!/usr/bin/env python3
"""Show what MAME's 68000 does in each micro-instruction of a routine, condensed.

    tools/m68_mame_seq.py <routine> [...]     e.g. move_b_ais_dd bcc_rel8 state_interrupt

MAME 0.289's 68000 (src/devices/cpu/m68000) is generated from the real chip's micro- and
nanocode: each routine of m68000-sdf.cpp is the sequence of micro-instructions the chip runs for
one instruction, with their bus cycles. This prints one line per micro-instruction:
    <micro address> <name>  <clocks>  <what it does on the bus>  [ir<-irc] [irq] <other effects>
where the bus column is "start" for a micro-instruction that puts an address out (permStart),
then "rd->irc", "rd->dbin", "wr", "iack" for the one that completes the cycle, and the clocks are
MAME's count (a bus cycle's four clocks are counted where it completes). "irq" marks the
micro-instruction where MAME looks at pending interrupts. Branches are shown as in the source.
Reads build/m68u/mame/m68000-sdf.cpp (github.com/mamedev/mame, tag mame0289).
"""
import os
import re
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
SRC = os.path.join(ROOT, "build", "m68u", "mame", "m68000-sdf.cpp")


def routines():
    text = open(SRC).read()
    out = {}
    for m in re.finditer(r"^void m68000_device::(\w+)_df\(\)[^\n]*\n\{\n(.*?)^\}\n", text, re.S | re.M):
        out[m.group(1)] = m.group(2)
    return out


def condense(body):
    lines = []
    cur = None

    def flush():
        if cur:
            lines.append(cur)

    for raw in body.split("\n"):
        s = raw.strip()
        m = re.match(r"// ([0-9a-f]{3}) (\S+)$", s)
        if m:
            flush()
            cur = {"adr": m.group(1), "name": m.group(2), "clk": 0, "bus": [], "fx": []}
            continue
        m = re.match(r"(\w+):$", s)
        if m and not s.startswith("default"):
            flush()
            cur = None
            lines.append({"label": m.group(1)})
            continue
        if cur is None:
            if s.startswith("int "):
                continue
            if s:
                lines.append({"pre": s})
            continue
        if re.match(r"m_icount -= (\d+);", s) and raw.startswith("\tm_icount"):
            cur["clk"] += int(re.match(r"m_icount -= (\d+);", s).group(1))
        elif s.startswith("m_aob ="):
            e = s[len("m_aob ="):].strip().rstrip(";").replace("m_", "")
            cur["bus"].append("start" if e == "au" else f"start[{e}]")
        elif "read_interruptible" in s:
            sp = "cpu" if "cpu_space" in s else "op" if "opcodes" in s else "data"
            cur["bus"].append("rd" if sp != "cpu" else "iack")
            cur["sp"] = sp
        elif "write_interruptible" in s:
            cur["bus"].append("wr")
        elif s == "m_irc = m_edb;":
            cur["bus"].append("->irc")
        elif s == "m_dbin = m_edb;" and "->irc" not in cur["bus"]:
            cur["bus"].append("->dbin")
        elif s == "m_ir = m_irc;":
            cur["fx"].append("ir<-irc")
        elif "m_int_next_state" in s and "m_next_state" in s:
            cur["fx"].append("irq")
        elif s.startswith("goto ") or s.startswith("if(m_t)") or s.startswith("else"):
            cur["fx"].append(s)
        elif s.startswith("m_t =") or s.startswith("alu_") or s.startswith("sr_") or s.startswith("m_ftu =") \
                or s.startswith("m_dbout =") or s.startswith("m_au =") or s.startswith("m_at =") \
                or s.startswith("m_pc =") or s.startswith("m_da[") or s.startswith("set_") or s.startswith("m_sr ") \
                or s.startswith("m_alub") or s.startswith("m_movem") or s.startswith("m_aluo") or s.startswith("m_dcr") \
                or s.startswith("m_dt "):
            cur["fx"].append(s.rstrip(";"))
    flush()
    return lines


def show(name, rt):
    body = rt.get(name) or rt.get(name + "_df")
    if body is None:
        print(f"{name}: no such routine")
        return
    print(f"== {name}")
    total = 0
    for l in condense(body):
        if "label" in l:
            print(f"  {l['label']}:")
        elif "pre" in l:
            print(f"      {l['pre']}")
        else:
            total += l["clk"]
            bus = " ".join(l["bus"])
            if l.get("sp") == "op":
                bus = bus.replace("rd", "fetch")
            print(f"    {l['adr']} {l['name']:6s} {l['clk']:2d}  {bus:16s} {'; '.join(l['fx'])}")
    print(f"  (clocks along the straight line: {total})")


def main():
    rt = routines()
    for n in sys.argv[1:]:
        show(n, rt)


if __name__ == "__main__":
    main()
