#!/usr/bin/env python3
"""Reference model of the Model 1 geometry: what MAME's tgp_render and push_object compute
from a display list, in single-precision arithmetic, operation by operation.

    tools/geo_ref.py vr.zip build/mamerun/dlist_5312.bin        statistics of the list

Two variants of the arithmetic:
  exact   MAME's formulas (model1_v.cpp), every operation rounded to float32 as the host does
  engine  what the fpe microprogram computes: the same, except that the view rotation of
          MAME's debug camera is left out (it multiplies by 1 and adds 0) and the normal is
          scaled with a Newton reciprocal square root instead of 1/sqrt
The quads are those handed to the frustum clipper (before clipping and sorting).
"""
import math
import struct
import sys
import zipfile
import os

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import romset  # noqa: E402

INT_MIN = -0x80000000


def f32(x):
    """Round a Python float to the nearest float32 (ties to even), as a Python float."""
    try:
        return struct.unpack("<f", struct.pack("<f", x))[0]
    except OverflowError:
        return math.copysign(math.inf, x)


def bits(x):
    return struct.unpack("<I", struct.pack("<f", x))[0]


def unbits(u):
    return struct.unpack("<f", struct.pack("<I", u & 0xffffffff))[0]


def fadd(a, b):
    return f32(a + b)


def fsub(a, b):
    return f32(a - b)


def fmul(a, b):
    return f32(a * b)


def fdiv(a, b):
    if b == 0:
        if a == 0 or a != a:
            return math.nan
        return math.copysign(math.inf, a) * math.copysign(1.0, b)
    return f32(a / b)


def f2i(x):
    """C's (int) on x86: toward zero; NaN and out of range give INT_MIN."""
    if x != x or math.isinf(x) or abs(x) >= 2147483648.0:
        return INT_MIN
    return int(x)


def rsqrt_engine(x):
    """The microprogram's reciprocal square root: the 5F3759DF seed and three Newton steps,
    every operation a float32 operation."""
    y = unbits(0x5f3759df - (bits(x) >> 1))
    h = fmul(0.5, x)
    for _ in range(3):
        t = fmul(y, y)
        t = fmul(h, t)
        t = fsub(1.5, t)
        y = fmul(y, t)
    return y


class PolyRom:
    PAIRS = (("mpr-14890.26", "mpr-14891.27"), ("mpr-14892.28", "mpr-14893.29"),
             ("mpr-14894.30", "mpr-14895.31"), ("mpr-14896.32", ("mpr-14897.33", "mpr-14879.33")))

    def __init__(self, zpath):
        if zpath is None and os.environ.get("G3D_IMG"):   # the tests' default: another game's image
            zpath = os.environ["G3D_IMG"]
        if str(zpath).endswith(".img"):                   # a memory image (tools/gamefile.py): any game
            img = open(zpath, "rb").read()[0x1c00000:0x2c00000]
            self.w = list(struct.unpack(f"<{len(img) // 4}I", img))
            return
        z = romset.open_set(zpath)
        names = {n.lower(): n for n in z.namelist()}
        self.w = []
        for lo_name, hi_name in self.PAIRS:
            if isinstance(hi_name, tuple):
                hi_name = next(n for n in hi_name if n in names)
            lo = z.read(names[lo_name])
            hi = z.read(names[hi_name])
            n = len(lo) // 2
            los = struct.unpack(f"<{n}H", lo)
            his = struct.unpack(f"<{n}H", hi)
            self.w.extend(l | h << 16 for l, h in zip(los, his))

    def u(self, a):
        return self.w[a & 0x3fffff]

    def f(self, a):
        return unbits(self.w[a & 0x3fffff])


# Virtua Racing uploads its eight light modes once, in frame 5 (display list command 6), and
# switches the specular term on there (command 7); later lists rely on both. Captured with
# tools/mame/light_params.lua.
VR_LIGHT = (0x00003f7f, 0x07ef2f7f, 0x00003f7f, 0x07ffffff, 0x00003f7f, 0x00003f7f, 0x00007f7f, 0x07ff073f)


def light_param(w):
    """(ambient, diffuse, specular, power) of a command 6 word"""
    return (fdiv(float((w >> 8) & 0xff), 255.0), fdiv(float(w & 0xff), 255.0),
            fdiv(float((w >> 16) & 0xff), 255.0), (w >> 24) & 0xff)


