#!/usr/bin/env python3
"""The microprogram of fpe (rtl/fpe/fpe.sv): the Model 1 geometry, as MAME's push_object
computes it (model1_v.cpp), for one display list's objects.

    tools/fpe_ucode.py             writes build/fpe/um0.mem .. um3.mem, rf.mem, listing.txt

What it does per job (an object with the view state it is drawn under, see sim/fpe/gen_test.py
for the job's layout): transform the polygon records' points and normals, project the points,
drop back faces, light the rest, and write one twelve-word quad per polygon that MAME would
hand to its frustum clipper. Not in it yet: the clipper itself, the colour tables, direct
polygons, polygon RAM, and reading the game's own display list commands.

THE ASSEMBLER SCHEDULES. A float result arrives seven words after its operation, an integer
result with the next word. The program below is written in the order of the data flow; the
operations between two labels, branches or jumps form a block, and within a block the
assembler places each operation into the first word in which its operands have arrived and no
earlier operation's meaning would change (a slot is not overwritten before its readers, two
writes to a slot keep their order). Where nothing is ready it places a no-operation. Before a
label, a branch or a jump everything on its way is waited for.

Tests are written without branches where possible: a comparison latches flags, and the
following conditional moves (cmov) write or do not write.
"""
import os
import struct
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
OUT = os.path.join(ROOT, "build", "fpe")
UA = 11

FIELDS = {"addr": (0, 11), "seq": (11, 3), "cond": (14, 4), "inv": (18, 1), "ca": (19, 8),
          "ax": (27, 1), "cb": (28, 8), "bx": (36, 1), "cd": (37, 8), "dx": (45, 1), "op": (46, 4),
          "bsrc": (50, 2), "we": (52, 1), "mar": (53, 1), "mem": (54, 2), "minc": (56, 1),
          "cmp": (57, 1), "xop": (58, 3), "sh": (61, 5), "cw": (66, 3), "rep": (72, 5)}
HIGH = {"ca": 69, "cb": 70, "cd": 71}    # bit 8 of the register file addresses
NEXT, JUMP, CALL, RET, DISP, BR, HALT = 0, 1, 2, 3, 4, 5, 7
FLT, FEQ, FLE, IZ, IN, DIVBUSY, FPBUSY = 1, 2, 3, 4, 5, 6, 7        # branch conditions
IF_LT, IF_NLT, IF_NEG, IF_NNEG, IF_Z, IF_NZ = 1, 2, 3, 4, 5, 6      # conditional moves
FADD, FSUB, FMUL, FDIV, F2I, FSQRT = 1, 2, 3, 4, 5, 6
ADD, SUB, AND, OR, XOR, PASS, SHR, SHL = 8, 9, 10, 11, 12, 13, 14, 15
B_RF, B_MDR, B_CONST, B_MAR = 0, 1, 2, 3
FP_LAT = int(os.environ.get("FPE_LAT", "7"))  # (FPE_LAT: an estimate with shorter float units)                               # words from a float operation to its result
DIV_T = 34                               # words a division keeps the divider (an estimate:
                                         # the divide word itself waits if it is too low)
NEVER = 1 << 30
DUAL = os.environ.get("FPE_DUAL") == "1"
# a product arrives four words after its multiply (rtl/fpe/fpe_mul.sv, 2026-11-22), the other float results
# after FP_LAT; a multiply must not be three words after another float operation (their results would be
# written in the same clock: the hardware would hold the multiply a clock)
FP_LAT_MUL = int(os.environ.get("FPE_LAT_MUL", "4"))
# float to integer is logic only: its result arrives three words after it (fpe.sv, 2026-11-22); it must not
# be four words after an addition or one after a multiply (results written in the same clock)
FP_LAT_F2I = FP_LAT_MUL             # float to integer goes through the multiplier (2026-11-23): a multiply to the timing
# WP: an integer write is not placed in the word in which a float result is written (the one write port: the
# hardware would hold the word a clock, fpe.sv w_wait); FPE_WP=0 places it anyway (2026-11-22)
WP = os.environ.get("FPE_WP", "1") == "1"
FLOAT_OPS = (1, 2, 3, 4, 5, 6)
# RELAX: a forward branch or jump and a label do not wait for every result on its way: the target gets the
# arrival times of what is still coming (the later of all paths into it) and waits only for what it reads.
# Backward jumps, dispatches, calls still wait for everything (2026-11-22); FPE_RELAX=0: the old way
RELAX = os.environ.get("FPE_RELAX", "0") == "1"
# FPE_RECIP=1: one division per point (1/z, then two multiplications), as the MiSTer core does;
# otherwise x/z and y/z as MAME divides
RECIP = os.environ.get("FPE_RECIP") == "1"

# memory map of the engine's bus (32-bit words)
JOB_BASE, LP_BASE, OUT_BASE = 0x800000, 0x801000, 0x802000
JOB_WORDS, QUAD_WORDS = 25, 12


