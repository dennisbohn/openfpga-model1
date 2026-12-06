# Files from the Sega Model 1 core for MiSTer

Taken from alphanu1's [sega-model1-mister](https://github.com/alphanu1/sega-model1-mister), commit
`0d062e0ba90146f8c8c97de74559e4e4eb1a12cd` (2026-11-12), GPL-3.0-or-later (see `LICENSE`). The folder
structure is that repository's. Only the files that this core's build and its tests use are here.

Inside that repository, and so inside this folder, are parts by other authors with their own licences
(`THIRD-PARTY.md` and the file headers):

- `rtl/sound/jt12/`: JT12 by Jose Tejada (jotego), GPL-3.0-or-later, the YM3438 FM chip of the core
- `rtl/cpu/tv80/`: tv80 by Guy Hutchison, used only by the tests (the reference for the core's own Z80)
- `rtl/sound/fx68k/`: fx68k by Jorge Cwik (ijor), GPL-3.0, used only by the tests (the reference for the core's
  own 68000, whose bus timing logic is copied from it)

## Changes made here

Six files are changed against that commit, in November and December 2026; `LOCAL_CHANGES.patch` holds the
exact changes, and the changes are commented in the files, most of them marked `(openfpga-model1)`:

| File | Change |
|---|---|
| `rtl/io/m1_ioz80.sv` | a second set of analog inputs (Star Wars Arcade's second stick) |
| `rtl/sound/m2_i8251.sv` | one register access per bus cycle (Virtua Fighter's sound driver lost commands) |
| `rtl/sound/m2_pcm_fetch.sv` | the sample cache's tags kept in the same block RAM as its lines (space) |
| `rtl/sound/m2_pcm_rate.sv` | an output strobe: a pulse each time a new sample pair is out |
| `rtl/video/m1_video.sv` | 408 lines a frame, scroll registers taken at the first visible line, line scroll (Wing War), the timing kept running while a game loads, the 3D layer's place among the layers |
| `rtl/video/m1_video_timing.sv` | a shorter line on request (less blanking, a faster frame) |