class View:
    def __init__(self):
        self.t = [1.0, 0.0, 0.0, 0.0, 1.0, 0.0, 0.0, 0.0, 1.0, 0.0, 0.0, 0.0]
        self.xc = self.yc = 0.0
        self.x1 = self.x2 = self.y1 = self.y2 = 0.0
        self.zoomx = self.zoomy = 0.0
        self.viewx = self.viewy = 0.0
        self.light = (0.0, 0.0, 0.0)
        self.lp = {k: light_param(w) for k, w in enumerate(VR_LIGHT)}
        self.spec_enable = True


class Geo:
    def __init__(self, rom, engine=False, recip=False):
        self.rom = rom
        self.engine = engine
        self.recip = recip              # 1/z and two products instead of two divisions
        self.v = View()
        self.old_z = 0.0
        self.quads = []
        self.stat = {"records": 0, "unlinked": 0, "culled": 0, "behind": 0, "type2": 0,
                     "zmode": [0, 0, 0, 0], "spec": 0, "lightmodes": set()}

    # ---- the pieces of push_object
    def transform_point(self, q):
        t = self.v.t
        xx = fadd(fadd(fadd(fmul(t[0], q[0]), fmul(t[3], q[1])), fmul(t[6], q[2])), t[9])
        yy = fadd(fadd(fadd(fmul(t[1], q[0]), fmul(t[4], q[1])), fmul(t[7], q[2])), t[10])
        zz = fadd(fadd(fadd(fmul(t[2], q[0]), fmul(t[5], q[1])), fmul(t[8], q[2])), t[11])
        if self.engine:
            return [xx, yy, zz]
        xx = fadd(xx, 0.0)                # + vxx, the debug camera, which is 0
        yy = fadd(yy, 0.0)
        zz = fadd(zz, 0.0)
        ayyc, ayys = 1.0, 0.0
        return [fsub(fmul(ayyc, xx), fmul(ayys, zz)), yy, fadd(fmul(ayys, xx), fmul(ayyc, zz))]

    def transform_vector(self, q):
        t = self.v.t
        return [fadd(fadd(fmul(q[0], t[0]), fmul(q[1], t[3])), fmul(q[2], t[6])),
                fadd(fadd(fmul(q[0], t[1]), fmul(q[1], t[4])), fmul(q[2], t[7])),
                fadd(fadd(fmul(q[0], t[2]), fmul(q[1], t[5])), fmul(q[2], t[8]))]

    def project(self, p):
        v = self.v
        if p[2] > 0:
            if self.recip:
                r = fdiv(1.0, p[2])
                xx = fmul(p[0], r)
                yy = fmul(p[1], r)
            else:
                xx = fdiv(p[0], p[2])
                yy = fdiv(p[1], p[2])
            sx = f2i(fadd(v.xc, fadd(fmul(xx, v.zoomx), v.viewx)))
            sy = f2i(fsub(v.yc, fadd(fmul(yy, v.zoomy), v.viewy)))
        else:
            self.stat["behind"] += 1
            sx = sy = 0
        return p + [sx, sy]

    @staticmethod
    def determinant(p1, p2, p3):
        x1 = fsub(p2[0], p1[0])
        y1 = fsub(p2[1], p1[1])
        z1 = fsub(p2[2], p1[2])
        x2 = fsub(p3[0], p1[0])
        y2 = fsub(p3[1], p1[1])
        z2 = fsub(p3[2], p1[2])
        a = fmul(p1[0], fsub(fmul(y1, z2), fmul(y2, z1)))
        b = fmul(p1[1], fsub(fmul(z1, x2), fmul(z2, x1)))
        c = fmul(p1[2], fsub(fmul(x1, y2), fmul(x2, y1)))
        return fadd(fadd(a, b), c)

    def normalize(self, n):
        d = fadd(fadd(fmul(n[0], n[0]), fmul(n[1], n[1])), fmul(n[2], n[2]))
        if self.engine:
            r = rsqrt_engine(d)
        else:
            r = fdiv(1.0, f32(math.sqrt(d))) if d > 0 else math.inf
        return [fmul(n[0], r), fmul(n[1], r), fmul(n[2], r)]

    def lighting(self, vn, lightmode):
        v = self.v
        a, d, s, p = v.lp.get(lightmode, (0.0, 0.0, 0.0, 0))
        dif = fadd(fadd(fmul(vn[0], v.light[0]), fmul(vn[1], v.light[1])), fmul(vn[2], v.light[2]))
        spec = 0.0
        if v.spec_enable and p != 0 and s > 0.0:
            self.stat["spec"] += 1
            sv = fsub(fmul(fmul(2.0, dif), vn[2]), v.light[2])
            if sv > 0.0:
                if p >= 2:
                    sv = fmul(sv, sv)
                if p >= 4:
                    sv = fmul(sv, sv)
                if p >= 7:
                    sv = fmul(sv, sv)
                spec = min(fmul(sv, s), 1.0)
        ln = fadd(fadd(a, fmul(d, max(0.0, dif))), spec)
        lum = f2i(fmul(255.0, min(1.0, ln)))
        lum >>= 2
        return max(0, min(0x3f, lum))

    def push_object(self, tex_adr, poly_adr, size):
        rom = self.rom
        if tex_adr == 0xffffffff or size >= 0x1000000 or poly_adr & 0x800000:
            return
        poly_adr &= 0x7fffff
        if not size:
            size = 0xffffffff
        old_p0 = self.project(self.transform_point([rom.f(poly_adr + k) for k in range(3)]))
        old_p1 = self.project(self.transform_point([rom.f(poly_adr + 3 + k) for k in range(3)]))
        poly_adr += 6
        i = 0
        while i < size:
            i += 1
            flags = rom.u(poly_adr)
            typ = flags & 3
            if not typ:
                break
            self.stat["records"] += 1
            if flags & 0x1000:
                tex_adr += 1
            lightmode = ((flags >> 17) & 15) | (0x80 if flags & 0x400000 else 0)
            vn = [rom.f(poly_adr + 1 + k) for k in range(3)]
            p0 = [rom.f(poly_adr + 4 + k) for k in range(3)]
            p1 = [rom.f(poly_adr + 7 + k) for k in range(3)]
            if typ == 2:
                self.stat["type2"] += 1
                p1 = list(p0)
            link = (flags >> 8) & 3
            vn = self.transform_vector(vn)
            p0 = self.project(self.transform_point(p0))
            p1 = self.project(self.transform_point(p1))
            emit = True
            if not link:
                self.stat["unlinked"] += 1
                emit = False
            elif not flags & 0x4000 and self.determinant(old_p1, old_p0, p0) > 0:
                self.stat["culled"] += 1
                emit = False
            if emit:
                vn = self.normalize(vn)
                zm = (flags >> 10) & 3
                self.stat["zmode"][zm] += 1
                if zm == 0:
                    z = self.old_z
                elif zm == 1:
                    z = self.old_z = min(min(min(old_p1[2], old_p0[2]), p0[2]), p1[2])
                elif zm == 2:
                    z = self.old_z = max(max(max(old_p1[2], old_p0[2]), p0[2]), p1[2])
                else:
                    z = 0.0
                self.stat["lightmodes"].add(lightmode)
                lum = self.lighting(vn, lightmode)
                self.quads.append(([old_p1, old_p0, p0, p1], z, lum, tex_adr, 1 if flags & 0x2000 else 0))
            poly_adr += 10
            if link in (0, 2):
                old_p0, old_p1 = p0, p1
            elif link == 1:
                old_p1 = p0
            else:
                old_p0 = p1