def P(role, field):
    """word `field` of the point that index register `role` names"""
    return ("P", role, field)


class Op:
    def __init__(self, comment, fields, reads, writes, div=False, gate=False):
        self.comment, self.f, self.reads, self.writes = comment, fields, list(reads), list(writes)
        self.div, self.gate = div, gate


class Asm:
    def __init__(self):
        self.words = {}                  # address -> (fields, comment)
        self.labels = {}
        self.loc = 0
        self.slots = {}                  # name -> register file address
        self.rf = [0] * 512
        self.consts = {}
        self.block = []
        self.t = 0                       # words since the last label
        self.ready = {}                  # key -> word time at which it can be read
        self.flag_t = self.key_t = 0
        self.div_free = 0
        self.div_issue = -10             # word time of the last divide (a gate needs it 2 back)
        self.nm_t = set()                # word times of additions and subtractions
        self.mu_t = set()                # word times of multiplies
        self.fw_t = set()                # word times in which a float result is written
        self.div_out = {}                # quotients the divider still owes: key -> None
        self.pending = {}                # label -> divider state at the branches that go there
        self.dead = False                # the last word was a jump: no falling through
        self.tables = 0x700
        self.nops = 0

    # ---- register file
    def slot(self, name, value=None):
        assert name not in self.slots, name
        adr = len(self.slots)
        if adr >= 0x80:                  # 080-0FF are the sixteen points
            adr += 0x80
        assert adr < 0x200, "register file full"
        self.slots[name] = adr
        if value is not None:
            self.rf[adr] = value & 0xffffffff
        return adr

    def cf(self, x):
        return self.cu(struct.unpack("<I", struct.pack("<f", x))[0])

    def cu(self, v):
        if v not in self.consts:
            self.consts[v] = self.slot(f"const_{v:08x}", v)
        return self.consts[v]

    # ---- words
    def _raw(self, comment="", **f):
        assert self.loc not in self.words and self.loc < self.tables, hex(self.loc)
        self.words[self.loc] = (f, comment)
        self.loc += 1
        self.t += 1

    def _nop(self):
        """a clock of waiting: the word before it lasts a clock longer if it is a wait too"""
        self.nops += 1
        prev = self.words.get(self.loc - 1)
        # not when this word is a label's: a jump there must wait as well
        if prev is not None and self.loc not in self.labels.values() and \
                prev[1] == "" and set(prev[0]) <= {"rep"} and prev[0].get("rep", 0) < 31:
            prev[0]["rep"] = prev[0].get("rep", 0) + 1
            self.t += 1
            return
        self._raw("")

    @staticmethod
    def _operand(f, which, x, keys):
        if isinstance(x, tuple):
            _, role, field = x
            f["c" + which] = role << 3 | field
            f[which + "x"] = 1
            keys.append(("X", role))
        else:
            f["c" + which] = x

    def op(self, comment, f, reads=(), writes=(), div=False, gate=False):
        self.block.append(Op(comment, f, reads, writes, div, gate))
        self.dead = False

    def flush(self):
        """place the block's operations into words"""
        ops, n = self.block, len(self.block)
        self.block = []
        if not n:
            return
        earliest = [0] * n
        preds = [[] for _ in ops]        # (i, d): this one not before word(i) + d
        last_write = {}
        readers = {}
        last_div = None
        owed = dict(self.div_out)        # quotient -> the divide that frees it, or None
        for j, o in enumerate(ops):
            if o.div or o.gate:
                if last_div is None:
                    earliest[j] = max(earliest[j], self.div_free)
                else:
                    preds[j].append((last_div, DIV_T))
                for q in owed:           # the divider is free again: the quotients before
                    if owed[q] is None:  # this one have been written
                        owed[q] = j
                if o.div:
                    last_div = j
            for r in o.reads:
                if r in owed:
                    assert owed[r] is not None, f"{o.comment}: quotient read before wait_div"
                    preds[j].append((owed[r], 1))
                elif r in last_write:
                    i, lat = last_write[r]
                    preds[j].append((i, lat))
                else:
                    earliest[j] = max(earliest[j], self.ready.get(r, 0))
                readers.setdefault(r, []).append(j)
            for w, lat in o.writes:
                for i in readers.get(w, []):
                    if i != j:
                        preds[j].append((i, 1))
                if w in last_write:
                    i, lat_i = last_write[w]
                    preds[j].append((i, max(1, lat_i - lat + 1)))
                else:
                    earliest[j] = max(earliest[j], self.ready.get(w, 0) - lat + 1)
                last_write[w] = (j, lat)
                readers[w] = []
                if lat >= NEVER:
                    owed[w] = None
                else:
                    owed.pop(w, None)
        done = [None] * n
        left = n
        while left:
            pick = None
            for j in range(n):
                if done[j] is None and self.t >= earliest[j] and \
                        not (ops[j].f.get("op") in (FMUL, F2I) and self.t - 3 in self.nm_t) and \
                        not (WP and ops[j].f.get("we") and ops[j].f.get("op", 0) not in FLOAT_OPS and \
                             self.t in self.fw_t) and \
                        all(done[i] is not None and self.t >= done[i] + d for i, d in preds[j]):
                    pick = j
                    break
            # nothing else can go now, nor before the divider is expected to be done: the wait
            # for the divider goes now and the hardware holds it, instead of words of waiting
            # (at least two words after the divide, which the sequencer must have seen)
            soonest = NEVER
            for j in range(n):
                if done[j] is None and not ops[j].gate and all(done[i] is not None for i, _ in preds[j]):
                    soonest = min(soonest, max([earliest[j]] + [done[i] + d for i, d in preds[j]]))
            if pick is None and soonest >= self.div_free:
                for j in range(n):
                    if done[j] is None and ops[j].gate and self.t >= self.div_issue + 2 and \
                            all(done[i] is not None and self.t >= done[i] + (2 if ops[i].div else d)
                                for i, d in preds[j]):
                        pick = j
                        break
            if pick is None:
                self._nop()
                continue
            o = ops[pick]
            done[pick] = self.t
            if o.f.get("op") in (FADD, FSUB):
                self.nm_t.add(self.t)
                self.fw_t.add(self.t + FP_LAT - 1)
            elif o.f.get("op") in (FMUL, F2I):
                self.mu_t.add(self.t)
                self.fw_t.add(self.t + FP_LAT_MUL - 1)
            # FPE_DUAL=1: an ESTIMATE only (the words are not a program): a second operation of the other kind (a float
            # one beside an integer or memory one) goes into the same word when its operands are there (2026-11-22)
            if DUAL and not o.div and not o.gate:
                fl = o.f.get("op", 0) in (1, 2, 3, 4, 5, 6)
                for j in range(n):
                    if done[j] is None and j != pick and not ops[j].div and not ops[j].gate and self.t >= earliest[j]                             and (ops[j].f.get("op", 0) in (1, 2, 3, 4, 5, 6)) != fl                             and not (ops[j].f.get("mem") and o.f.get("mem"))                             and all(done[i] is not None and self.t >= done[i] + d for i, d in preds[j]):
                        done[j] = self.t
                        left -= 1
                        if ops[j].f.get("cmp"):
                            self.flag_t = max(self.flag_t, self.t + 2)
                        break
            if o.f.get("cmp"):
                self.flag_t = max(self.flag_t, self.t + 2)
            if o.f.get("xop") == 3:
                self.key_t = max(self.key_t, self.t + 2)
            if o.div:
                self.div_free = self.t + DIV_T
                self.div_issue = self.t
            f = dict(o.f)
            if o.gate:
                f["addr"] = self.loc     # repeats itself while the divider is busy
                self.div_free = self.t
            self._raw(o.comment, **f)
            left -= 1
        for w, (j, lat) in last_write.items():
            if lat < NEVER:
                self.ready[w] = done[j] + lat
        self.div_out = {q: None for q in owed if owed[q] is None}
        for q, j in owed.items():
            if j is not None:            # freed by a later divide or a gate of this block
                self.ready[q] = done[j] + 1

    def _carry(self):
        """what is still coming, relative to the next word: ready times, float writes, recent float ops"""
        t1 = self.t
        return ({w: v - t1 for w, v in self.ready.items() if v < NEVER and v > t1},
                {x - t1 for x in self.nm_t if x - t1 >= -3},
                {x - t1 for x in self.fw_t if x >= t1})

    def sync(self, also=0):
        """wait until everything on its way has arrived"""
        self.flush()
        need = max([also] + [v for v in self.ready.values() if v < NEVER])
        while self.t < need:
            self._nop()

    def label(self, name):
        if RELAX:
            self.flush()
        else:
            self.sync()
        assert name not in self.labels, name
        self.labels[name] = self.loc
        # how long the divider is still busy and what it still owes, as the paths that come
        # here leave it (a branch target defined later is not reached from the code before it)
        states = list(self.pending.pop(name, []))
        if not self.dead:
            states.append((max(0, self.div_free - self.t), dict(self.div_out)) + (self._carry() if RELAX else ()))
        self.div_free = max([st[0] for st in states], default=0)
        self.div_out = {}
        for st in states:
            self.div_out.update(st[1])
        self.t = 0
        self.nm_t = set()
        self.mu_t = set()
        self.fw_t = set()
        self.div_issue = -1              # a divide may be the word before this one
        self.ready = {}
        for st in states:                # (RELAX) the later arrival of each path
            if len(st) > 2:
                for w, v in st[2].items():
                    self.ready[w] = max(self.ready.get(w, 0), v)
                self.nm_t |= st[3]
                self.fw_t |= st[4]
        self.flag_t = self.key_t = 0
        self.dead = False

    # ---- float
    def _fp(self, op, name, d, a, b):
        f, reads, wk = {"op": op}, [a, b], []
        self._operand(f, "a", a, reads)
        self._operand(f, "b", b, reads)
        self._operand(f, "d", d, wk)
        lat = FP_LAT_MUL if op == FMUL else FP_LAT_F2I if op == F2I else FP_LAT
        self.op(name, f, reads + wk, [(d, lat)])

    def fadd(self, d, a, b):
        self._fp(FADD, "fadd", d, a, b)

    def fsub(self, d, a, b):
        self._fp(FSUB, "fsub", d, a, b)

    def fmul(self, d, a, b):
        self._fp(FMUL, "fmul", d, a, b)

    def f2i(self, d, b):
        self._fp(F2I, "f2i", d, b, b)

    def fdiv(self, d, a, b):
        f, reads, wk = {"op": FDIV}, [a, b], []
        self._operand(f, "a", a, reads)
        self._operand(f, "b", b, reads)
        self._operand(f, "d", d, wk)
        self.op("fdiv", f, reads + wk, [(d, NEVER)], div=True)

    def fsqrt(self, d, b):
        """the square root, in the divider's place: it waits for the divider and the divider
        for it, and its result is read after wait_div like a quotient"""
        f, reads, wk = {"op": FSQRT}, [b], []
        self._operand(f, "b", b, reads)
        self._operand(f, "d", d, wk)
        self.op("fsqrt", f, reads + wk, [(d, NEVER)], div=True)

    def wait_div(self):
        """a word that repeats until the divider has delivered; every quotient can be read
        after it. It is placed where the divider is expected to be done, so that it does not
        hold up the operations around it."""
        self.op("wait for the divider", {"seq": BR, "cond": DIVBUSY}, gate=True)

    # ---- integer
    def iop(self, name, op, d=None, a=None, b=None, const=None, sh=0, cmp=0, mar=0, key=0, cw=0):
        f = {"op": op, "sh": sh, "cmp": cmp, "mar": mar, "cw": cw}
        reads, writes = [], []
        if a is not None:
            reads.append(a)
            self._operand(f, "a", a, reads)
        if const is not None:
            assert 0 <= const < 256
            f["cb"] = const
            f["bsrc"] = B_CONST
        elif b == "MAR":
            f["bsrc"] = B_MAR
            reads.append("MAR")
        elif b == "MDR":
            f["bsrc"] = B_MDR
            reads.append("MDR")
        elif b is not None:
            reads.append(b)
            self._operand(f, "b", b, reads)
        if d is not None:
            self._operand(f, "d", d, reads)
            f["we"] = 1
            writes.append((d, 1))
            if cw:
                reads += [d, "FLG"]
        if cmp:
            writes.append(("FLG", 1))
        if mar:
            writes.append(("MAR", 1))
        if key:
            f["xop"] = 3
            writes.append(("KEY", 2))
        self.op(name, f, reads, writes)

    def mov(self, d, b):
        self.iop("mov", PASS, d=d, b=b)

    def cmov(self, cw, d, b):
        """d <- b if the flags of the last comparison say so"""
        self.iop("cmov", PASS, d=d, b=b, cw=cw)

    def cmpf(self, a, b):
        """flags of the floats a and b: LT a < b"""
        self.iop("compare", PASS, a=a, b=b, cmp=1)

    def tst(self, b):
        """flags of an integer: Z zero, NEG negative"""
        self.iop("test", PASS, b=b, cmp=1)

    def setmar(self, b):
        self.iop("MAR <-", PASS, b=b, mar=1)

    # ---- memory
    def rd(self):
        self.op("read", {"mem": 1, "minc": 1}, ["MAR"], [("MAR", 1), ("MDR", 1)])

    def rd_store(self, d):
        """store the word read last, read the next"""
        f, wk = {"op": PASS, "bsrc": B_MDR, "we": 1, "mem": 1, "minc": 1}, []
        self._operand(f, "d", d, wk)
        self.op("store, read", f, ["MDR", "MAR"] + wk, [(d, 1), ("MAR", 1), ("MDR", 1)])

    def store(self, d):
        self.iop("store", PASS, d=d, b="MDR")

    def wr(self, b):
        f, reads = {"mem": 2, "minc": 1}, [b, "MAR"]
        self._operand(f, "b", b, reads)
        self.op("write", f, reads, [("MAR", 1)])

    # ---- index registers
    def xswap(self, i, j):
        self.op(f"exchange X{i} X{j}", {"xop": 2, "cd": i | j << 3}, [("X", i), ("X", j)],
                [(("X", i), 2), (("X", j), 2)])

    def xset(self, i, v):
        """X[i] <- the point number v"""
        self.op(f"X{i} <- {v}", {"xop": 1, "cd": i | v << 3}, [], [(("X", i), 2)])

    def xload(self, i, b, sh=0):
        """X[i] <- bits sh+3..sh of the register b"""
        f, reads = {"op": SHR, "sh": sh, "xop": 4, "cd": i}, [b]
        self._operand(f, "b", b, reads)
        self.op(f"X{i} <- {b} >> {sh}", f, reads, [(("X", i), 2)])

    # ---- flow
    def br(self, cond, target, inv=0):
        if RELAX and target not in self.labels:
            self.flush()
        else:
            self.sync()
        while self.t < self.flag_t:
            self._nop()
        self._raw(f"branch to {target}", seq=BR, cond=cond, inv=inv, addr=target)
        if target not in self.labels:
            self.pending.setdefault(target, []).append((max(0, self.div_free - self.t), dict(self.div_out)) +
                                                       (self._carry() if RELAX else ()))

    def jmp(self, target):
        if RELAX and target not in self.labels:
            self.flush()
        else:
            self.sync()
        self._raw(f"jump to {target}", seq=JUMP, addr=target)
        if target not in self.labels:
            self.pending.setdefault(target, []).append((max(0, self.div_free - self.t), dict(self.div_out)) +
                                                       (self._carry() if RELAX else ()))
        self.dead = True

    def call(self, target):
        """a subroutine: everything on its way arrives first, the routine starts and ends
        with nothing in flight (ret waits as well)"""
        self.sync()
        assert not self.div_out, "a call with quotients owed"
        self._raw(f"call {target}", seq=CALL, addr=target)
        self.t = 0
        self.div_issue = -1
        self.ready = {}
        self.flag_t = self.key_t = 0

    def ret(self):
        self.sync()
        self._raw("return", seq=RET)
        self.dead = True

    def halt(self):
        self.sync()
        self._raw("halt", seq=HALT)
        self._raw("", seq=JUMP, addr=self.loc)
        self.dead = True

    def dispatch(self, targets):
        """sixteen-way jump on the key register; targets for the keys 0, 1, 2, ..."""
        self.sync()
        while self.t < self.key_t:
            self._nop()
        base = self.tables
        self.tables += 16
        self._raw("dispatch", seq=DISP, addr=base)
        for k in range(16):
            tgt = targets[k] if k < len(targets) else None
            self.words[base + k] = ({"seq": JUMP, "addr": tgt} if tgt else {"seq": HALT}, f"key {k}")
        self.dead = True

    def encode(self, f):
        v = 0
        for k, x in f.items():
            if isinstance(x, str):
                x = self.labels[x]
            lsb, width = FIELDS[k]
            if k in HIGH and x >= 0x100:
                assert x < 0x200, (k, x)
                v |= 1 << HIGH[k]
                x &= 0xff
            assert 0 <= x < (1 << width), (k, x)
            v |= x << lsb
        return v


