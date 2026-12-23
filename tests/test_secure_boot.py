"""Secure boot: the LMS signer against RFC 8554, and the real boot ROM on the real RTL against
signed, unsigned and tampered images (the RTL part is skipped without Verilator).
"""

from __future__ import annotations

import hashlib
import json
import os
import shutil
import signal
import struct
import subprocess
import sys
import time
import zlib
from pathlib import Path

import pytest
from conftest import die_with_parent

ROOT = Path(__file__).resolve().parent.parent
MANUSCRIPT_DIR = Path(os.environ.get("MANUSCRIPT_DIR", ROOT.parent / "manuscript"))
sys.path.insert(0, str(ROOT / "scripts"))

import nucleus_dbg as dbg  # noqa: E402
import nucleus_sign as sign  # noqa: E402
from nucleus_serial import open_port  # noqa: E402

TCM = 0x1000_0000
SEED = bytes.fromhex("558b8966c48ae9cb898b423c83443aae014a72f1b1ab5cc85cf1d892903b5439")
IDENT = bytes.fromhex("d08fabd4a2091ff0a8cb4ed834e74534")


@pytest.fixture(scope="module")
def nodes() -> list[bytes]:
    return sign.tree(IDENT, SEED)


def test_signer_reproduces_the_rfc8554_vector(nodes: list[bytes]) -> None:
    """RFC 8554 appendix F, test case 2, sig[0]: same parameter set as the boot ROM."""
    assert nodes[1].hex() == "32a58885cd9ba0431235466bff9651c6c92124404d45fa53cf161c28f1ad5a8e"
    message = bytes.fromhex("0000000500000004215f83b7ccb9acbcd08db97b0d04dc2b"
                            "a1cd035833e0e90059603f26e07ad2aad152338e7a5e5984bcd5f7bb4eba40b7")
    c = bytes.fromhex("3d46bee8660f8f215d3f96408a7a64cf1c4da02b63a55f62c666ef5707a914ce")
    sig = sign.lms_sign(IDENT, SEED, nodes, 3, message, c)
    # SHA-256 of the 2508 signature bytes printed in the RFC
    assert hashlib.sha256(sig).hexdigest() == "7e3c3836d68274c43edaaaac98a51d2109ae7fd05704555636006a38f0b602d4"
    pub = sign.public_key(IDENT, nodes[1])
    assert sign.lms_verify(pub, message, sig)
    assert not sign.lms_verify(pub, message[:-1] + b"\0", sig)


def test_a_leaf_is_never_used_twice(tmp_path: Path) -> None:
    key = tmp_path / "k"
    key.write_text(json.dumps({"next_leaf": 1022, "id": "", "root": "", "seed": ""}))
    assert sign.take_leaf(key)["next_leaf"] == 1022
    assert json.loads(key.read_text())["next_leaf"] == 1023 and key.stat().st_mode & 0o077 == 0
    (tmp_path / "k.lock").touch()                          # a second signer at the same moment
    with pytest.raises(SystemExit, match="in use"):
        sign.take_leaf(key)
    (tmp_path / "k.lock").unlink()
    assert sign.take_leaf(key)["next_leaf"] == 1023
    with pytest.raises(SystemExit, match="used up"):
        sign.take_leaf(key)


# ---- The ROM on the RTL --------------------------------------------------------------------

def container(payload: bytes, load: int = TCM, entry: int | None = None) -> bytes:
    return struct.pack("<4sIIIII", b"MS32", 1, load if entry is None else entry, load, len(payload),
                       zlib.crc32(payload)) + payload


