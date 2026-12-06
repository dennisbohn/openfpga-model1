#!/usr/bin/env python3
"""Reference model of the Model 1's complete 3D layer as MAME 0.289 draws it (model1_v.cpp):
list walk, transformation, lighting, culling, frustum clipping, projection, sorting and the
quad fill, operation by operation, every float operation rounded to float32.

    python tools/render_ref.py build/mamerun/render/5312            render, write the PNG
    python tools/render_ref.py build/mamerun/render/5312 --check    and compare with MAME's picture
    python tools/render_ref.py build/mamerun/render/5312 --stats    and print the workload
    python tools/render_ref.py build/mamerun/render/5312 --geo      and compare tools/geo_ref.py's quads

The argument is a directory written by tools/mame/dump_render.lua (see there for its files).
Options: --rom <vr.zip> (default: vr.zip in the project root), --out <png> (default
build/render/r3d_<frame>.png; the picture has the 3D layer's dots opaque and all others
transparent).

In a program:   frame = FrameDump(directory);  r = Renderer(PolyRom(zip), frame);  r.run()
then r.below.pix[y][x] is the 24-bit colour (R << 16 | G << 8 | B) the 3D layer wrote at a
dot, or -1 where it wrote nothing. r.above is the same for the objects of command 0x41, which
MAME draws after the foreground tile layers (Virtua Racing has none).
"""
import functools
import math
import os
import romset  # noqa: E402  (tools/romset.py: the ROM set, mame/roms/vr)
import struct
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import geo_ref                                                  # noqa: E402
from geo_ref import (PolyRom, Geo, f32, fadd, fsub, fmul, fdiv, f2i, unbits, bits,  # noqa: E402
                     light_param, INT_MIN)

WIDTH, HEIGHT = 496, 384
FRAC_SHIFT = 16
MOIRE = 0x01000000
ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))


def wrap32(x):
    """An int as C's int32_t holds it."""
    return ((x + 0x80000000) & 0xffffffff) - 0x80000000


def cdiv(a, b):
    """C's integer division: the quotient is truncated toward zero."""
    q = abs(a) // abs(b)
    return -q if (a < 0) != (b < 0) else q


def lround(x):
    """C's lround: to the nearest integer, halves away from zero."""
    return int(math.floor(abs(x) + 0.5)) * (-1 if x < 0 else 1)


def pal5bit(v):
    return (v << 3) | (v >> 2)


def words16(data, count=None):
    n = len(data) // 2
    w = list(struct.unpack(f"<{n}H", data[:2 * n]))
    if count is not None:
        w.extend([0] * (count - n))
    return w


class FrameDump:
    """The files tools/mame/dump_render.lua writes for one frame."""

    def __init__(self, directory):
        self.dir = directory

        def read(name):
            with open(os.path.join(directory, name), "rb") as f:
                return f.read()

        lists = words16(read("600000.bin"))
        self.lists = (lists[:0x8000], lists[0x8000:0x10000])
        self.tile = words16(read("700000.bin"))
        self.char = words16(read("780000.bin"))
        self.palette = words16(read("900000.bin"))               # m_paletteram16
        self.xlat = words16(read("910000.bin"))                  # m_color_xlat
        self.tgp_ram = words16(read("tgpram.bin"), 0xc0000)      # m_tgp_ram, index = address - 0x40000
        poly = read("polyram.bin")                               # m_poly_ram, index = address - 0x800000
        self.poly_ram = {k: w for k, w in enumerate(struct.unpack(f"<{len(poly) // 4}I", poly)) if w}
        self.state = {}
        self.lightparam = {}
        for line in read("state.txt").decode().split("\n"):
            f = line.split()
            if not f:
                continue
            if f[0] == "lightparam":
                self.lightparam[int(f[1])] = int(f[2], 16)
            elif f[0] in ("frame", "frame_number", "spec_enable", "frames_rendered_before"):
                self.state[f[0]] = int(f[1])
            else:
                self.state[f[0]] = [int(x, 16) for x in f[1:]]
        self.frame = self.state["frame"]
        self.frame_number = self.state["frame_number"]
        self.listctl = self.state["listctl"]
        self.snap = os.path.join(directory, "snap.png")

    def pen(self, index):
        """The colour MAME's palette device holds for an entry (model1_paletteram_w): five
        bits a channel widened to eight, halved when bit 15 of the word is clear."""
        v = self.palette[index]
        r = pal5bit(v & 0x1f)
        g = pal5bit((v >> 5) & 0x1f)
        b = pal5bit((v >> 10) & 0x1f)
        if not v & 0x8000:
            r >>= 1
            g >>= 1
            b >>= 1
        return r << 16 | g << 8 | b


class Layer:
    """One picture the 3D layer draws into: the colour of every dot, -1 where none was
    written."""

    def __init__(self):
        self.pix = [[-1] * WIDTH for _ in range(HEIGHT)]

    def covered(self):
        return sum(WIDTH - row.count(-1) for row in self.pix)

    def mask(self):
        """The coverage: rows of 1 where the layer wrote a dot, 0 elsewhere."""
        return [[0 if c < 0 else 1 for c in row] for row in self.pix]

    def rgb(self, background=0):
        """The picture as rows of (R, G, B), `background` where nothing was written."""
        return [[((c >> 16) & 0xff, (c >> 8) & 0xff, c & 0xff) for c in
                 (background if c < 0 else c for c in row)] for row in self.pix]

    def save_png(self, path):
        from PIL import Image
        buf = bytearray(WIDTH * HEIGHT * 4)
        k = 0
        for row in self.pix:
            for c in row:
                if c >= 0:
                    buf[k] = c >> 16
                    buf[k + 1] = (c >> 8) & 0xff
                    buf[k + 2] = c & 0xff
                    buf[k + 3] = 255
                k += 4
        os.makedirs(os.path.dirname(os.path.abspath(path)), exist_ok=True)
        Image.frombytes("RGBA", (WIDTH, HEIGHT), bytes(buf)).save(path)