OLD0, OLD1, NEW0, NEW1 = 0, 1, 2, 3      # the roles of the four points = index registers
PX, PY, PZ, SX, SY = 0, 1, 2, 3, 4       # words of a point


def program():
    a = Asm()
    M = [a.slot(f"M{k}") for k in range(12)]
    XC, YC, ZX, ZY, VX, VY = (a.slot(n) for n in ("XC", "YC", "ZOOMX", "ZOOMY", "VIEWX", "VIEWY"))
    LIGHT = [a.slot(n) for n in ("LX", "LY", "LZ")]
    CMD, PADR, SIZE, TEX, JOBP, OUTP, FLAGS, OLDZ = (
        a.slot(n) for n in ("CMD", "PADR", "SIZE", "TEX", "JOBP", "OUTP", "FLAGS", "OLDZ"))
    RN = [a.slot(f"RN{k}") for k in range(3)]       # the record as read: normal, two points
    R0 = [a.slot(f"R0{k}") for k in range(3)]
    R1 = [a.slot(f"R1{k}") for k in range(3)]
    TN = [a.slot(f"TN{k}") for k in range(3)]       # the normal, transformed
    NN = [a.slot(f"NN{k}") for k in range(3)]       # ... and of length one
    LA, LD, LS, LPW = (a.slot(n) for n in ("LA", "LD", "LS", "LPOWER"))
    Q = [a.slot(f"Q{k}") for k in range(4)]         # x/z, y/z of the two new points
    DET, DIF, DIFP, SPEC, SV, LN, LUM, LINK, ZK, ZMIN, ZMAX, TYPE = (
        a.slot(n) for n in ("DET", "DIF", "DIFP", "SPEC", "SV", "LN", "LUM", "LINK", "ZK", "ZMIN",
                            "ZMAX", "TYPE"))
    XT = [a.slot(f"XT{k}") for k in range(27)]      # the transform's products
    T = [a.slot(f"T{k}") for k in range(34)]
    C0, C1, CHALF, C1P5, C2, C255 = (a.cf(x) for x in (0.0, 1.0, 0.5, 1.5, 2.0, 255.0))
    CMAGIC, C1000, C4000, CFFFF = (a.cu(x) for x in (0x5f3759df, 0x1000, 0x4000, 0xffffffff))
    CJOB, CLP, COUT = a.cu(JOB_BASE), a.cu(LP_BASE), a.cu(OUT_BASE)
    SPEC_EN = a.slot("SPEC_EN", 1)

    def transform(raw_points, roles, normal):
        """M * point + translation for the points, M * normal; written level by level"""
        t = iter(XT)
        prod = []
        for raw in raw_points:
            prod.append([[next(t) for _ in range(3)] for _ in range(3)])
        nprod = [[next(t) for _ in range(3)] for _ in range(3)] if normal else None
        for raw, pr in zip(raw_points, prod):                 # the products
            for row in range(3):
                for col in range(3):
                    a.fmul(pr[row][col], M[row + 3 * col], raw[col])
        if normal:
            for row in range(3):
                for col in range(3):
                    a.fmul(nprod[row][col], RN[col], M[row + 3 * col])
        groups = prod + ([nprod] if normal else [])
        for pr in groups:                                     # (x + y)
            for row in range(3):
                a.fadd(pr[row][0], pr[row][0], pr[row][1])
        for pr in prod:                                       # ... + z
            for row in range(3):
                a.fadd(pr[row][0], pr[row][0], pr[row][2])
        if normal:
            for row in range(3):
                a.fadd(TN[row], nprod[row][0], nprod[row][2])
        for pr, role in zip(prod, roles):                     # ... + translation
            for row in range(3):
                a.fadd(P(role, row), pr[row][0], M[9 + row])

    def screen(role, qx, qy, tmp):
        """pixel of a projected point; a point behind the eye gets 0, 0"""
        a.fmul(tmp[0], qx, ZX)
        a.fmul(tmp[1], qy, ZY)
        a.fadd(tmp[0], tmp[0], VX)
        a.fadd(tmp[1], tmp[1], VY)
        a.fadd(tmp[0], XC, tmp[0])
        a.fsub(tmp[1], YC, tmp[1])
        a.f2i(P(role, SX), tmp[0])
        a.f2i(P(role, SY), tmp[1])
        a.cmpf(C0, P(role, PZ))                               # 0 < z ?
        a.cmov(IF_NLT, P(role, SX), C0)
        a.cmov(IF_NLT, P(role, SY), C0)

    # ------------------------------------------------------------ start, next job
    a.mov(JOBP, CJOB)
    a.mov(OUTP, COUT)
    a.mov(OLDZ, C0)
    a.label("JOB")
    a.setmar(JOBP)
    a.rd()
    job = [CMD] + M + [XC, YC, ZX, ZY, VX, VY] + LIGHT + [PADR, SIZE, TEX]
    assert len(job) == JOB_WORDS
    for d in job[:-1]:
        a.rd_store(d)
    a.store(job[-1])
    a.mov(JOBP, "MAR")
    a.tst(CMD)
    a.br(IZ, "END")
    a.tst(SIZE)
    a.cmov(IF_Z, SIZE, CFFFF)                                 # size 0: no limit

    RC = [a.slot("RC0"), a.slot("RC1")]             # 1/z of the two new points

    def div_start(k, role):
        """start point k's perspective division"""
        if RECIP:
            a.fdiv(RC[k], C1, P(role, PZ))
        else:
            a.fdiv(Q[2 * k], P(role, PX), P(role, PZ))
            a.fdiv(Q[2 * k + 1], P(role, PY), P(role, PZ))

    def div_finish(k, role, tmp):
        """... and its pixel, once the divider has delivered"""
        if RECIP:
            a.fmul(Q[2 * k], P(role, PX), RC[k])
            a.fmul(Q[2 * k + 1], P(role, PY), RC[k])
        screen(role, Q[2 * k], Q[2 * k + 1], tmp)

    # the object's first two points
    a.setmar(PADR)
    a.rd()
    for d in R0 + R1[:2]:
        a.rd_store(d)
    a.store(R1[2])
    a.iop("add #", ADD, d=PADR, a=PADR, const=6)
    transform([R0, R1], [NEW0, NEW1], normal=False)
    div_start(0, NEW0)
    div_start(1, NEW1)
    a.wait_div()
    div_finish(0, NEW0, T[0:2])
    div_finish(1, NEW1, T[2:4])
    a.sync()
    a.xswap(OLD0, NEW0)
    a.xswap(OLD1, NEW1)

    # ------------------------------------------------------------ one polygon record
    a.label("REC")
    a.tst(SIZE)
    a.br(IZ, "JOB")
    a.iop("sub #", SUB, d=SIZE, a=SIZE, const=1)
    a.setmar(PADR)
    a.rd()
    for d in [FLAGS] + RN + R0 + R1[:2]:
        a.rd_store(d)
    a.store(R1[2])
    a.iop("and #", AND, d=TYPE, a=FLAGS, const=3, cmp=1)      # type 0 ends the object
    a.br(IZ, "JOB")
    a.iop("add #", ADD, d=T[30], a=TEX, const=1)
    a.iop("and", AND, a=FLAGS, b=C1000, cmp=1)
    a.cmov(IF_NZ, TEX, T[30])
    a.iop("xor #", XOR, a=TYPE, const=2, cmp=1)               # type 2: one point, twice
    for k in range(3):
        a.cmov(IF_Z, R1[k], R0[k])

    transform([R0, R1], [NEW0, NEW1], normal=True)
    div_start(0, NEW0)
    if RECIP:
        div_start(1, NEW1)

    # in the divider's shadow: the back-face test's determinant of old 1, old 0, new 0
    p1, p2, p3 = OLD1, OLD0, NEW0
    d1 = T[0:3]
    d2 = T[3:6]
    for k in range(3):
        a.fsub(d1[k], P(p2, k), P(p1, k))
    for k in range(3):
        a.fsub(d2[k], P(p3, k), P(p1, k))
    m = T[6:12]
    a.fmul(m[0], d1[1], d2[2])
    a.fmul(m[1], d2[1], d1[2])
    a.fmul(m[2], d1[2], d2[0])
    a.fmul(m[3], d2[2], d1[0])
    a.fmul(m[4], d1[0], d2[1])
    a.fmul(m[5], d2[0], d1[1])
    for k in range(3):
        a.fsub(m[2 * k], m[2 * k], m[2 * k + 1])
    for k in range(3):
        a.fmul(m[2 * k], P(p1, k), m[2 * k])
    a.fadd(DET, m[0], m[2])
    a.fadd(DET, DET, m[4])

    # the normal to length one: Newton's reciprocal square root, three steps. The first is
    # done before it is known whether the record gives a quad: it costs nothing here.
    n2, y, h, w = T[12], T[13], T[14], T[15]
    sq = T[16:19]

    def newton():
        a.fmul(w, y, y)
        a.fmul(w, h, w)
        a.fsub(w, C1P5, w)
        a.fmul(y, y, w)

    for k in range(3):
        a.fmul(sq[k], TN[k], TN[k])
    a.fadd(n2, sq[0], sq[1])
    a.fadd(n2, n2, sq[2])
    a.iop("shr", SHR, d=w, b=n2, sh=1)
    a.iop("sub", SUB, d=y, a=CMAGIC, b=w)
    a.fmul(h, CHALF, n2)
    newton()

    # does the record give a quad? Not without a link, and not a back face.
    a.iop("shr", SHR, d=LINK, b=FLAGS, sh=8)
    a.iop("and #", AND, d=LINK, a=LINK, const=3, cmp=1)
    a.br(IZ, "SHORT")
    a.iop("and", AND, a=FLAGS, b=C4000, cmp=1)
    a.br(IZ, "LIT", inv=1)
    a.cmpf(C0, DET)                                           # 0 < determinant: a back face
    a.br(FLT, "SHORT")

    a.label("LIT")
    if not RECIP:
        div_start(1, NEW1)
    newton()
    newton()
    for k in range(3):
        a.fmul(NN[k], TN[k], y)

    # light: ambient + diffuse * max(0, N.L) + specular, as brightness 0..63
    lm = T[20]
    a.iop("shr", SHR, d=lm, b=FLAGS, sh=17)
    a.iop("and #", AND, d=lm, a=lm, const=15)
    a.iop("shl", SHL, d=lm, b=lm, sh=2)
    a.iop("add", ADD, a=lm, b=CLP, mar=1)
    a.rd()
    for d in (LA, LD, LS):
        a.rd_store(d)
    a.store(LPW)
    dl = T[21:24]
    for k in range(3):
        a.fmul(dl[k], NN[k], LIGHT[k])
    a.fadd(DIF, dl[0], dl[1])
    a.fadd(DIF, DIF, dl[2])
    a.mov(DIFP, DIF)
    a.cmpf(DIF, C0)
    a.cmov(IF_LT, DIFP, C0)                                   # max(0, N.L)
    # specular: (2 N.L Nz - Lz) to the power 1, 2, 4 or 8, times the mode's scale, at most 1
    s1, s2 = T[24], T[25]
    a.fmul(SV, C2, DIF)
    a.fmul(SV, SV, NN[2])
    a.fsub(SV, SV, LIGHT[2])
    a.mov(s1, SV)
    for power in (2, 4, 7):
        a.fmul(s2, s1, s1)
        a.iop("sub #", SUB, a=LPW, const=power, cmp=1)
        a.cmov(IF_NNEG, s1, s2)
    a.fmul(SPEC, s1, LS)
    a.cmpf(C1, SPEC)
    a.cmov(IF_LT, SPEC, C1)
    a.tst(SPEC_EN)
    a.cmov(IF_Z, SPEC, C0)
    a.tst(LPW)
    a.cmov(IF_Z, SPEC, C0)
    a.cmpf(C0, LS)
    a.cmov(IF_NLT, SPEC, C0)
    a.cmpf(C0, SV)
    a.cmov(IF_NLT, SPEC, C0)
    a.fmul(LN, LD, DIFP)
    a.fadd(LN, LA, LN)
    a.fadd(LN, LN, SPEC)
    a.cmpf(C1, LN)
    a.cmov(IF_LT, LN, C1)                                     # min(1, light)
    li = T[26]
    a.fmul(li, C255, LN)
    a.f2i(li, li)
    a.iop("shr", SHR, d=LUM, b=li, sh=2)
    a.tst(li)
    a.cmov(IF_NEG, LUM, C0)

    div_finish(0, NEW0, T[27:29])
    a.wait_div()
    div_finish(1, NEW1, T[29:31])

    # its depth for the sort: the least or the greatest z of the four points, the depth of
    # the quad before it, or zero
    a.mov(ZMIN, P(OLD1, PZ))
    a.mov(ZMAX, P(OLD1, PZ))
    for role in (OLD0, NEW0, NEW1):
        a.cmpf(P(role, PZ), ZMIN)
        a.cmov(IF_LT, ZMIN, P(role, PZ))
        a.cmpf(ZMAX, P(role, PZ))
        a.cmov(IF_LT, ZMAX, P(role, PZ))
    zm = T[31]
    a.iop("shr", SHR, d=zm, b=FLAGS, sh=10)
    a.iop("and #", AND, d=zm, a=zm, const=3)
    a.mov(ZK, OLDZ)
    a.iop("xor #", XOR, a=zm, const=1, cmp=1)
    a.cmov(IF_Z, ZK, ZMIN)
    a.iop("xor #", XOR, a=zm, const=2, cmp=1)
    a.cmov(IF_Z, ZK, ZMAX)
    a.iop("xor #", XOR, a=zm, const=3, cmp=1)
    a.cmov(IF_Z, ZK, C0)
    a.cmov(IF_NZ, OLDZ, ZK)                                   # zero does not become the depth kept

    a.setmar(OUTP)
    for role in (OLD1, OLD0, NEW0, NEW1):
        a.wr(P(role, SX))
        a.wr(P(role, SY))
    a.wr(ZK)
    a.wr(LUM)
    a.wr(TEX)
    mo = T[32]
    a.iop("shr", SHR, d=mo, b=FLAGS, sh=13)
    a.iop("and #", AND, d=mo, a=mo, const=1)
    a.wr(mo)
    a.mov(OUTP, "MAR")
    a.jmp("NEXT")

    # no quad: only the points are finished, the strip needs them
    a.label("SHORT")
    if not RECIP:
        div_start(1, NEW1)
    div_finish(0, NEW0, T[27:29])
    a.wait_div()
    div_finish(1, NEW1, T[29:31])

    # the strip moves on
    a.label("NEXT")
    a.iop("add #", ADD, d=PADR, a=PADR, const=10)
    a.iop("pass", PASS, b=LINK, key=1)
    a.dispatch(["link_02", "link_1", "link_02", "link_3"])
    a.label("link_02")
    a.xswap(OLD0, NEW0)
    a.xswap(OLD1, NEW1)
    a.jmp("REC")
    a.label("link_1")
    a.xswap(OLD1, NEW0)
    a.jmp("REC")
    a.label("link_3")
    a.xswap(OLD0, NEW1)
    a.jmp("REC")

    a.label("END")
    a.halt()
    return a


def main():
    a = program()
    os.makedirs(OUT, exist_ok=True)
    halt = a.encode({"seq": HALT})
    words = [halt] * (1 << UA)
    for adr, (f, _) in a.words.items():
        words[adr] = a.encode(f)
    for lane in range(4):
        with open(os.path.join(OUT, f"um{lane}.mem"), "w") as f:
            for v in words:
                f.write(f"{(v >> (20 * lane)) & 0xfffff:05x}\n")
    with open(os.path.join(OUT, "rf.mem"), "w") as f:
        for v in a.rf:
            f.write(f"{v:08x}\n")
    names = {}
    for name, adr in a.labels.items():
        names.setdefault(adr, []).append(name)
    with open(os.path.join(OUT, "listing.txt"), "w") as f:
        for adr in sorted(a.words):
            for name in names.get(adr, []):
                f.write(f"{name}:\n")
            f.write(f"  {adr:03x}  {words[adr]:020x}  {a.words[adr][1]}\n")
        f.write("\nregister file:\n")
        for name, adr in a.slots.items():
            f.write(f"  {adr:02x}  {name}\n")
    print(f"{len(a.words)} microwords ({a.nops} of them waiting), {len(a.slots)} register file words, {OUT}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
