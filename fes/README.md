# FES port

This fork builds GBA for the FES DE25 against the FES MiSTer shell
(fes-system/fes ADR 0011). Upstream: https://github.com/MiSTer-devel/GBA_MiSTer. The `master` branch mirrors
upstream; port work is on `fes`. Port files live under `fes/`; every edit to
an upstream file is marked `FES:` with its reason.

## Changes from upstream

- No savestates, rewind or 2x resolution yet: upstream keeps savestates and
  the rewind buffer in DDRAM and draws 2x resolution to a framebuffer there,
  none of which the FES MiSTer shell offers yet. `DDRAM_*` are tied off;
  `ddram` and `savestate_ui` are not built, `gba_top` never saves or loads a
  state, and the savestate, rewind, 2XResolution and Storage menu entries, the
  Rewind and Savestates buttons and the savestate info strings are gone.
- ROM loading: upstream has Main_MiSTer write the file into DDRAM
  (`FS,GBA,Load,300C0000`) and then copies it into SDRAM. FES sends the file
  through ioctl, so `GBA.sv` writes each pair of 16-bit words straight into
  SDRAM at upstream's ROM address, through the controller's second channel,
  holding `ioctl_wait` until each write is done. The FLASH1M_V and cartridge
  quirk detection see the same words as before. Everything runs from SDRAM:
  the 64 MiB Matrix and 3D memory carts that upstream keeps in DDRAM are not
  supported.
- BIOS: the built-in BIOS is upstream's, Normmatt's open-source replacement
  (from VBA-M's BIOS emulation; GPL 2, see the licence override in
  `fes/port.toml`). FES ships no Nintendo BIOS. A `boot.rom` sent on index 0
  still replaces it, as upstream.
