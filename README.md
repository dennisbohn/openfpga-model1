# Sega Model 1 for the Analogue Pocket

An openFPGA core for the Analogue Pocket that plays the games of Sega's Model 1 arcade board.

| Game | MAME set | Also needed |
|---|---|---|
| Virtua Racing | `vr` | `model1io` |
| Virtua Formula | `vformula` | `vr`, `model1io` |
| Virtua Fighter | `vf` | `model1io` |
| Star Wars Arcade | `swa` | `model1io` |
| Wing War | `wingwar` | `model1io2` |

NetMerc, the sixth Model 1 game, is not supported.

This core is not a 1:1 replica of the Model 1 hardware, and it was checked against MAME, not against a real
board. See [How this core was made](#how-this-core-was-made) and [How the core works](#how-the-core-works).

## Features

- All five games above, with sound: the sound board (68000, YM3438, two MultiPCM) and Star Wars Arcade's music
  board (Z80 and MPEG audio)
- The complete 3D pipeline in the FPGA: geometry with two floating-point engines, sorting, edge walking and
  rows painted just ahead of the display
- Each game's own settings in the core menu (Free Play, difficulty and more, read from and written to the game's
  EEPROM)
- Saves: backup RAM and EEPROM settings, per game; the save files are created on their own
- Analog steering, flight sticks and pedals with a docked analog controller; on the d-pad a "Selection Helper" for
  the menus that need a wheel position (course select, name entry)
- Test button and Reset Game in the core menu
- Cheats as check boxes in the core menu: No Damage in Star Wars Arcade, Virtua Fighter (player 1) and Wing War,
  Weak Enemy in Wing War
- Two players in the Dock (Virtua Fighter; Star Wars Arcade's gunner)
- Virtua Racing's picture format in the core menu: Auto (4:3 on the Pocket's screen, 16:9 in the Dock), 4:3 or 16:9

## Installation

1. Copy the contents of the release ZIP to the root of your SD card.
2. Build the game files from your own MAME ROM sets (next section).

### Building the game files from MAME ROM sets

The core does not load MAME ZIPs directly. Each game is one file, `<game>.bin`, which is built once from your
MAME sets. No ROMs are included in this core.