class DList:
    def __init__(self, path, which):
        d = open(path, "rb").read()
        base = 0x10000 * which
        self.w = struct.unpack("<32768H", d[base:base + 0x10000])

    def i16(self, a):
        v = self.w[a & 0x7fff]
        return v - 0x10000 if v & 0x8000 else v

    def u(self, a):
        return self.w[a & 0x7fff] | self.w[(a + 1) & 0x7fff] << 16

    def f(self, a):
        return unbits(self.u(a))


def walk(dl, geo, on_object=None):
    """tgp_render's walk of one display list. on_object(view, tex, poly, size) is called for
    every object command before it is pushed."""
    v = geo.v
    off = 0
    objects = 0
    for _ in range(40000):
        t = dl.u(off)
        if t == 0:
            off += 2
        elif t in (1, 0x41):
            objects += 1
            args = (dl.u(off + 2), dl.u(off + 4), dl.u(off + 6))
            if on_object:
                on_object(v, *args)
            geo.push_object(*args)
            off += 8
        elif t == 2:
            off += 18                      # direct polygons: not modelled here
            while True:
                st = dl.u(off + 2) & 3
                if st == 0:
                    break
                off += 12 if st == 2 else 20
            off += 4
        elif t == 3:
            v.xc = float(dl.i16(off + 4))
            v.yc = float(383 - (dl.i16(off + 6) - 39))
            v.x1 = float(dl.i16(off + 8))
            v.y2 = float(383 - (dl.i16(off + 10) - 39))
            v.x2 = float(dl.i16(off + 12))
            v.y1 = float(383 - (dl.i16(off + 14) - 39))
            off += 16
        elif t == 4:
            off += 6 + ((dl.u(off + 4) + 1) & 0xffff) * 2
        elif t == 5:
            off += 6 + (dl.u(off + 4) & 0xffff) * 2
        elif t == 6:
            adr, n = dl.u(off + 2), dl.u(off + 4)
            for k in range(n):
                v.lp[k + adr] = light_param(dl.u(off + 6 + 2 * k))
            off += 6 + n * 2
        elif t == 7:
            v.spec_enable = bool(dl.u(off + 2) & 1)
            off += 4
        elif t == 8:
            off += 4
        elif t == 9:
            v.zoomx = fmul(dl.f(off + 2), 4.0)
            v.zoomy = fmul(dl.f(off + 4), 4.0)
            off += 6
        elif t == 0xa:
            n = [dl.f(off + 2), dl.f(off + 4), dl.f(off + 6)]
            d = fadd(fadd(fmul(n[0], n[0]), fmul(n[1], n[1])), fmul(n[2], n[2]))
            r = fdiv(1.0, f32(math.sqrt(d))) if d > 0 else math.inf
            v.light = (fmul(n[0], r), fmul(n[1], r), fmul(n[2], r))
            off += 8
        elif t == 0xb:
            v.t = [dl.f(off + 2 + 2 * k) for k in range(12)]
            off += 26
        elif t == 0xc:
            v.viewx, v.viewy = dl.f(off + 2), dl.f(off + 4)
            off += 6
        else:
            break
    return objects