- Video: FES scales and places the picture itself, so the core gives the
  shell its native 240x160 picture (registered on its pixel enable, after the
  core's own colour modes) and its 3:2 aspect ratio, with no `video_mixer` or
  `video_freak`. The menu loses the options that only drove those helpers:
  scandoubler effects, scale and the ARC aspect ratios.
- SDRAM: upstream's controller (`rtl/sdram.sv`) at CAS latency 3, not 2. The
  core's clock is 100.66 MHz, above the DE25 chips' CAS 2 limit, and there is
  no CAS 2 read window there. Each word is taken a clock later; the GBA core
  waits on each read's ready, so the extra clock costs only time. A read is
  followed by one more idle clock, keeping upstream's clock between the last
  read word and a following write's data. The controller drives `SDRAM_DQ` from
  a registered word and enable (Quartus Pro drives no inout procedurally) and
  takes the PLL lock through a two-register synchroniser.
- SDRAM read: the words come through the shell's `fes_sdram_capture`, in the DQ
  pins' own registers, on a third PLL output 7.4 ns after `clk_sys`
  (`fes/sdram.toml`). A register in the fabric took them 2.6 ns too early for
  comfort: 0.03 to 0.08 ns of setup, in an analysis that knows no board delay.
  The controller still takes each word on the same edge, so the core sees no
  change. The start-up also loads the extended mode register of the DE25's
  chips (full drive strength), as their data sheet's start-up sequence does.
- Block RAM on Agilex 5: the backup RAM in `GBA.sv` and
  `rtl/SyncRamDualByteEnable.vhd`'s true dual port register both ports on
  their one clock (Agilex 5 has no two-clock true dual port) and read new data
  with byte enables (Agilex 5 has no `NO_NBE` read).
- Quartus Pro (the DE25's toolchain) is stricter than Quartus Standard: nets
  and variables are declared before their first use (the block at the top of
  `GBA.sv`; a net used in a port connection before its declaration would stay
  a 1-bit implicit net, Warning 16746), registers with an initial value sit at
  module scope (Warning 16754), only variables are assigned procedurally, the
  VHDL files compile into `work` (the RTL named a library `MEM` that the shell
  does not create), and `rtl/gba.qip` lists packages first and each entity
  before the files that instantiate it.
- The `turbosound` generic of `gba_top` and `gba_sound` is an integer, not a
  `std_logic`: Quartus Pro passes a Verilog value to a `std_logic` generic as
  `'X'`, which matched neither of `gba_sound`'s generate branches and so built
  no sound output at all.
- `GBA.sdc` keeps only the derives, as upstream's. GBA's own constraints are in
  `fes/port.sdc` and `fes/sdram.toml`.
- Pad: FES names a pad's buttons by place: A is the bottom one, B the right, X the
  left and Y the top. The `jn` line puts A on the right button and B
  on the bottom one, so B is left of A as on a real GBA. Fast forward is X.


## Local GBA link on DE25 (experimental)

**Link on next load** selects the arrangement when the cartridge arrives.
Off uses the original one-player save, clocking and video path. The two
linked settings run a second GBA with a separate CPU, memory, display and
controller. **Link audio** chooses which machine to hear. The two 240×160
pictures sit side by side in a 480×270 raster so the shell can present them
at 16:9 without changing either panel's aspect ratio.

- **Single Pak (BIOS)** leaves the second cartridge slot empty. Both machines
  receive the same user-supplied 16 KiB BIOS at file index 0. Use a BIOS
  that implements multiboot and leave Homebrew BIOS off. A game with a
  single-cartridge link mode supplies its own client over the serial link.
  The port does not include that firmware or any game.
- **Same Pak (P2 temporary)** gives both players read-only access to the
  loaded cartridge. P1 keeps the existing battery file. P2 starts with
  blank backup memory on every cartridge load. P2's changes are discarded
  on exit. This is for local play with the same game, not trades between
  persistent saves.

P2 uses 36 MiB through 36.75 MiB of the 64 MiB chip, above the 32 MiB ROM
window at 768 KiB. Each pair of memory clients shares one channel through
a round-robin arbiter. The SD backup channel still belongs to P1. While
linked, the controller rotates grants across ROM, work memory and backup
after servicing any outstanding refresh. The solo priority stays fixed. Fast
forward, CPU turbo, underclock and Flickerblend are off while linked.
P2 uses the frame history memory that Flickerblend needs in solo mode.
The GPU reads the previous word before replacing it. The history or P2
panel stays black until the first frame has filled that memory.

The link exchanges normal-mode bits and latches both multiplayer words on
the parent's start. SIOMULTI2 and SIOMULTI3 stay empty. The cycle counts
follow [mGBA's SIO timings](https://github.com/mgba-emu/mgba/blob/master/src/gba/sio.c).
The aligned register map follows the upstream
[GBA2P branch](https://github.com/MiSTer-devel/GBA_MiSTer/tree/906982d21d1e66854a6e9c27d2da2106f3727a8a).
This is a local pair, without UART, wireless, external cable or four-player
support. A link bus simulation does not establish BIOS or game compatibility.

Run the two bus endpoints and the scan-out and arbitration checks from the
fork root. Set WORK to your own scratch directory.

```sh
ghdl -a --std=93 --workdir="$WORK" rtl/proc_bus_gba.vhd rtl/reggba_serial.vhd rtl/gba_serial.vhd fes/link_tb.vhd
ghdl -r --std=93 --workdir="$WORK" link_tb --assert-level=error
ghdl -a --std=02 -frelaxed --workdir="$WORK" rtl/SyncRamDual.vhd rtl/cache.vhd fes/cache_tb.vhd
ghdl -r --std=02 -frelaxed --workdir="$WORK" cache_tb --assert-level=error
iverilog -g2012 -s pair_tb -o "$WORK/pair" fes/link_mux.sv fes/link_video.sv fes/pair_tb.sv
vvp "$WORK/pair"
```

The cache bench fills all 1024 lines, checks both words, replaces a line
with a different tag and tests reads at both ends of the invalidation
sweep. It also interrupts a fill between data beats. A fill writes the
saved lookup tag alongside the data. A tag write on its own marks the
line invalid.

To stress the shared chip, set `MISTEROSS` to FES's `sources/misteross`.
The bench overlaps four memory clients with P1's save reads, checks P2's
writes leave P1's data intact and runs the refresh check for 64 ms.

```sh
shell="$MISTEROSS/boards/de25nano/mister_shell/sys"
verilator --binary --timing -Wno-fatal --top-module link_sdram_tb --Mdir "$WORK" \
    fes/link_sdram_tb.sv fes/link_mux.sv rtl/sdram.sv "$shell/altddio_out.v" \
    "$shell/fes_sdram_capture.v" "$MISTEROSS/cores/fes-common/sim/sdram/fes_sdram_chip.v"
"$WORK/Vlink_sdram_tb"
```

Run both full ARM cores with GHDL, Python 3 and the ARM bare-metal binutils.
Pass an empty scratch directory outside the fork.

```sh
python3 fes/run_link_cpu.py "$CPU_WORK"
```

The diagnostic loads an original program through the BIOS write port and
probes the cartridge before the cache has finished clearing its tags.
The cache remembers that first read until it can answer. In the first
run both players execute from cartridge memory. In the second, P2 sees
the empty bus and starts in the test firmware. Each CPU reads a different
button, sends its word, waits for the multiplayer interrupt and writes both
words and its player ID to private EWRAM. P1 then sends two ARM instructions
from the cartridge over the normal 32-bit link. P2 jumps to the received
code in IWRAM. The bench checks the execution address, the resulting write
and the first colored pixels from both GPUs.

The runner also produces `link_bios.bin` (16 KiB) and `link.gba` (32 KiB)
in the scratch directory. For a kit diagnostic, bind that firmware as
`gba_bios` with Homebrew BIOS off. Select a linked mode and load the
cartridge. Expect green on the left and blue on the right. Red on the
left means an incorrect return word. Use this firmware only with this
diagnostic cartridge. It implements a small test transfer protocol.

The simulation uses behavioral external memory replies. Retail BIOS
multiboot, game compatibility and physical SDRAM, display and controller
operation need separate checks.
