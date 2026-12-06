#!/usr/bin/env python3
"""The Model 1's four tile layers as MAME 0.289 draws them (segaic24.cpp, the System 24 tile
chip, as model1_v.cpp's screen_update calls it), from the dumps of the tile RAM (700000), the
character RAM (780000) and the palette (900000). Used by tools/render_check.py to tell which
dots of MAME's picture are tile dots; it is not part of the 3D model.

Layout of the tile RAM, in 16-bit words: four 64 x 64 maps at 0x0000 (layer 0 scroll), 0x1000
(layer 0 window), 0x2000 (layer 1 scroll), 0x3000 (layer 1 window); a line scroll table per
map at 0x4000 + 0x200 * map; horizontal scroll words at 0x5000 + map, vertical scroll words at
0x5004 + map; the window mask at 0x6000 (layer 0) and 0x6800 (layer 1): four words a screen
row, one bit for every 8 dots, the leftmost in bit 15; a set bit shows the window map, a clear
bit the scroll map. A map word: bits 13:0 character, bits 14:7 colour (16 palette entries
each), bit 15 category. A character is 8 x 8 dots of 4 bits, two words a row, the leftmost dot
in the top four bits of the first word; value 0 is transparent.

screen_update draws: backdrop pen 0; then draw(6) and draw(4), layer 1's window and scroll
maps with TILEMAP_DRAW_OPAQUE, which writes every dot of the map whatever its category and
value; then draw(2) and draw(0), category 0 of layer 0; then the 3D layer; then draw(7),
draw(5), draw(3), draw(1): category 1 of the four maps. The number passed to draw is
map * 2 + category.
"""
WIDTH, HEIGHT = 496, 384


class Tiles:
    def __init__(self, frame):
        self.tile = frame.tile
        self.char = frame.char
        self.pens = [frame.pen(k) for k in range(0x1000)]
        self.rows = {}
        self.unsupported = []       # draws that needed a mode this model does not have

    def char_row(self, code, row):
        """The eight 4-bit dots of one row of a character."""
        key = code << 3 | row
        r = self.rows.get(key)
        if r is None:
            a = code * 16 + row * 2
            w0, w1 = self.char[a], self.char[a + 1]
            r = (w0 >> 12, (w0 >> 8) & 15, (w0 >> 4) & 15, w0 & 15,
                 w1 >> 12, (w1 >> 8) & 15, (w1 >> 4) & 15, w1 & 15)
            self.rows[key] = r
        return r

    def map_row(self, m, sy, cat, opaque, any_category=False):
        """Row sy (0..511) of map m as 512 colours, -1 where a draw would not write: only
        tiles of category cat (any_category: all tiles); value 0 only with opaque."""
        tile = self.tile
        pens = self.pens
        base = m * 0x1000 + (sy >> 3) * 64
        out = []
        for col in range(64):
            val = tile[base + col]
            if not any_category and (val >> 15) != cat:
                out.extend((-1,) * 8)
                continue
            dots = self.char_row(val & 0x3fff, sy & 7)
            cbase = ((val >> 7) & 0xff) * 16
            if opaque:
                out.extend(pens[cbase + d] for d in dots)
            else:
                out.extend(pens[cbase + d] if d else -1 for d in dots)
        return out

    @staticmethod
    def put(row, wr, line, xa, xb):
        """Write line[xa..xb] where it is not -1."""
        for x in range(max(xa, 0), min(xb, WIDTH - 1) + 1):
            c = line[x]
            if c >= 0:
                row[x] = c
                if wr is not None:
                    wr[x] = 1

    def draw(self, pix, layer, opaque=False, wrote=None):
        """segas24_tile_device::draw for one layer number (map * 2 + category) into
        pix[y][x]; wrote[y][x] is set to 1 for every dot written."""
        tile = self.tile
        m = layer >> 1
        cat = layer & 1
        hscr = tile[0x5000 + m]
        vscr = tile[0x5004 + m]
        ctrl = tile[0x5004 + (m & 2)]
        mask = 0x6800 if layer & 4 else 0x6000
        if vscr & 0x8000:
            return                                   # layer switched off
        if ctrl & 0x6000:
            self.draw_split(pix, m, cat, opaque, wrote, hscr, vscr, (ctrl >> 13) & 3)
            return
        win = m & 1
        for y in range(HEIGHT):
            if hscr & 0x8000:
                h = (-tile[0x4000 + 0x200 * m + y]) & 0x1ff
            else:
                h = (-hscr) & 0x1ff
            # with the opaque flag this path writes every dot, whatever the tile's category
            src = self.map_row(m, (vscr + y) & 0x1ff, cat, opaque, any_category=opaque)
            line = (src[h:] + src[:h])[:WIDTH]
            row = pix[y]
            wr = wrote[y] if wrote is not None else None
            for blk in range(4):
                mw = tile[mask + y * 4 + blk]
                if win:
                    mw ^= 0xffff
                if mw == 0xffff:
                    continue
                x = blk * 128
                for b in range(16):
                    if not mw & (0x8000 >> b) and x < WIDTH:
                        self.put(row, wr, line, x, x + 7)
                    x += 8

    def draw_split(self, pix, m, cat, opaque, wrote, hscr, vscr, mode):
        """The modes in which a layer's two maps share the screen along one line instead of
        through the window mask (control bits 14:13 of the layer's first vertical scroll
        word): mode 1 above and below a row, modes 2 and 3 left and right of a column. The
        draw of the window map does nothing; the draw of the scroll map draws both. Here the
        opaque flag does respect the category (MAME's tilemap code, not draw_rect)."""
        if m & 1:
            return
        tile = self.tile
        table = 0x4000 + 0x200 * m
        linescroll = bool(hscr & 0x8000)
        first = m                                     # the map above, or left of, the line
        if mode == 1:
            v = (-vscr) & 0x1ff
            if not (-vscr) & 0x200:
                first ^= 1
        elif not linescroll:
            if not hscr & 0x200:
                first ^= 1
        for y in range(HEIGHT):
            row = pix[y]
            wr = wrote[y] if wrote is not None else None
            sy = (y + (vscr & 0x1ff)) & 0x1ff
            hw = tile[table + y] if linescroll else hscr
            h = hw & 0x1ff

            def line(mm):
                src = self.map_row(mm, sy, cat, opaque)
                k = (-h) & 0x1ff                      # screen x shows map x - h
                return (src[k:] + src[:k])[:WIDTH]

            if mode == 1:
                self.put(row, wr, line(first if y < v else first ^ 1), 0, WIDTH - 1)
            else:
                l1 = first
                if linescroll:
                    l1 = m if hw & 0x200 else m ^ 1
                self.put(row, wr, line(l1), 0, h - 1)
                self.put(row, wr, line(l1 ^ 1), h, WIDTH - 1)