@pytest.fixture(scope="module")
def kit(tmp_path_factory, nodes):
    if shutil.which("verilator") is None:
        pytest.skip("verilator is not installed in PATH")
    if not (MANUSCRIPT_DIR / "manuscript" / "assembler.py").is_file():
        pytest.skip("Manuscript-32 checkout not found")
    subprocess.run(["make", "-s", "vboard_build", f"MANUSCRIPT_DIR={MANUSCRIPT_DIR}"], cwd=ROOT, check=True)
    tmp = tmp_path_factory.mktemp("secure")
    rom = tmp / "rom.word.hex"
    rom.write_text(sign.provision((ROOT / "build/fw/bootrom.word.hex").read_text(),
                                  sign.public_key(IDENT, nodes[1]), min_svn=5))

    def app(text: str) -> bytes:
        src, out = tmp / "app.s", tmp / "app.bin"
        src.write_text(f""".text
_start:
    la    a0, msg
1:  lbu   t1, 0(a0)
    beqz  t1, 3f
    li    t0, 0xF0000000
2:  lw    t2, 8(t0)
    andi  t2, t2, 1
    beqz  t2, 2b
    sw    t1, 0(t0)
    addi  a0, a0, 1
    j     1b
3:  li    a0, 0
    halt
msg: .asciz "<{text}>\\n"
""")
        subprocess.run([sys.executable, "-m", "manuscript", "asm", str(src), "-o", str(out), "--base", hex(TCM),
                        "--format", "bin"], env=dict(os.environ, PYTHONPATH=str(MANUSCRIPT_DIR)), check=True,
                       capture_output=True)
        return out.read_bytes()

    def signed(image: bytes, leaf: int, svn: int = 5, seed: bytes = SEED, tree=nodes) -> bytes:
        version = struct.pack("<I", svn)
        sig = sign.lms_sign(IDENT, seed, tree, leaf, version + image, bytes([leaf & 255]) * 32)
        return image + b"\0" * (-len(image) % 4) + b"MSIG" + version + sig

    return tmp, rom, app, signed


class SecureBoard:
    def __init__(self, tmp: Path, rom: Path, primary: bytes | None = None, recovery: bytes | None = None) -> None:
        args = []
        for name, image, at in (("p", primary, 0x20_0000), ("r", recovery, 0x30_0000)):
            if image is not None:
                (tmp / name).write_bytes(image)
                args += ["--flash", f"{tmp / name}@{at:#x}"]
        self.proc = subprocess.Popen([str(ROOT / "build/vboard/vboard"), f"+BOOT_HEX={rom}", "--link",
                                      str(tmp / "uart"), *args], stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                                     text=True, preexec_fn=die_with_parent)
        assert self.proc.stdout is not None and "serial console" in self.proc.stdout.readline()
        self.port = open_port(str(tmp / "uart"))
        self.seen = b""

    def __enter__(self):
        return self

    def __exit__(self, *_exc) -> None:
        self.port.close()
        self.proc.terminate()
        self.proc.wait(10)

    def until(self, *texts: str, timeout: float = 25) -> str:
        """Read the console until one of the texts shows up; return everything read since the last call."""
        deadline = time.monotonic() + timeout
        while not any(t.encode() in self.seen for t in texts):
            assert time.monotonic() < deadline, self.seen
            self.seen += self.port.read(0.05)
        out, self.seen = self.seen.decode("latin-1"), b""
        return out


def test_signed_flash_image_boots_and_debug_port_is_locked(kit, tmp_path: Path) -> None:
    _, rom, app, signed = kit
    code = app("signed one")
    code += bytes(range(256)) * 5 + b"xyz"                 # odd size: padding before the trailer
    with SecureBoard(tmp_path, rom, signed(container(code), leaf=1023)) as b:
        out = b.until("<signed one>", "SERIAL BOOT ready")
        assert "<signed one>" in out and "invalid" not in out
        with pytest.raises(dbg.DebugError, match="cannot attach"):
            dbg.Target(b.port, lambda _data: None, timeout=0.3).attach()