class Quad:
    __slots__ = ("col", "z", "p", "src", "cinf")

    def __init__(self, col, z, p, src, cinf=0):
        self.col = col          # R << 16 | G << 8 | B, and MOIRE
        self.z = z              # the sort key
        self.p = p              # four points [x, y, z, screen x, screen y]
        self.src = src          # index of the quad before clipping it came from, -1: direct
        self.cinf = cinf        # direct: what its colour is made of (objects: Renderer.cinfs[src])


class Renderer(Geo):
    """tgp_render and everything below it. Geo (tools/geo_ref.py) supplies the float32
    pieces of push_object; push_object itself and the lighting are restated here because
    they also need the colour RAM, the clipper and the cases Geo left out."""

    def __init__(self, rom, frame, log=None):
        super().__init__(rom)
        self.frame = frame
        self.log = log
        self.tgp_ram = list(frame.tgp_ram)
        self.poly_ram = dict(frame.poly_ram)                # only the words that are not zero
        v = self.v
        # view_t as the previous frame's walk left it. (Before the very first viewport, zoom
        # or shift command MAME's four frustum slopes are 0; here they come out as 0/0. No
        # list draws anything in that state.)
        v.lp = {k: light_param(w) for k, w in frame.lightparam.items()}
        v.spec_enable = bool(frame.state.get("spec_enable", 0))
        v.a_left = v.a_right = v.a_bottom = v.a_top = 0.0
        self.set_viewport(*frame.state.get("viewport", [0] * 6))
        z = frame.state.get("zoom", [0, 0])
        self.set_zoom(unbits(z[0]), unbits(z[1]))
        t = frame.state.get("trans", [0, 0])
        self.set_view_translation(unbits(t[0]), unbits(t[1]))
        if "light" in frame.state:
            self.set_light(*[unbits(w) for w in frame.state["light"]])
        ctl = list(frame.listctl)
        if not ctl[0] & 4:                                  # set_current_render_list
            ctl[0] = (ctl[0] & ~0x40) | (0x40 if ctl[0] & 8 else 0)
        self.enabled = (ctl[1] & 0x1f) == 0x1f
        self.list_number = 1 if ctl[0] & 0x40 else 0
        self.dl = frame.lists[self.list_number]
        self.below = Layer()
        self.above = Layer()
        self.target = self.below
        self.quaddb = []
        self.preclip = []       # (points, key, colour, brightness, colour address) of every quad handed to the clipper
        self.cinfs = []         # ... and what its colour is made of: {object 31, brightness 30:24, colour word 15:0}
        self.cur = None         # fill statistics of the quad being drawn
        self.st = {
            "objects": 0, "objects41": 0, "objects_polyram": 0, "direct_lists": 0,
            "direct_quads": 0, "viewports": 0, "commands": {}, "records": 0, "rom_words": 0,
            "unlinked": 0, "culled": 0, "behind": 0, "to_clipper": 0, "clip_untouched": 0,
            "clip_cut": 0, "clip_split": 0, "clip_dropped": 0, "clip_points": 0,
            "after_clip": 0, "sorts": [], "drawn": 0, "empty": 0, "lines": 0, "single": 0,
            "flat": 0, "moire_quads": 0, "dots": 0, "span_dots": 0, "spans": 0,
            "largest": 0, "largest_box": (0, 0), "heights": [], "widths": [],
            "quad_dots": [], "nan_keys": 0, "max_quads_per_sort": 0, "max_object_records": 0,
            "lightmodes": set(), "zmode": [0, 0, 0, 0], "blink": 0, "unlit": 0,
            "last_row_skipped": 0,
        }
        self.hit = {}           # how often each special case of the clipper and the fill was taken

    def count(self, name):
        self.hit[name] = self.hit.get(name, 0) + 1

    # ---- view_t's setters; each of the three recomputes the frustum as MAME does
    def recompute_frustum(self):
        v = self.v
        v.a_left = fdiv(fsub(float(v.x1 - v.xc), v.viewx), v.zoomx)
        v.a_right = fdiv(fsub(float(v.x2 - v.xc), v.viewx), v.zoomx)
        v.a_bottom = fdiv(fsub(float(-v.y1 + v.yc), v.viewy), v.zoomy)
        v.a_top = fdiv(fsub(float(-v.y2 + v.yc), v.viewy), v.zoomy)

    def set_viewport(self, w4, w6, w8, w10, w12, w14):
        """Command 3's six 16-bit words. The view's centre and rectangle are integers."""
        def s16(w):
            return w - 0x10000 if w & 0x8000 else w
        v = self.v
        v.xc = s16(w4)
        v.yc = 383 - (s16(w6) - 39)
        v.x1 = s16(w8)
        v.y2 = 383 - (s16(w10) - 39)
        v.x2 = s16(w12)
        v.y1 = 383 - (s16(w14) - 39)
        self.recompute_frustum()

    def set_zoom(self, x, y):
        self.v.zoomx, self.v.zoomy = x, y
        self.recompute_frustum()

    def set_view_translation(self, x, y):
        self.v.viewx, self.v.viewy = x, y
        self.recompute_frustum()

    def set_light(self, x, y, z):
        self.v.light = tuple(self.normalize([x, y, z]))      # glm::normalize

    # ---- the display list
    def readi16(self, a):
        return self.dl[a & 0x7fff]

    def readi(self, a):
        return self.dl[a & 0x7fff] | self.dl[(a + 1) & 0x7fff] << 16

    def readf(self, a):
        return unbits(self.readi(a))

    def project(self, p):
        """project_point for a point in front of the eye, screen 0,0 for the others. The
        centre is an integer in MAME; it is converted to float for the sum."""
        if p[2] > 0:
            return self.project_always(p)
        self.stat["behind"] += 1
        return p + [0, 0]

    def project_always(self, p):
        v = self.v
        xx = fdiv(p[0], p[2])
        yy = fdiv(p[1], p[2])
        sx = f2i(fadd(float(v.xc), fadd(fmul(xx, v.zoomx), v.viewx)))
        sy = f2i(fsub(float(v.yc), fadd(fmul(yy, v.zoomy), v.viewy)))
        if sx == INT_MIN or sy == INT_MIN:
            self.count("projection out of the int range")
        return p[:3] + [sx, sy]

    def project_direct(self, p):
        v = self.v
        return p[:3] + [f2i(fadd(float(v.xc), p[0])), f2i(fsub(float(v.yc), p[1]))]

    # ---- lighting and colour
    def luminance(self, vn, lightmode):
        """The 6-bit brightness of push_object. vn is the normalized normal."""
        v = self.v
        a, d, s, p = v.lp.get(lightmode, (0.0, 0.0, 0.0, 0))
        lt = v.light
        dif = fadd(fadd(fmul(vn[0], lt[0]), fmul(vn[1], lt[1])), fmul(vn[2], lt[2]))
        spec = 0.0
        if v.spec_enable and p != 0 and not s <= 0.0:        # compute_specular
            sv = fsub(fmul(fmul(2.0, dif), vn[2]), lt[2])
            if not sv <= 0.0:
                if p >= 2:
                    sv = fmul(sv, sv)
                if p >= 4:
                    sv = fmul(sv, sv)
                if p >= 7:
                    sv = fmul(sv, sv)
                sv = fmul(sv, s)
                spec = 1.0 if 1.0 < sv else sv               # std::min(s * lp.s, 1.0f)
        mx = dif if 0.0 < dif else 0.0                       # std::max(0.0f, dif)
        ln = fadd(fadd(a, fmul(d, mx)), spec)
        ln = ln if ln < 1.0 else 1.0                         # std::min(1.0f, ln)
        lum = f2i(fmul(255.0, ln)) >> 2
        return 0x3f if lum > 0x3f else 0 if lum < 0 else lum

    def shade(self, color, lum):
        """A palette word and a brightness through the colour table, to 8 bits a channel."""
        x = self.frame.xlat
        r = (x[((color & 0x1f) << 8) | lum] >> 3) & 0x1f
        g = (x[(((color >> 5) & 0x1f) << 8) | lum | 0x2000] >> 3) & 0x1f
        b = (x[(((color >> 10) & 0x1f) << 8) | lum | 0x4000] >> 3) & 0x1f
        return pal5bit(r) << 16 | pal5bit(g) << 8 | pal5bit(b)

    def object_colour(self, tex_adr, lum):
        tex_data = self.tgp_ram[tex_adr - 0x40000]
        color = self.frame.palette[0x1000 | (tex_data & 0x3ff)]
        if ((tex_data >> 10) & 3) == 1:
            self.st["blink"] += 1
            if self.frame.frame_number & 1:
                # red, green, blue = green, blue, red on odd frames
                color = ((color >> 5) & 0x1f) | ((color >> 10) & 0x1f) << 5 | (color & 0x1f) << 10
        if tex_data & 0x400:
            self.st["unlit"] += 1
            lum = 0x3f
        return self.shade(color, lum)

    # ---- push_object
    def push_object(self, tex_adr, poly_adr, size):
        st = self.st
        if tex_adr == 0xffffffff or size >= 0x1000000:
            return
        if poly_adr & 0x800000:
            st["objects_polyram"] += 1
            ram = self.poly_ram

            def u(a):
                return ram.get(a & 0x3fffff, 0)
        else:
            rom = self.rom.w

            def u(a):
                return rom[a & 0x3fffff]
        poly_adr &= 0x7fffff

        def pt(a):
            return [unbits(u(a)), unbits(u(a + 1)), unbits(u(a + 2))]

        if not size:
            size = 0xffffffff
        old_p0 = self.project(self.transform_point(pt(poly_adr)))
        old_p1 = self.project(self.transform_point(pt(poly_adr + 3)))
        poly_adr += 6
        st["rom_words"] += 6
        i = 0
        records = 0
        while i < size:
            i += 1
            flags = u(poly_adr)
            st["rom_words"] += 1
            typ = flags & 3
            if not typ:
                break
            records += 1
            st["rom_words"] += 9
            if flags & 0x1000:
                tex_adr += 1
            lightmode = ((flags >> 17) & 15) | (0x80 if flags & 0x400000 else 0)
            vn = pt(poly_adr + 1)
            p0 = pt(poly_adr + 4)
            p1 = pt(poly_adr + 7)
            if typ == 2:
                p1 = list(p0)
            link = (flags >> 8) & 3
            vn = self.transform_vector(vn)
            p0 = self.project(self.transform_point(p0))
            p1 = self.project(self.transform_point(p1))
            if not link:
                st["unlinked"] += 1
            elif not flags & 0x4000 and self.determinant(old_p1, old_p0, p0) > 0:
                st["culled"] += 1
            else:
                vn = self.normalize(vn)
                zm = (flags >> 10) & 3
                st["zmode"][zm] += 1
                if zm == 0:
                    z = self.old_z
                elif zm == 1:
                    z = old_p1[2]                             # min4f
                    for c in (old_p0[2], p0[2], p1[2]):
                        if c < z:
                            z = c
                    self.old_z = z
                elif zm == 2:
                    z = old_p1[2]                             # max4f
                    for c in (old_p0[2], p0[2], p1[2]):
                        if c > z:
                            z = c
                    self.old_z = z
                else:
                    z = 0.0
                st["lightmodes"].add(lightmode)
                lum = self.luminance(vn, lightmode)
                col = self.object_colour(tex_adr, lum)
                if flags & 0x2000:
                    col |= MOIRE
                pts = [old_p1, old_p0, p0, p1]
                self.preclip.append((pts, z, col, lum, tex_adr))
                self.cinfs.append(0x80000000 | (lum & 0x7f) << 24 | self.tgp_ram[tex_adr - 0x40000])
                st["to_clipper"] += 1
                n0, c0 = len(self.quaddb), st["clip_points"]
                self.fclip(0, Quad(col, z, pts, len(self.preclip) - 1))
                made = len(self.quaddb) - n0
                if made == 0:
                    st["clip_dropped"] += 1
                elif made > 1:
                    st["clip_split"] += 1
                elif st["clip_points"] != c0:
                    st["clip_cut"] += 1
                else:
                    st["clip_untouched"] += 1
            poly_adr += 10
            if link in (0, 2):
                old_p0, old_p1 = p0, p1
            elif link == 1:
                old_p1 = p0
            else:
                old_p0 = p1
        st["records"] += records
        st["max_object_records"] = max(st["max_object_records"], records)

    # ---- the frustum clipper: bottom, top, left, right
    def clip_point(self, level, p1, p2):
        """The point where the edge p1-p2 meets plane `level`, projected."""
        v = self.v
        a = (v.a_bottom, v.a_top, v.a_left, v.a_right)[level]
        c = 1 if level < 2 else 0
        t = fdiv(fsub(fmul(p2[2], a), p2[c]),
                 fsub(fmul(fsub(p2[2], p1[2]), a), fsub(p2[c], p1[c])))
        u = fsub(1.0, t)
        p = [fadd(fmul(p1[0], t), fmul(p2[0], u)),
             fadd(fmul(p1[1], t), fmul(p2[1], u)),
             fadd(fmul(p1[2], t), fmul(p2[2], u))]
        self.st["clip_points"] += 1
        return self.project_always(p)

    def fclip(self, level, q):
        if level == 4:
            self.quaddb.append(q)
            return
        v = self.v
        if level == 0:
            a = v.a_bottom
            out = [p[1] > fmul(p[2], a) for p in q.p]
        elif level == 1:
            a = v.a_top
            out = [p[1] < fmul(p[2], a) for p in q.p]
        elif level == 2:
            a = v.a_left
            out = [p[0] < fmul(p[2], a) for p in q.p]
        else:
            a = v.a_right
            out = [p[0] > fmul(p[2], a) for p in q.p]
        if not (out[0] or out[1] or out[2] or out[3]):
            self.fclip(level + 1, q)
            return
        plane = ("bottom", "top", "left", "right")[level]
        if out[0] and out[1] and out[2] and out[3]:
            self.count(f"clip {plane}: all four points outside")
            return
        # the point i that is outside while its predecessor is not
        i = 0
        while i < 4:
            if out[i] and not out[(i - 1) & 3]:
                break
            i += 1
        pt = [q.p[(i + j) & 3] for j in range(4)]
        o2 = [out[(i + j) & 3] for j in range(4)]

        def nxt(a, b, c, d):
            self.fclip(level + 1, Quad(q.col, q.z, [a, b, c, d], q.src))

        if o2[1]:
            if o2[2]:
                # 0, 1, 2 outside: a triangle remains
                self.count(f"clip {plane}: three points outside")
                pi1 = self.clip_point(level, pt[2], pt[3])
                pi2 = self.clip_point(level, pt[3], pt[0])
                nxt(pi1, pt[3], pi2, pi2)
            else:
                # 0, 1 outside: a quad remains
                self.count(f"clip {plane}: two neighbours outside")
                pi1 = self.clip_point(level, pt[1], pt[2])
                pi2 = self.clip_point(level, pt[3], pt[0])
                nxt(pi1, pt[2], pt[3], pi2)
        elif o2[2]:
            # 0 and 2 outside: two triangles
            self.count(f"clip {plane}: two opposite points outside")
            pi1 = self.clip_point(level, pt[0], pt[1])
            pi2 = self.clip_point(level, pt[1], pt[2])
            nxt(pi1, pt[1], pi2, pi2)
            pi1 = self.clip_point(level, pt[2], pt[3])
            pi2 = self.clip_point(level, pt[3], pt[0])
            nxt(pi1, pt[3], pi2, pi2)
        else:
            # 0 outside: a pentagon remains, as a quad and a triangle
            self.count(f"clip {plane}: one point outside")
            pi1 = self.clip_point(level, pt[0], pt[1])
            pi2 = self.clip_point(level, pt[3], pt[0])
            nxt(pi1, pt[1], pt[2], pt[3])
            nxt(pt[3], pi2, pi1, pi1)

    # ---- direct polygons (command 2): screen coordinates in the list, no clipping
    def push_direct(self, off):
        st = self.st
        st["direct_lists"] += 1
        tex_adr = self.readi(off + 2)
        old_p0 = self.project_direct([self.readf(off + 6), self.readf(off + 8), self.readf(off + 10)])
        old_p1 = self.project_direct([self.readf(off + 14), self.readf(off + 16), self.readf(off + 18)])
        off += 18
        while True:
            flags = self.readi(off + 2)
            typ = flags & 3
            if not typ:
                break
            if flags & 0x1000:
                tex_adr += 1
            lum = self.readi(off + 4)
            if typ == 2:
                p0 = [self.readf(off + 8), self.readf(off + 10), self.readf(off + 12)]
                z = p0[2]
                p1 = list(p0)
                off += 12
            else:
                p0 = [self.readf(off + 8), self.readf(off + 10), self.readf(off + 12)]
                p1 = [self.readf(off + 16), self.readf(off + 18), self.readf(off + 20)]
                z = self.readf(off + 14)
                off += 20
            link = (flags >> 8) & 3
            p0 = self.project_direct(p0)
            p1 = self.project_direct(p1)
            if link:
                pts = [old_p1, old_p0, p0, p1]
                lumval = f2i(fmul(float(lum >> 24), 2.0)) >> 2
                lumval = 0x3f if lumval > 0x3f else 0 if lumval < 0 else lumval
                tex_data = self.tgp_ram[tex_adr - 0x40000]
                col = self.shade(self.frame.palette[0x1000 | (tex_data & 0x3ff)], lumval)
                skip = False
                if flags & 0x2000:
                    col |= MOIRE
                    if (tex_data & 0x3ff) == 0:
                        col = MOIRE | self.frame.pen(0)
                    if all(p[3] == pts[0][3] and p[4] == pts[0][4] for p in pts):
                        skip = True
                if not skip:
                    st["direct_quads"] += 1
                    self.quaddb.append(Quad(col, z, pts, -1, (lumval & 0x7f) << 24 | tex_data))
            if link in (0, 2):
                old_p0, old_p1 = p0, p1
            elif link == 1:
                old_p1 = p0
            else:
                old_p0 = p1
        return off + 4

    def skip_direct(self, off):
        off += 18
        while True:
            typ = self.readi(off + 2) & 3
            if not typ:
                break
            off += 12 if typ == 2 else 20
        return off + 4

    # ---- sorting and drawing
    def draw_objects(self):
        """Sort the quads gathered so far and fill them: larger z first, equal z in the
        order they were made."""
        st = self.st
        db = self.quaddb
        if db:
            def compare(i, j):
                z, z2 = db[i].z, db[j].z
                if z < z2:
                    return 1
                if z > z2:
                    return -1
                return -1 if i < j else 1
            for q in db:
                if q.z != q.z:
                    st["nan_keys"] += 1
            order = sorted(range(len(db)), key=functools.cmp_to_key(compare))
            st["sorts"].append((len(db), len({bits(q.z) for q in db})))
            st["max_quads_per_sort"] = max(st["max_quads_per_sort"], len(db))
            st["after_clip"] += sum(1 for q in db if q.src >= 0)
            v = self.v
            # draw_quads: the view rectangle cut to the screen
            self.cx1, self.cx2 = max(v.x1, 0), min(v.x2, WIDTH - 1)
            self.cy1, self.cy2 = max(v.y1, 0), min(v.y2, HEIGHT - 1)
            for i in order:
                self.cur = [0, 0, 0, HEIGHT, -1, 0]   # dots, span dots, spans, first row, last row, widest
                self.fill_quad(db[i])
                c = self.cur
                st["dots"] += c[0]
                st["span_dots"] += c[1]
                st["spans"] += c[2]
                if c[2]:
                    st["drawn"] += 1
                    h = c[4] - c[3] + 1
                    st["heights"].append(h)
                    st["widths"].append(c[5])
                    st["quad_dots"].append(c[1])
                    if c[1] > st["largest"]:
                        st["largest"] = c[1]
                        st["largest_box"] = (c[5], h)
                    if db[i].col & MOIRE:
                        st["moire_quads"] += 1
                else:
                    st["empty"] += 1
                if self.log:
                    self.log(db[i], c)
        self.quaddb = []

    def hline(self, xa, xb, y, color):
        """draw_hline or draw_hline_moired: the dots xa..xb of row y, with MOIRE only those
        where x + y is even."""
        if xa > xb:
            return
        c = self.cur
        n = xb - xa + 1
        c[1] += n
        c[2] += 1
        if y < c[3]:
            c[3] = y
        if y > c[4]:
            c[4] = y
        if n > c[5]:
            c[5] = n
        row = self.target.pix[y]
        if color & MOIRE:
            xs = xa + ((xa ^ y) & 1)
            k = (xb - xs) // 2 + 1 if xs <= xb else 0
            if k:
                row[xs:xb + 1:2] = [color & 0xffffff] * k
            c[0] += k
        else:
            row[xa:xb + 1] = [color] * n
            c[0] += n

    def fill_line(self, color, y, x1, x2):
        xx1 = x1 >> FRAC_SHIFT
        xx2 = x2 >> FRAC_SHIFT
        if y > self.cy2 or y < self.cy1:
            return
        if xx1 <= self.cx2 or xx2 >= self.cx1:
            if xx1 < self.cx1:
                xx1 = self.cx1
            if xx2 > self.cx2:
                xx2 = self.cx2
            if xx1 > xx2:
                self.st["last_row_skipped"] += 1
            self.hline(xx1, xx2, y, color)

    def fill_slope(self, color, x1, x2, sl1, sl2, y1, y2):
        """Fill the rows y1 .. y2-1 between two edges that start at x1 and x2 (16.16) and
        advance by sl1 and sl2 a row. Returns the caller's new x1, x2."""
        if y1 > self.cy2:
            self.count("fill: edge pair starts below the view")
            return x1, x2
        if y2 <= self.cy1:
            self.count("fill: edge pair ends above the view")
            delta = y2 - y1
            return wrap32(x1 + delta * sl1), wrap32(x2 + delta * sl2)
        if y2 < y1:
            self.count("fill: edge pair runs upward")
        if y2 > self.cy2:
            self.count("fill: edge pair cut at the view's last row")
            y2 = self.cy2 + 1
        if y1 < self.cy1:
            self.count("fill: edge pair cut at the view's first row")
            delta = self.cy1 - y1
            x1 = wrap32(x1 + delta * sl1)
            x2 = wrap32(x2 + delta * sl2)
            y1 = self.cy1
        swapped = False
        if x1 > x2 or (x1 == x2 and sl1 > sl2):
            self.count("fill: edges swapped")
            x1, x2 = x2, x1
            sl1, sl2 = sl2, sl1
            swapped = True
        cx1, cx2 = self.cx1, self.cx2
        while y1 < y2:
            if y1 >= self.cy1:
                xx1 = x1 >> FRAC_SHIFT
                xx2 = x2 >> FRAC_SHIFT
                if xx1 <= cx2 or xx2 >= cx1:
                    if xx1 < cx1:
                        self.count("fill: span cut at the view's left")
                        xx1 = cx1
                    if xx2 > cx2:
                        self.count("fill: span cut at the view's right")
                        xx2 = cx2
                    if xx1 > xx2:
                        self.count("fill: span empty, edges crossed")
                    self.hline(xx1, xx2, y1, color)
            x1 = wrap32(x1 + sl1)
            x2 = wrap32(x2 + sl2)
            y1 += 1
        return (x2, x1) if swapped else (x1, x2)

    def wire_line(self, x1, y1, x2, y2, color, moire):
        """draw_wireframe_line: a quad with only two distinct screen points is drawn as a
        line, cut to the view rectangle first (in double precision)."""
        lx1, ly1 = float(x1), float(y1)
        cdx, cdy = float(x2) - lx1, float(y2) - ly1
        p = (-cdx, cdx, -cdy, cdy)
        q = (lx1 - self.cx1, self.cx2 - lx1, ly1 - self.cy1, self.cy2 - ly1)
        t0, t1 = 0.0, 1.0
        for i in range(4):
            if p[i] == 0.0:
                if q[i] < 0.0:
                    return
            else:
                t = q[i] / p[i]
                if p[i] < 0.0:
                    t0 = max(t0, t)
                else:
                    t1 = min(t1, t)
        if t0 > t1:
            return
        if t1 < 1.0 or t0 > 0.0:
            self.count("fill: line cut to the view")
        if t1 < 1.0:
            x2 = lround(lx1 + t1 * cdx)
            y2 = lround(ly1 + t1 * cdy)
        if t0 > 0.0:
            x1 = lround(lx1 + t0 * cdx)
            y1 = lround(ly1 + t0 * cdy)
        dx, dy = abs(x2 - x1), abs(y2 - y1)
        sx = 1 if x1 < x2 else -1
        sy = 1 if y1 < y2 else -1
        err = dx - dy
        c = self.cur
        while True:
            if 0 <= x1 < WIDTH and 0 <= y1 < HEIGHT:
                c[1] += 1
                c[2] += 1
                c[3] = min(c[3], y1)
                c[4] = max(c[4], y1)
                c[5] = max(c[5], 1)
                if not moire or not (x1 ^ y1) & 1:
                    self.target.pix[y1][x1] = color
                    c[0] += 1
            if x1 == x2 and y1 == y2:
                break
            e2 = 2 * err
            if e2 > -dy:
                err -= dy
                x1 += sx
            if e2 < dx:
                err += dx
                y1 += sy

    def fill_quad(self, q):
        color = q.col
        s = [(p[3], p[4]) for p in q.p]
        # two distinct screen points only: a line
        a = s[0]
        b = a
        ndist = 1
        for i in range(1, 4):
            if s[i] == a:
                continue
            if ndist == 1:
                b = s[i]
                ndist = 2
            elif s[i] != b:
                ndist = 3
                break
        if ndist == 2:
            self.st["lines"] += 1
            self.wire_line(a[0], a[1], b[0], b[1], color & ~MOIRE, bool(color & MOIRE))
            return
        if ndist == 1:
            self.st["single"] += 1
        px = [wrap32(x << FRAC_SHIFT) for x, _ in s] * 2
        py = [y for _, y in s] * 2
        pmin = pmax = 0
        for i in range(1, 4):
            if py[i] < py[pmin]:
                pmin = i
            if py[i] > py[pmax]:
                pmax = i
        cury = py[pmin]
        limy = py[pmax]
        if cury == limy:
            if ndist != 1:
                self.st["flat"] += 1
            self.fill_line(color, cury, min(px[:4]), max(px[:4]))
            return
        if cury > self.cy2:
            self.count("fill: quad below the view")
            return
        if limy <= self.cy1:
            self.count("fill: quad above the view or ending on its first row")
            return
        if limy > self.cy2:
            self.count("fill: quad reaches below the view")
            limy = self.cy2
        ps1 = pmin + 4
        ps2 = pmin
        x1 = x2 = sl1 = sl2 = 0
        start = True
        while True:
            if start or py[ps1 - 1] == py[ps2 + 1]:
                if not start:
                    x1, x2 = self.fill_slope(color, x1, x2, sl1, sl2, cury, py[ps1 - 1])
                    cury = py[ps1 - 1]
                    if cury >= limy:
                        break
                    ps1 -= 1
                    ps2 += 1
                start = False
                while py[ps1 - 1] == cury:
                    ps1 -= 1
                while py[ps2 + 1] == cury:
                    ps2 += 1
                x1 = px[ps1]
                x2 = px[ps2]
                sl1 = cdiv(wrap32(x1 - px[ps1 - 1]), cury - py[ps1 - 1])
                sl2 = cdiv(wrap32(x2 - px[ps2 + 1]), cury - py[ps2 + 1])
            elif py[ps1 - 1] < py[ps2 + 1]:
                x1, x2 = self.fill_slope(color, x1, x2, sl1, sl2, cury, py[ps1 - 1])
                cury = py[ps1 - 1]
                if cury >= limy:
                    break
                ps1 -= 1
                while py[ps1 - 1] == cury:
                    ps1 -= 1
                x1 = px[ps1]
                sl1 = cdiv(wrap32(x1 - px[ps1 - 1]), cury - py[ps1 - 1])
            else:
                x1, x2 = self.fill_slope(color, x1, x2, sl1, sl2, cury, py[ps2 + 1])
                cury = py[ps2 + 1]
                if cury >= limy:
                    break
                ps2 += 1
                while py[ps2 + 1] == cury:
                    ps2 += 1
                x2 = px[ps2]
                sl2 = cdiv(wrap32(x2 - px[ps2 + 1]), cury - py[ps2 + 1])
        if cury == limy:
            self.fill_line(color, cury, x1, x2)

    # ---- tgp_render
    def render_pass(self, above):
        """One walk of the display list. MAME walks it twice a frame: once for the objects
        of command 1 and the direct polygons, once (above=True) for those of command 0x41."""
        if not self.enabled:
            return
        st = self.st
        v = self.v
        self.target = self.above if above else self.below
        v.t = [1.0, 0.0, 0.0, 0.0, 1.0, 0.0, 0.0, 0.0, 1.0, 0.0, 0.0, 0.0]
        self.old_z = 0.0
        off = 0
        while True:
            typ = self.readi(off)
            if not above:
                st["commands"][typ] = st["commands"].get(typ, 0) + 1
            if typ == 0:
                off += 2
            elif typ == 1:
                if not above:
                    st["objects"] += 1
                    self.push_object(self.readi(off + 2), self.readi(off + 4), self.readi(off + 6))
                off += 8
            elif typ == 0x41:
                if above:
                    st["objects41"] += 1
                    self.push_object(self.readi(off + 2), self.readi(off + 4), self.readi(off + 6))
                off += 8
            elif typ == 2:
                off = self.skip_direct(off) if above else self.push_direct(off)
            elif typ == 3:
                self.draw_objects()
                if not above:
                    st["viewports"] += 1
                self.set_viewport(*[self.readi16(off + 4 + 2 * k) for k in range(6)])
                off += 16
            elif typ == 4:
                adr = self.readi(off + 2)
                n = wrap32(self.readi(off + 4)) + 1
                for k in range(n):
                    self.tgp_ram[adr - 0x40000 + k] = self.readi16(off + 6 + 2 * k)
                off += 6 + n * 2
            elif typ == 5:
                adr = self.readi(off + 2)
                n = wrap32(self.readi(off + 4))
                for k in range(n):
                    self.poly_ram[(adr - 0x800000 + k) & 0x3fffff] = self.readi(off + 6 + 2 * k)
                off += 6 + n * 2
            elif typ == 6:
                adr = self.readi(off + 2)
                n = wrap32(self.readi(off + 4))
                for k in range(n):
                    v.lp[k + adr] = light_param(self.readi(off + 6 + 2 * k))
                off += 6 + n * 2
            elif typ == 7:
                v.spec_enable = bool(self.readi(off + 2) & 1)
                off += 4
            elif typ == 8:
                off += 4
            elif typ == 9:
                self.set_zoom(fmul(self.readf(off + 2), 4.0), fmul(self.readf(off + 4), 4.0))
                off += 6
            elif typ == 0xa:
                self.set_light(self.readf(off + 2), self.readf(off + 4), self.readf(off + 6))
                off += 8
            elif typ == 0xb:
                v.t = [self.readf(off + 2 + 2 * k) for k in range(12)]
                off += 26
            elif typ == 0xc:
                self.set_view_translation(self.readf(off + 2), self.readf(off + 4))
                off += 6
            else:
                break                                    # 0xf, or anything unknown
        self.draw_objects()
        if not above:
            st["list_words"] = off

    def run(self):
        self.render_pass(False)
        self.render_pass(True)
        return self


