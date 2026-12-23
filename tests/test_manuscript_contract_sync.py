"""Verify 100% alignment between Nucleus generated headers and Manuscript-32 ISA spec."""

from __future__ import annotations

import os
import re
import sys
from pathlib import Path
import pytest


NUCLEUS_ROOT = Path(__file__).resolve().parent.parent
MANUSCRIPT_DIR = Path(os.environ.get("MANUSCRIPT_DIR", Path(__file__).resolve().parents[2] / "manuscript"))


def _import_manuscript():
    if not (MANUSCRIPT_DIR / "spec" / "ms32_isa.json").is_file():
        if os.environ.get("NUCLEUS_STANDALONE") == "1":
            pytest.skip("NUCLEUS_STANDALONE=1 set and Manuscript checkout not provided")
        raise FileNotFoundError(
            f"Manuscript ISA repository not accessible at {MANUSCRIPT_DIR}. "
            "Set MANUSCRIPT_DIR or NUCLEUS_STANDALONE=1."
        )
    if str(MANUSCRIPT_DIR) not in sys.path:
        sys.path.insert(0, str(MANUSCRIPT_DIR))
    from manuscript.isa import load_isa_spec
    from manuscript.codegen import (
        generate_c_headers,
        generate_intrinsics_header,
        generate_linker_script,
        generate_sv_decoder,
        generate_sva_assertions,
        generate_systemverilog_package,
    )
    return (
        load_isa_spec,
        generate_systemverilog_package,
        generate_sv_decoder,
        generate_sva_assertions,
        generate_c_headers,
        generate_intrinsics_header,
        generate_linker_script,
    )


def test_sv_pkg_and_decoder_match_manuscript_spec() -> None:
    (
        load_isa_spec,
        generate_systemverilog_package,
        generate_sv_decoder,
        generate_sva_assertions,
        _gen_c,
        _gen_intr,
        _gen_ld,
    ) = _import_manuscript()

    spec = load_isa_spec()
    pkg_path = NUCLEUS_ROOT / "rtl" / "include" / "ms32_isa_pkg.sv"
    dec_path = NUCLEUS_ROOT / "rtl" / "include" / "ms32_decoder_ref.sv"
    sva_path = NUCLEUS_ROOT / "rtl" / "include" / "ms32_decoder_sva.svh"

    pkg_text = pkg_path.read_text(encoding="utf-8")
    dec_text = dec_path.read_text(encoding="utf-8")
    sva_text = sva_path.read_text(encoding="utf-8")

    # Check sanitized MMIO_*_BASE localparams have no internal spaces
    assert not re.search(r"MMIO_[A-Z0-9_]+\s+_BASE", pkg_text), "Illegal space inside MMIO_*_BASE identifier"
    expected_pkg = re.sub(r"\b(MMIO_[A-Z0-9_]+?)\s+(_BASE)\b", r"\1\2", generate_systemverilog_package(spec))
    assert pkg_text == expected_pkg
    assert dec_text == generate_sv_decoder(spec)
    assert sva_text == generate_sva_assertions(spec)

    # Verify all 58 CSRs and all 12 exceptions exist in ms32_isa_pkg.sv
    for csr in spec.csrs_by_addr.values():
        ident = f"CSR_{csr.name.upper().replace('.', '_')}"
        assert ident in pkg_text
    for exc in spec.exceptions_by_code.values():
        assert exc["name"] in pkg_text


def test_sw_headers_and_linker_script_in_sync() -> None:
    (
        load_isa_spec,
        _gen_pkg,
        _gen_dec,
        _gen_sva,
        generate_c_headers,
        generate_intrinsics_header,
        generate_linker_script,
    ) = _import_manuscript()

    spec = load_isa_spec()
    exp_csr, exp_abi = generate_c_headers(spec)
    exp_intr = generate_intrinsics_header(spec)
    exp_ld = generate_linker_script(spec)

    sw_inc = NUCLEUS_ROOT / "sw" / "include"
    assert (sw_inc / "ms32_csr.h").read_text(encoding="utf-8") == exp_csr
    assert (sw_inc / "ms32_abi.h").read_text(encoding="utf-8") == exp_abi
    assert (sw_inc / "ms32_intrinsics.h").read_text(encoding="utf-8") == exp_intr
    assert (sw_inc / "nucleus_tang_primer_25k.ld").read_text(encoding="utf-8") == exp_ld


def test_register_reference_matches_manuscript_spec() -> None:
    """The exception and CSR chapters are generated: run `make sync` when this fails."""
    _import_manuscript()
    sys.path.insert(0, str(NUCLEUS_ROOT / "scripts"))
    import json

    import sync_manuscript as sync

    spec = json.loads((MANUSCRIPT_DIR / "spec" / "ms32_isa.json").read_text(encoding="utf-8"))
    text = sync.REGISTER_REFERENCE.read_text(encoding="utf-8")
    generated = text.split(sync.GEN_BEGIN)[1].split(sync.GEN_END)[0].strip()
    assert generated == sync.render_register_chapters(spec)
    # Values that are Nucleus's own choice must match the RTL
    core = (NUCLEUS_ROOT / "rtl" / "core" / "ms32_core.sv").read_text(encoding="utf-8")
    assert "IMPL_ID_VAL = 32'h4E55_0100" in core
    assert "EXT_MASK_VAL = ENABLE_FPU ? 32'h0000_007F : 32'h0000_003F" in core
