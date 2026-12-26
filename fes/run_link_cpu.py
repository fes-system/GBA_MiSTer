#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
"""Run the same ARM7 program with a shared cartridge and with an empty P2 slot."""

import argparse
from pathlib import Path
import re
import struct
import subprocess


HERE = Path(__file__).resolve().parent
RTL = HERE.parent / "rtl"


def simulation_source(path):
    # GHDL 2008 requires a non-reserved name for the upstream "default"
    # field and expressions at integer ports with different subtype bounds.
    # "+ 0" preserves the value and the formal range check.
    source = path.read_text()
    source = re.sub(r"(?ims)^\s*-- synthesis translate_off.*?-- synthesis translate_on", "", source)
    source = re.sub(r"\bdefault\b", "default_val", source, flags=re.I)
    if path.name in ("gba_gpu_drawer.vhd", "gba_top.vhd"):
        source = re.sub(r"(?im)^(\s*(?:addr_[ab]|ypos_mosaic)\s*=>\s*)(\w+),", r"\1\2 + 0,", source)
    if path.name == "SyncRamDualByteEnable.vhd":
        # The bench uses gsimu. Keep its behavior, drop only the dependency
        # on the separate unused Cyclone V synthesis implementation.
        source = re.sub(r"(?im)^(?:LIBRARY|USE) altera_mf.*$", "", source)
        start = source.index("   gsynth_cyclone5 :")
        end = source.index("   gsimu :", start)
        source = (source[:start] +
                  "   assert is_simu = '1' or is_cyclone5 = '0' severity failure;\n" +
                  source[end:])
    return source


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("work", type=Path, help="empty scratch directory outside the source tree")
    args = parser.parse_args()
    work = args.work.resolve(strict=True)
    if HERE.parent in [work, *work.parents] or any(p.name != "OWNER" for p in work.iterdir()):
        parser.error("supply a clean scratch directory outside the fork")

    def run(*cmd):
        subprocess.run(cmd, check=True, cwd=work)

    run("arm-none-eabi-as", "-mcpu=arm7tdmi", "-o", "link_cpu.o", HERE / "link_cpu.S")
    run("arm-none-eabi-objcopy", "-j", ".text", "-O", "binary", "link_cpu.o", "link_cpu.bin")
    program = (work / "link_cpu.bin").read_bytes()
    # The receiver's boot firmware does not contain the two downloaded
    # instructions. The cartridge also fits in the diagnostic ROM window.
    boot_size = 0x180
    if len(program) != boot_size + 8:
        parser.error("unexpected payload placement")
    (work / "link_bios.bin").write_bytes(program[:boot_size].ljust(16384, b"\0"))
    (work / "link.gba").write_bytes(program.ljust(32768, b"\0"))
    words = ",\n".join(f'x"{value:08X}"' for value, in struct.iter_unpack("<I", program))
    (work / "link_program.vhd").write_text(
        "library ieee; use ieee.std_logic_1164.all; package link_program is\n"
        "type program is array (natural range <>) of std_logic_vector(31 downto 0);\n"
        f"constant boot_words : natural := {boot_size // 4};\n"
        f"constant code : program := ({words}); end;\n")
    files = []
    for project in ("mem.qip", "gba.qip"):
        for line in (RTL / project).read_text().splitlines():
            if line.startswith("set_global_assignment -name VHDL_FILE "):
                name = line.split()[6]
                (work / name).write_text(simulation_source(RTL / name))
                files.append(name)
    flags = ["--std=08", "-fsynopsys", "-frelaxed", "-fexplicit"]
    run("ghdl", "-a", *flags, *files, "link_program.vhd", HERE / "link_cpu_tb.vhd")
    for mode in ("true", "false"):
        run("ghdl", "-r", *flags, "link_cpu_tb", "-gboth_carts=" + mode,
            "--assert-level=error", "--ieee-asserts=disable", "--max-stack-alloc=0")


if __name__ == "__main__":
    main()