# ---- reports

BUCKETS = (1, 2, 4, 8, 16, 32, 64, 128, 256, 512)


def histogram(values):
    """Counts of values in the ranges 1, 2, 3-4, 5-8, ... up to 512."""
    h = [0] * len(BUCKETS)
    for x in values:
        for k, b in enumerate(BUCKETS):
            if x <= b:
                h[k] += 1
                break
    return h


def bucket_names():
    return ["1", "2"] + [f"{BUCKETS[k - 1] + 1}-{BUCKETS[k]}" for k in range(2, len(BUCKETS))]


def summary(r):
    """The workload numbers of a rendered frame, as a dict."""
    st = r.st
    covered = r.below.covered()
    return {
        "frame": r.frame.frame, "list": r.list_number, "list_words": st.get("list_words", 0),
        "objects": st["objects"], "objects41": st["objects41"], "direct_quads": st["direct_quads"],
        "viewports": st["viewports"], "records": st["records"], "rom_words": st["rom_words"],
        "max_object_records": st["max_object_records"],
        "unlinked": st["unlinked"], "culled": st["culled"], "to_clipper": st["to_clipper"],
        "clip_untouched": st["clip_untouched"], "clip_cut": st["clip_cut"],
        "clip_split": st["clip_split"], "clip_dropped": st["clip_dropped"],
        "clip_points": st["clip_points"], "after_clip": st["after_clip"],
        "drawn": st["drawn"], "empty": st["empty"], "lines": st["lines"], "single": st["single"],
        "flat": st["flat"], "moire_quads": st["moire_quads"], "dots": st["dots"],
        "span_dots": st["span_dots"], "spans": st["spans"], "covered": covered,
        "overdraw": st["dots"] / covered if covered else 0.0, "largest": st["largest"],
        "largest_box": st["largest_box"], "max_height": max(st["heights"], default=0),
        "max_width": max(st["widths"], default=0),
        "sort_keys": sum(k for _, k in st["sorts"]), "sorts": len(st["sorts"]),
        "max_quads_per_sort": st["max_quads_per_sort"],
        "max_keys_per_sort": max((k for _, k in st["sorts"]), default=0),
        "behind": r.stat["behind"], "blink": st["blink"], "unlit": st["unlit"],
        "polyram": st["objects_polyram"],
    }


