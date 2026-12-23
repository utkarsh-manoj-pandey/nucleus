"""Verify Nucleus Stage-0 Boot ROM (CRC-32 & bounds) and ISA diagnostic firmware on Golden ISS."""

from __future__ import annotations

import os
import sys
from pathlib import Path
import pytest


NUCLEUS_ROOT = Path(__file__).resolve().parent.parent
MANUSCRIPT_DIR = Path(os.environ.get("MANUSCRIPT_DIR", Path(__file__).resolve().parents[2] / "manuscript"))


def _get_manuscript_tools():
    if not (MANUSCRIPT_DIR / "spec" / "ms32_isa.json").is_file():
        if os.environ.get("NUCLEUS_STANDALONE") == "1":
            pytest.skip("NUCLEUS_STANDALONE=1 set and Manuscript checkout not provided")
        raise FileNotFoundError(f"Manuscript ISA repository not found at {MANUSCRIPT_DIR}")
    if str(MANUSCRIPT_DIR) not in sys.path:
        sys.path.insert(0, str(MANUSCRIPT_DIR))
    from manuscript.assembler import Assembler
    from manuscript.simulator import ManuscriptSimulator
    return Assembler, ManuscriptSimulator


def _make_itcm_payload(Assembler) -> bytes:
    payload_src = """
    .text
    .global _start
    _start:
        addi    s6, zero, 0x321
        li      a0, 0
        halt
    """
    img = Assembler(base_addr=0x10000000).assemble(payload_src)
    return img.to_ms32x()


def test_stage0_bootrom_primary_flash_boot() -> None:
    Assembler, ManuscriptSimulator = _get_manuscript_tools()
    rom_src = (NUCLEUS_ROOT / "sw" / "bootrom" / "boot_rom_stage0.s").read_text(encoding="utf-8")
    rom_img = Assembler(base_addr=0x00000000).assemble(rom_src)
    assert len(rom_img.flat_bytes()) <= 16 * 1024  # Fits in 8 x 18Kb GW5A B-SRAMs

    ms32x = _make_itcm_payload(Assembler)
    sim = ManuscriptSimulator()
    sim.load_image(rom_img)
    sim.memory.write_bytes(0x30200000, ms32x)

    res = sim.run(max_steps=10_000)
    assert res.halted and res.exit_code == 0
    assert "Stage-0 Boot ROM v3.0 Board=0x00" in res.uart_output
    assert "Verified flash image -> jumping to TCM" in res.uart_output
    assert sim.gpr[20] == 0x321  # s6 set by relocated ITCM image
    assert sim.memory.read_u32(0xF000000C) == 50_000_000 // 115_200


def test_stage0_bootrom_crc_corruption_and_recovery_fallback() -> None:
    Assembler, ManuscriptSimulator = _get_manuscript_tools()
    rom_src = (NUCLEUS_ROOT / "sw" / "bootrom" / "boot_rom_stage0.s").read_text(encoding="utf-8")
    rom_img = Assembler(base_addr=0x00000000).assemble(rom_src)
    ms32x = _make_itcm_payload(Assembler)

    # Corrupt 1 payload byte in Primary Flash so magic is intact but CRC-32 must reject it
    corrupt_primary = bytearray(ms32x)
    corrupt_primary[-1] ^= 0x55

    sim_rec = ManuscriptSimulator()
    sim_rec.load_image(rom_img)
    sim_rec.memory.write_bytes(0x30200000, bytes(corrupt_primary))
    sim_rec.memory.write_bytes(0x30300000, ms32x)
    res_rec = sim_rec.run(max_steps=15_000)
    assert res_rec.halted and res_rec.exit_code == 0
    assert "Primary flash image invalid; trying recovery" in res_rec.uart_output
    assert sim_rec.gpr[20] == 0x321

    # Missing both slots -> the ROM no longer halts: it waits for a serial-boot image
    sim_empty = ManuscriptSimulator()
    sim_empty.load_image(rom_img)
    res_empty = sim_empty.run(max_steps=10_000)
    assert not res_empty.halted
    assert "No bootable MS32X image" in res_empty.uart_output
    assert "SERIAL BOOT ready" in res_empty.uart_output


def test_soc_isa_diag_firmware_passes_golden_iss() -> None:
    Assembler, ManuscriptSimulator = _get_manuscript_tools()
    diag_src = (NUCLEUS_ROOT / "sw" / "tests" / "soc_isa_diag.s").read_text(encoding="utf-8")
    diag_img = Assembler(base_addr=0x00000000).assemble(diag_src)

    sim = ManuscriptSimulator()
    sim.load_image(diag_img)
    res = sim.run(max_steps=10_000)
    assert res.halted and res.exit_code == 0, f"diag failed: uart={res.uart_output!r}"
    assert "[NUCLEUS-DIAG] MS32IMAB_Zfx + Atomics + MPU + AUTO_SP_SWAP PASS" in res.uart_output


def _rom_sim(Assembler, ManuscriptSimulator):
    rom_src = (NUCLEUS_ROOT / "sw" / "bootrom" / "boot_rom_stage0.s").read_text(encoding="utf-8")
    rom_img = Assembler(base_addr=0x00000000).assemble(rom_src)
    sim = ManuscriptSimulator()
    sim.load_image(rom_img)
    return sim


def test_stage0_serial_boot_over_uart() -> None:
    """Host spams sync bytes, then sends an MS32X image: the ROM streams it into TCM and runs it."""
    Assembler, ManuscriptSimulator = _get_manuscript_tools()
    ms32x = _make_itcm_payload(Assembler)
    sim = _rom_sim(Assembler, ManuscriptSimulator)
    sim.feed_uart_rx(bytes([0xA5] * 8) + ms32x)
    res = sim.run(max_steps=200_000)
    assert res.halted and res.exit_code == 0, res.uart_output
    assert "SERIAL BOOT ready" in res.uart_output
    assert "OK " in res.uart_output
    assert sim.gpr[20] == 0x321


def test_stage0_serial_boot_rejects_bad_crc_then_accepts_good_image() -> None:
    Assembler, ManuscriptSimulator = _get_manuscript_tools()
    ms32x = _make_itcm_payload(Assembler)
    bad = bytearray(ms32x)
    bad[-1] ^= 0x01
    sim = _rom_sim(Assembler, ManuscriptSimulator)
    sim.feed_uart_rx(b"\xa5" + bytes(bad) + ms32x)
    res = sim.run(max_steps=300_000)
    assert "ERR 02" in res.uart_output
    assert res.halted and res.exit_code == 0
    assert sim.gpr[20] == 0x321


def test_stage0_serial_boot_rejects_out_of_bounds_header_before_writing() -> None:
    """A header targeting memory outside TCM must be refused before any payload byte lands."""
    Assembler, ManuscriptSimulator = _get_manuscript_tools()
    import struct
    import zlib
    payload = b"\xde\xad\xbe\xef" * 4
    header = struct.pack("<4sIIIII", b"MS32", 1, 0x0000_0100, 0x0000_0100, len(payload), zlib.crc32(payload))
    sim = _rom_sim(Assembler, ManuscriptSimulator)
    sim.feed_uart_rx(b"\xa5" + header + payload)
    res = sim.run(max_steps=100_000)
    assert "ERR 01" in res.uart_output
    assert not res.halted
    assert sim.memory.read_u32(0x100) != 0xEFBEADDE