1. Copy your MAME ZIPs to `Assets/segamodel1/common/` on the SD card: the game's set and the sets in the table at the
   top (`model1io.zip`, for Wing War `model1io2.zip`; for Virtua Formula also `vr.zip`). Star Wars Arcade and Wing War
   need the sets of MAME 0.289 or newer, see [below](#star-wars-arcade-and-wing-war-mame-0289-or-newer).
2. Run the [**Sega Model 1 ROMs**](https://github.com/dennisbohn/pocket-plugin-model1) plugin in
   [pupdate](https://github.com/mattpannella/pupdate) or in Pocket Sync. To add it:
   - pupdate: Plugins → Install from GitHub..., then enter `dennisbohn/pocket-plugin-model1`
   - Pocket Sync: Plugins → Add Plugin, then enter `https://github.com/dennisbohn/pocket-plugin-model1`

   Both fetch the latest release and keep the plugin up to date.

The plugin finds every file by its CRC, so merged, split and non-merged sets all work and file names do not
matter. It checks the result and never writes an incomplete file. If something is missing, it names the file,
its CRC and the ZIP it normally comes in. Existing saves are never touched.

**Without the plugin:** `build_roms.py` (in the release; Python 3.8 or newer, nothing else to install) does the same
on a PC. With the card in a card reader and the ZIPs in `Assets/segamodel1/common/`:

```
python build_roms.py <SD card>/Assets/segamodel1/common
```

`python build_roms.py --help` shows the options (other places to look for ROM files, one game only, replacing
differing images).

**With the Arcade ROM Builder:** every game comes with an MRA file (in `Assets/segamodel1/Chainy.Model1/`), so the
[Arcade ROM Builder](https://github.com/mattpannella/pocket-plugin-rom-builder) plugin from pupdate's plugin catalog
can build the game files too. It uses your own MAME folder if you set one, and gets missing files from an online
source. Please read the next section for Star Wars Arcade and Wing War.

### Star Wars Arcade and Wing War: MAME 0.289 or newer

Both games need `315-5711.bin` (in `swa.zip` and `wingwar.zip`), the program of the 3D coprocessor. MAME sets up to
0.288 contain a faulty dump of it with two wrong bits (CRC `c5ddb8fc`); MAME 0.289
[corrected it](https://github.com/mamedev/mame/commit/baf9dd2fb3f1a21d58bdb3177eaf595db9ef5098) (CRC `6a21f304`). With
the faulty file, the machine gun in Wing War does no damage.

- The Sega Model 1 ROMs plugin and `build_roms.py` accept only the correct file and otherwise report it as missing.
- The Arcade ROM Builder uses the faulty file too, with the warning `315-5711.bin has crc c5ddb8fc, not 6a21f304`. If you
  see it, set a MAME folder with the newer sets in the plugin, delete `swa.bin` and `wingwar.bin` from
  `Assets/segamodel1/common/` and run it again.

### Updating from 1.0.0

Copy the new release over the old one, then run the Sega Model 1 ROMs plugin (version 1.1.0 or newer) or the new
`build_roms.py` once more. It makes the game files smaller (21 to 28 MB instead of 44 MB), so the games load faster;
the MAME ZIPs are not needed for this. Game files made for 1.0.0 still work, they only load as slowly as before. The
smaller files do not work with core 1.0.0.

### Saves

There is nothing to set up. The Pocket writes a game's saves to `Saves/segamodel1/common/` when you leave the game
with Quit, and creates the files the first time.

## Controls

| Pocket | Virtua Racing / Virtua Formula | Virtua Fighter | Star Wars Arcade | Wing War |
|---|---|---|---|---|
| D-pad | Steering | Move | Flight stick | Flight stick |
| A | Camera | Kick | Laser | Missile |
| B | Gas | Punch | Torpedo | Gun |
| X | | | View | View |
| Y | Brake | Guard | | Smoke |
| R / L | Shift up / down | | Throttle + / - | Throttle + / - |
| Start / Select | Start / Coin | Start / Coin | Start / Coin | Start / Coin |

The Pocket's controller settings show these names per game.

**In the Dock**, R2 and L2 are also gas and brake in Virtua Racing and Virtua Formula, and throttle + and - in Star
Wars Arcade and Wing War, on controllers with analog triggers and on those with plain buttons.

**Test menu:** open it with "Test button" in the core menu. In the test menu, B moves the cursor (select) and A
enters, in every game. Virtua Racing and Virtua Formula change a value with their blue and yellow buttons:
d-pad left = blue, d-pad right = yellow.

## Known issues and limits

- **Star Wars Arcade, reactor corridor:** the passage stutters. Its heaviest pictures need more geometry time
  than the game gives them, so not every picture can be shown. The original board was probably not smooth there
  either; MAME, which draws in zero time, is.
- **No link board:** Virtua Racing and Virtua Formula run with LINK ID = NO LINK only. There is no linked play,
  and CAR COLOR / CAR NUMBER in the test menu have no effect (the game colours the car only as link MASTER).
  SLAVE and LIVE wait for ever at NETWORK CHECKING.
- **The coprocessor tests report a fault:** Star Wars Arcade's MEMORY TEST ends with "TGP TROUBLE", and Virtua
  Racing's and Virtua Fighter's TGP TEST say "UNABLE TO STOP !!". MAME shows the same. The games play normally.
- **MAME's known issues** are probably in this core as well (see above).
- The FPGA is full: the core uses 97 % of the logic and 98 % of the block RAM. Larger additions (for example
  the link board) do not fit.

## How this core was made

This is a **vibe-coding project**. I did not write this core line by line myself. I directed the work and tested
it, and an AI coding assistant (Claude, by Anthropic) wrote the hardware description, the tools and the tests.
Most of the real work behind it was done by other people:

- the **MAME** developers, who worked out over many years how the Model 1 board behaves. Without MAME's driver
  this core would not exist;
- **alphanu1**, whose [Sega Model 1 core for MiSTer](https://github.com/alphanu1/sega-model1-mister) this core
  started from and still takes parts from;
- the authors of the other projects listed under [Credits](#credits).

**I do not own an original Model 1 board.** Most of the checking was done against MAME: CPU traces in lockstep with
MAME, recorded MAME sessions replayed frame by frame, and pictures compared dot for dot with MAME's. Where something
looked odd, such as a graphics glitch, I looked at videos of real machines online (see [Credits](#credits)) to see
whether the original shows it too. That is as close to real hardware as this core has come. Where MAME is wrong and
no video shows it, this core is most likely wrong in the same way.

## How the core works

A 1:1 copy of the Model 1 would not have been possible even with an original board on the desk:

- **Size.** The Model 1 is several boards with dozens of chips: a V60 CPU, a TGP coprocessor, Sega's 3D chips, the
  tile chips of the 2D layer, a sound board with a 68000, an FM chip and two sample chips, an I/O board with a Z80,
  and in Star Wars Arcade a music board with a second Z80 and an MPEG audio decoder. The Pocket has one FPGA with
  18,480 logic cells and 308 small RAM blocks (10 Kbit each), plus external memory. Copying every chip gate by
  gate would need many times that.
- **Nothing to copy.** Sega's 3D chips are undocumented. No schematics or chip-level descriptions are public, and
  MAME reproduces their results in C++, not their circuits. For the TGP, the only reference is MAME's model of it.
- **One clock.** The original chips run at their own clocks. In the core everything runs from the Pocket's
  74.25 MHz clock. The programs run at the original speed as far as MAME knows it. Where nobody knows the
  hardware's timing, for example how long the 3D chips need for a picture, the core has a timing of its own.
  That is why Star Wars Arcade's heaviest corridor stutters on the Pocket while MAME, which draws in zero time,
  stays smooth.

So the core reproduces what the board does, the same pictures and the same sound, with circuits designed for the
Pocket:

| Part of the board | Original | In this core | Checked against |
|---|---|---|---|
| Main CPU | NEC V60 | New: a microprogrammed V60 (one small data path, one micro-operation per clock) | MAME, instruction by instruction in lockstep |
| Coprocessor | Fujitsu MB86233 (TGP) with Sega's program | From alphanu1's MiSTer core (written after MAME's model of the chip), rebuilt for speed | MAME, recorded command streams replayed bit for bit |
| 3D geometry | Sega's 3D board | New: a list walker and two microprogrammed floating-point engines, following MAME's C++ (floating-point units from the MiSTer core) | MAME's 3D picture, dot for dot |
| 3D drawing | Sega's 3D chips | New: sorting, edge walking, and each row painted just before it is shown, from the Pocket's PSRAM (MAME draws the whole picture at once) | MAME's 3D picture, dot for dot |
| 2D layer | Sega's tile chips | From alphanu1's MiSTer core, line scroll added | MAME's pictures |
| I/O board | Z80, EEPROM, inputs | New: a microprogrammed Z80 | The MiSTer core's Z80 (tv80), at its pins on every clock |
| Sound CPU | Motorola 68000 | New: a microprogrammed 68000; its bus timing is copied from fx68k | MAME in lockstep, fx68k at its pins |
| FM sound | Yamaha YM3438 | JT12 by jotego, unchanged | JT12 is a chip-level design of its own |
| Sample sound | Two Sega MultiPCM | Both chips in one circuit, derived from the MiSTer core's | The MiSTer core's MultiPCM, at its pins on every clock |
| Music board (Star Wars Arcade) | Z80 and MPEG audio decoder | The I/O board's Z80 runs the music program in turns with its own; a new MPEG-1 Layer II decoder in hardware | MAME's decoder (within one step of its floating point) |
| Memory | ROMs and RAMs on every board | The game's files as one image in the SDRAM; 3D data in both PSRAMs; small RAMs inside the FPGA | |

"Microprogrammed" means a small circuit that does an instruction in many simple steps instead of all at once.
The original chips needed the parallel logic to be fast enough; the FPGA's clock is fast enough to do the same
work step by step, in a fraction of the space.

## Credits

- **MAME** and its developers: the Model 1 driver, the reference for everything here.
  <https://www.mamedev.org/>
- **alphanu1**, [sega-model1-mister](https://github.com/alphanu1/sega-model1-mister) (GPL-3.0-or-later): 2D video
  (tile fetch, mixer, palette, video timing), the TGP coprocessor (rebuilt for speed here), the floating-point
  units of the geometry engines, sound board parts (MultiPCM, sample fetch and rate, serial port)
- **Jose Tejada (jotego)**, [JT12](https://github.com/jotego/jt12) (GPL-3.0-or-later): the YM3438 FM chip
- **Jorge Cwik (ijor)**, [fx68k](https://github.com/ijor/fx68k) (GPL-3.0): the 68000's bus timing, copied into the
  new 68000, and the reference it was checked against
- **Guy Hutchison**, tv80: the Z80 of the MiSTer core, the reference the new Z80 was checked against
- **GuardianSoul**, openFPGA PlayStation core: the PSRAM burst-mode configuration that the PSRAM controller here
  follows (MIT)
- **Analogue**: the openFPGA core template and documentation
- **mmnbass**, [openfpga-System32](https://github.com/mmnbass/openfpga-System32): the idea of building the game
  files from MAME sets with a pupdate / Pocket Sync plugin and a Python script (`build_roms.py` here is a script
  of its own)
- The YouTube channels [@segamodelking2307](https://www.youtube.com/@segamodelking2307) and
  [@retromuel](https://www.youtube.com/@retromuel): recordings of real Model 1 machines, used to check whether
  graphics glitches seen in the core also appear on the original
- Written with **Claude** (Anthropic)

The V60 CPU, the 68000 and Z80 of the sound and I/O boards, the 3D pipeline and the PSRAM controller are new
designs made for this core.

## License

GPL-3.0-or-later. The files taken from other projects keep their own copyright and licence notices.

Sega, Model 1, Virtua Racing, Virtua Formula, Virtua Fighter and Wing War are trademarks of SEGA. Star Wars is a
trademark of Lucasfilm. This project is not affiliated with or endorsed by either.
