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