def main():
    if len(sys.argv) < 3:
        print(__doc__)
        return 1
    rom = PolyRom(sys.argv[1])
    best = None
    for which in (0, 1):
        geo = Geo(rom)
        n = walk(DList(sys.argv[2], which), geo)
        print(f"list {which}: {n} objects, {geo.stat['records']} records, {len(geo.quads)} quads")
        if best is None or geo.stat["records"] > best[0].stat["records"]:
            best = (geo, which)
    geo, which = best
    s, v = geo.stat, geo.v
    print(f"\nlist {which} in detail:")
    print(f"  records {s['records']}: no link {s['unlinked']}, culled as back faces {s['culled']}, "
          f"quads to the clipper {len(geo.quads)}")
    print(f"  points behind the eye {s['behind']}, records of type 2 {s['type2']}")
    print(f"  z rule (keep, min, max, zero): {s['zmode']}")
    print(f"  light modes used {sorted(s['lightmodes'])}, specular evaluated {s['spec']} times, "
          f"enabled at the end: {v.spec_enable}")
    for k in sorted(s["lightmodes"]):
        print(f"    mode {k}: ambient, diffuse, specular, power = {v.lp.get(k)}")
    print(f"  view: centre {v.xc},{v.yc} zoom {v.zoomx},{v.zoomy} shift {v.viewx},{v.viewy} light {v.light}")

    eng = Geo(rom, engine=True, recip="--recip" in sys.argv)
    walk(DList(sys.argv[2], which), eng)
    dl = dc = 0
    for qa, qb in zip(geo.quads, eng.quads):
        if qa[2] != qb[2]:
            dl += 1
        if [p[3:] for p in qa[0]] != [p[3:] for p in qb[0]] or bits(qa[1]) != bits(qb[1]):
            dc += 1
    print(f"\nengine arithmetic against MAME's: {len(eng.quads)} quads (MAME's: {len(geo.quads)}), "
          f"{dc} with another pixel coordinate or depth, {dl} with another brightness")
    return 0


if __name__ == "__main__":
    sys.exit(main())