def print_stats(r):
    st = r.st
    s = summary(r)
    print(f"frame {s['frame']}: list {s['list']}, {s['list_words']} words walked, commands "
          + ", ".join(f"{k:x}:{n}" for k, n in sorted(st["commands"].items())))
    print(f"  objects {s['objects']} (command 0x41: {s['objects41']}, from polygon RAM: {s['polyram']}), "
          f"direct quads {s['direct_quads']}, viewports {s['viewports']}")
    print(f"  polygon records read {s['records']} ({s['rom_words']} ROM words; largest object "
          f"{s['max_object_records']} records), points behind the eye {s['behind']}")
    print(f"  not linked {s['unlinked']}, culled as back faces {s['culled']}, "
          f"quads after culling {s['to_clipper']}")
    print(f"  clipper: untouched {s['clip_untouched']}, cut {s['clip_cut']}, split in two or more "
          f"{s['clip_split']}, dropped {s['clip_dropped']}; new points {s['clip_points']}; "
          f"quads after clipping {s['after_clip']}")
    print(f"  z rule (keep, min, max, zero): {st['zmode']}; light modes {sorted(st['lightmodes'])}; "
          f"moire quads drawn {s['moire_quads']}; blinking {s['blink']}, unlit {s['unlit']}")
    print(f"  sorts {s['sorts']} (quads, distinct keys): {st['sorts']}; NaN keys {st['nan_keys']}")
    print(f"  quads that wrote dots {s['drawn']}, none {s['empty']}; drawn as line {s['lines']}, "
          f"one point {s['single']}, one row {s['flat']}; last row lost to edge order "
          f"{st['last_row_skipped']}")
    print(f"  dots written {s['dots']} in {s['spans']} spans (span dots with the moire gaps "
          f"{s['span_dots']}), covered {s['covered']}, overdraw {s['overdraw']:.2f}")
    print(f"  largest quad {s['largest']} dots ({s['largest_box'][0]} wide, {s['largest_box'][1]} high); "
          f"highest {s['max_height']} rows, widest {s['max_width']} dots")
    for name in sorted(r.hit):
        print(f"  {name}: {r.hit[name]}")
    names = bucket_names()
    print("  rows per quad:        " + "  ".join(f"{n}:{c}" for n, c in zip(names, histogram(st["heights"]))))
    print("  widest span per quad: " + "  ".join(f"{n}:{c}" for n, c in zip(names, histogram(st["widths"]))))
    print("  dots per quad:        " + "  ".join(
        f"<={b}:{sum(1 for d in st['quad_dots'] if d <= b)}" for b in (4, 16, 64, 256, 1024, 4096, 16384, 190464)))