def test_bad_primary_falls_back_to_signed_recovery(kit, tmp_path: Path) -> None:
    _, rom, app, signed = kit
    evil = bytearray(signed(container(app("original")), leaf=2))
    at = evil.index(b"<original>")
    evil[at:at + 10] = b"<modified>"
    size = struct.unpack_from("<I", evil, 16)[0]
    struct.pack_into("<I", evil, 20, zlib.crc32(evil[24:24 + size]))       # the attacker repairs the CRC
    with SecureBoard(tmp_path, rom, bytes(evil), signed(container(app("recovery")), leaf=3)) as b:
        out = b.until("<recovery>", "<modified>", "SERIAL BOOT ready")
        assert "trying recovery" in out and "<recovery>" in out and "<modified>" not in out


@pytest.mark.parametrize("half", [0, 1])
def test_serial_boot_rejects_every_forgery(kit, tmp_path: Path, half: int) -> None:
    _, rom, app, signed = kit
    image = container(app("must not run"))
    good = signed(image, leaf=7)
    trailer = len(image) + (-len(image) % 4)

    def flip(at: int, bit: int = 1) -> bytes:
        bad = bytearray(good)
        bad[at] ^= bit
        return bytes(bad)

    other_seed = b"\x55" * 32
    moved_entry = bytearray(good)
    struct.pack_into("<I", moved_entry, 8, TCM + 4)                        # header is signed as well
    sig = trailer + 8
    forged = {
        "unsigned": image + b"\0" * (len(good) - len(image)),
        "trailer magic": flip(trailer),
        "raised version": flip(trailer + 4, 0x40),
        "old version": signed(image, leaf=8, svn=4),
        "leaf number": flip(sig + 3),
        "leaf number out of range": flip(sig + 2, 0x04),
        "OTS type": flip(sig + 7),
        "randomizer": flip(sig + 8),
        "first chain": flip(sig + 40),
        "checksum chain": flip(sig + 40 + 32 * 66 + 31, 0x80),
        "LMS type": flip(sig + 40 + 32 * 67 + 3),
        "first path node": flip(sig + 44 + 32 * 67),
        "last path node": flip(len(good) - 1),
        "other key": signed(image, leaf=9, seed=other_seed),
        "header entry": bytes(moved_entry),
        "covers ROM workspace": signed(container(bytes(4), load=TCM + 0xF000), leaf=10),
    }
    with SecureBoard(tmp_path, rom) as b:
        assert "signed images only" in b.until("send MS32X image")
        for name, blob in list(forged.items())[half::2]:
            b.port.write(blob)
            out = b.until("ERR 01\n", "ERR 02\n", "ERR 03\n", "<must not run>")
            want = "ERR 01" if name == "covers ROM workspace" else "ERR 03"
            assert want in out and "OK" not in out, (name, out)
            time.sleep(0.05)
        b.port.write(good)                                                 # and the real one still works
        assert "OK " in b.until("<must not run>")


@pytest.mark.parametrize("secure, name, ok", [(True, "app.ms32x", False), (True, "app.signed.ms32x", True),
                                              (False, "app.signed.ms32x", True)])
def test_loader_on_both_kinds_of_board(kit, tmp_path: Path, secure: bool, name: str, ok: bool) -> None:
    _, rom, app, signed = kit
    image = container(app("hello"))
    (tmp_path / "app.ms32x").write_bytes(image)
    (tmp_path / "app.signed.ms32x").write_bytes(signed(image, leaf=11))
    with SecureBoard(tmp_path, rom if secure else ROOT / "build/fw/bootrom.word.hex") as b:
        b.until("send MS32X image")
        loader = subprocess.Popen([sys.executable, "-u", str(ROOT / "scripts/nucleus_load.py"),
                                   str(tmp_path / "uart"), str(tmp_path / name), "--no-console", "--timeout", "15"],
                                  stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
        assert loader.stdout is not None
        out = ""
        while loader.poll() is None:
            line = loader.stdout.readline()
            out += line
            if "press S1" in line:                         # secure boot locks the debug port, so the
                assert secure                              # loader needs a person at the reset button
                time.sleep(0.2)
                b.proc.send_signal(signal.SIGUSR1)
        out += loader.stdout.read()
        assert (loader.returncode == 0) == ok, out
        assert ok or "signed images only" in out
