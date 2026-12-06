# Stage 4: the 3D layer in hardware

The plan for building the 3D layer, from the models that equal MAME to the Pocket. The
specification is `tools/render_ref.py` (MAME 0.289's 3D layer, 0 wrong dots in 343 frames);
`tools/hw3d_model.py` cuts it into the hardware blocks below and reproduces it exactly.

## Decisions taken with the user (15 Nov 2026)

- Dot for dot what MAME shows; no approximation that changes the picture.
- Nothing that only holds for Virtua Racing: the colour table is read from RAM, the list
  commands and modes VR never uses are built (direct polygons, the 0x41 pass, polygon RAM,
  blinking colours, z rules 0 and 3), per-game data stays data.
- Shown a fixed **2 frames after MAME**. The chain starts on a list only when MAME would show
  it (no start while the game is still writing). Lower latency is a later improvement.
- Two geometry engines, because one cannot finish the heaviest lists in two frames.

## Timing

A picture period is two frames (2,578,000 clocks at 74.25 MHz; a frame is 1,289,000).

- At the start of frame f, the list that MAME renders in frame f (680000's selection) is
  latched and the chain starts on it: A, then B, then C.
- During frames f+2 and f+3, D fills each row from the span lists just ahead of the beam
  and the 2D layer mixes the dots in (`m1_video`'s `poly_rgb`/`poly_hit`).
- So A+B+C have two frames; the span lists of the picture on screen and of the one being
  built are in two separate areas.

Worst frames of the model, in frames, without waiting for memory: A with two engines 1.23,
B 0.17, C 0.30, together 1.70 of 2.00. D needs at most 3,292 clocks for a row of 3,160 and a
head start of about 4,000 clocks. The margin of 0.30 frames has to cover the waits for the
SDRAM, which V60, TGP and the sound board share; this is measured before the blocks are
placed in memory (see Memory).

## Blocks

| Block | What it does | Estimate |
|---|---|---|
| A list walker | reads the display list (16-bit words), keeps the view state, hands each object (command 1, 0x41) and each direct list (2) to the free engine as a job; commands 4, 5, 6 write colour RAM, polygon RAM, light parameters after both engines are idle; command 3 and the list end close a sort group | 300 ALM |
| A engines (x2) | `fpe` with one microcode ROM read through both ports: per job derive frustum, zoom, normalized light; per record transform, cull, light, colour (colour RAM, palette copy, colour table), clip on four planes, project, write the quads | 2 x 1,450 ALM |
| B sort | per group a stable sort, larger key first: four counting passes of 8 bits over {key, record}, objects read in list order so that ties keep emission order | 300 ALM |
| C edges | per quad in drawing order: set up the edges (one division each), walk the rows, append one span word per row to that row's list | 700 ALM |
| D row fill | per row while it is shown: the span words into a line buffer (8 of them), 8 dots a clock, moire, half brightness; colour out to the 2D mixer | 410 ALM |
| memory | the 3D requesters onto the SDRAM job port | 200 ALM |

About 5,000 ALM in all. With the build of 15 Nov less the MultiPCM saving (10,960) that is
about 86 % of the FPGA; above 80 % timing gets hard, so further shrinking (I/O board,
68000) stays on the list.

Rules the blocks must keep (from the models):
- Sort key: the min or max (z rule 1, 2) of the four unclipped view-space z values, the
  previous quad's key (rule 0, also across objects), or 0 (rule 3). With two engines, a quad
  of rule 0 before the object's first own key carries a flag, and B resolves it in list
  order; each object leaves its last key in the object table for that.
- Ties are broken by emission order, which changes hundreds of dots.
- Clipper: four planes (bottom, top, left, right), no near plane, recursive, pieces keep
  colour and key; screen coordinates truncated toward zero.
- Fill: edge x in 16.16 from the vertex, slope (dx<<16)/dy truncated toward zero, rows from
  the upper vertex row up to but not including the lower, the last row one span from the
  two edge positions; two distinct points make a Bresenham line; moire draws dots with
  (x^y)&1 = 0.
- Colour: palette entry 0x1000 | (colour word & 0x3FF), each channel through the colour
  table at 910000 at (c<<8)|lum. The palette's half-brightness bit does not apply.

## Interfaces between the blocks

All blocks run on the 74.25 MHz clock. Each block that touches memory has its own port of
this shape (the arbiter in front of the SDRAM job port is built later):

    m_valid, m_ready      a job is taken in the clock both are high
    m_write, m_addr[25:2], m_wdata[31:0]
    m_line                a read of the 8-word line that contains m_addr: 8 words come back
    m_rvalid, m_rdata     read data, in order; a single read gives one word

**Quad record** (A writes, B and C read): 8 words, 8-word aligned, so one line read fetches
it: w0 the sort key (the float's bits); w1 {above [31], inherit [30], wide [29], moire [16],
half [15], colour [14:0]}; w2..w5 the four points {y[15:0], x[15:0]} as handed to the fill;
w6, w7 zero. `inherit`: a z rule 0 quad of an object made before the object set its own
key; B gives it the key of the quad before it in list order. `wide`: a coordinate does not
fit in 16 bits (never in Virtua Racing; not handled yet).

**Segment table** (A writes, B reads; on chip, 1,024 entries): one entry per object or
direct list in list order: line address of its first record, record count, `last_valid`
and `last_key` (the key the object left for the quads after it; z rule 0).

**Group table** (A writes, B and C read; 64 entries): above, first segment, segment count,
scissor x left, x right, y top, y bottom (16-bit signed, already limited to the screen as
`hw3d_model.Geometry.draw_objects` does).

**Order stream** (B writes, C reads): per group in table order, one word with the group's
record count, then the line addresses of its records in drawing order.

**Span lists** (C writes, D reads): span words {x left [31:23], length-1 [22:16], moire [15],
colour [14:0]}, modifier word with x left = 1FF for half brightness, seven to an 8-word block
whose first word links to the next block; a head table per picture (two), layer and row on
chip, written by C and read by D. A row's first block is fixed (layer*384 + row); after it the
row goes on in chunks of eight blocks with consecutive numbers (2026-12-05). In memory the
blocks with an even number lie one after another, and so do the odd ones (Star Wars Arcade:
the even ones in PSRAM 0, the odd ones in PSRAM 1), so D reads a chunk with two bursts of up
to 32 words at once, about 9.5 clocks a block (one block at a time took about 25: Star Wars'
reactor corridor, rows of up to 365 blocks, was shown with black stripes). D has 8 line
buffers and, while it is two rows or fewer ahead of the display, holds back new jobs of the
chain (g3d_mem's `d_urgent`).

**Display** (D to the 2D layer): D fills the rows of the picture shown a few rows ahead of
the beam into a ring of line buffers; the 2D layer reads x of the current row and gets
{hit, half, colour15} a clock later.

## Memory

**Measured (15 Nov, system simulation, attract mode with a coin):** without the 3D layer the
SDRAM already serves, per 20 frames, 1.65 million V60 reads, 0.69 million 2D character reads,
0.48 million sample reads and 0.11 million I/O board reads: at about 6 clocks a job, about 70 %
of its time. The 3D chain needs about 210,000 single jobs and 9,500 line reads per picture
(about 55 % of the SDRAM's time). Both do not fit together.

So the 3D layer works in the Pocket's two PSRAMs (16 MB each, unused so far), behind a
memory port of its own; the geometry engine's addresses stay what they are, the port decides
which memory answers:

| Area | Engine address (bytes) | Where | Size |
|---|---|---|---|
| polygon ROM (mpr-14890..14897), loaded there from the image | 1C00000 | PSRAM 0 | 16 MB |
| colour RAM (MAME's tgp_ram, starts zero) | 2C00000 | SDRAM | 1.5 MB |
| polygon RAM (starts zero; VR never uses it) | 3000000 | SDRAM | 16 MB |
| colour table (the V60 writes it) | 910000 | SDRAM | 48 KB |
| display lists (the V60 writes them) | 600000 | SDRAM | 128 KB |
| light parameters | 2E00000 | on chip or SDRAM | 2 KB |
| quad records (engine 0 at 2E80000, engine 1 at 2EC0000), sort work (2F00000, 2F20000: 128 KB each), order stream (2FA0000); the span blocks live at 1000000 and 1100000 | 2E80000-2FBFFFF | PSRAM 1 from offset 0 | 1.25 MB |

On chip: each engine's jobs, the palette copy of entries 1000-13FF and 0, the walker's
object table, B's histograms, C's row heads and tails (two layers, two pictures), D's line
buffers.

The PSRAMs need a faster controller than Screamer's former one (agg23's asynchronous
`psram.sv`, 8 clocks a halfword at 74.25 MHz, 16 a word: about 2.7 million clocks for the
3D traffic of one picture, more than a picture has). The chip (AS1C8M16PL-70, two dies of 4M x
16, address and data multiplexed) has no page mode; its synchronous burst mode is the way, and
it runs on the Pocket in released cores (GuardianSoul's PlayStation core, MIT, both chips at
up to 101.6 MHz with fixed latency). Plan: the chip clock is the system's 74.25 MHz (a
phase-shifted PLL copy through a gated DDIO register, no clock crossing), fixed latency code 5
(BCR 0x6D1F: synchronous, fixed, code 5, WAIT active high, half drive, no wrap, continuous),
bursts never across a 128-halfword row, CE# low at most 297 clocks. Then a 64-word burst costs
about 2.1 clocks a word, a random word 9: the 3D traffic of a picture takes 14 to 19 % of one
chip's time. Risks: I/O timing at full rate (phase to be tuned on the device), the clock must
stand still while a die is asynchronous or being configured, and a core before may have left
the chips in another mode (wake, write RCR and BCR on all four dies, restore 0x9D1F when
leaving). The engines' reads of the polygon ROM are sequential, so a read-ahead buffer per
engine hides their latency; the record writes go through a write buffer.

The polygon ROM is 4,194,304 words (16 MB), more than the plan assumed; the image grows by it
unless the loader can put it straight into the PSRAM (open). Reducing the SDRAM's load
(an instruction cache for the V60, line reads for the 2D characters) would help the rest of
the system too, but is not needed for the 3D layer any more.

## Order of work and tests

1. Engines: the microprogram grows by the job's view state, the clipper, the colour and
   direct polygons; checked in Verilator against `records.txt` of `tools/hw3d_dump.py`
   (stage data of the model for one frame), on the heaviest frames of attract and race.
2. List walker with two engines, same check, plus the object table.
3. B, C, D, each alone against `order.txt`, `spans.txt`, `runs.txt` of the same frames.
4. Into `m1_sys`: the system simulation's frame N against MAME's frame N-2; then the Pocket.

Known gap for later: MAME renders every frame, so blinking colours and palette changes
between the two frames of one list differ in MAME and are the same here. Virtua Racing has
no blinking colours; resolving the colour in D instead of A would close it.