def check_geo(r, rom):
    """Compare the quads tools/geo_ref.py hands to the clipper with this model's."""
    g = Geo(rom)
    g.v = geo_ref.View()
    src = r.frame
    probe = Renderer(rom, src)                 # the view state before the walk
    for name in ("xc", "yc", "x1", "x2", "y1", "y2", "zoomx", "zoomy", "viewx", "viewy", "light",
                 "spec_enable"):
        setattr(g.v, name, getattr(probe.v, name))
    g.v.xc, g.v.yc = float(g.v.xc), float(g.v.yc)
    g.v.lp = dict(probe.v.lp)
    geo_ref.walk(geo_ref.DList(os.path.join(src.dir, "600000.bin"), r.list_number), g)
    mine = r.preclip
    print(f"geo_ref.py: {len(g.quads)} quads to the clipper, this model {len(mine)}")
    dp = dz = dl = dt = 0
    for (pa, za, la, ta, ma), (pb, zb, cb, lb, tb) in zip(g.quads, mine):
        if [[bits(c) for c in p[:3]] + p[3:] for p in pa] != [[bits(c) for c in p[:3]] + p[3:] for p in pb]:
            dp += 1
        if bits(za) != bits(zb):
            dz += 1
        tex = r.tgp_ram[tb - 0x40000]
        if la != lb and not tex & 0x400:
            dl += 1
        if ta != tb or bool(ma) != bool(cb & MOIRE):
            dt += 1
    print(f"  differing: points {dp}, sort key {dz}, brightness {dl}, colour address or moire {dt}")


def main():
    args = sys.argv[1:]
    if not args or args[0].startswith("-"):
        print(__doc__)
        return 1
    directory = args[0]
    rom_path = romset.DEFAULT
    out = None
    if "--rom" in args:
        rom_path = args[args.index("--rom") + 1]
    if "--out" in args:
        out = args[args.index("--out") + 1]
    frame = FrameDump(directory)
    rom = PolyRom(rom_path)
    r = Renderer(rom, frame).run()
    if out is None:
        out = os.path.join(ROOT, "build", "render", f"r3d_{frame.frame}.png")
    r.below.save_png(out)
    print(f"frame {frame.frame}: list {r.list_number}, {r.st['objects']} objects, "
          f"{r.st['drawn']} quads drawn, {r.below.covered()} dots covered -> {out}")
    if "--stats" in args:
        print_stats(r)
    if "--geo" in args:
        check_geo(r, rom)
    if "--check" in args:
        import render_check
        return render_check.check(r, verbose=True)
    return 0


if __name__ == "__main__":
    sys.exit(main())
