#!/usr/bin/env python3
"""Sign Nucleus boot images and provision the boot ROM (LMS signatures, RFC 8554).

    python3 scripts/nucleus_sign.py keygen boot.lmskey                 # new key pair: 1024 signatures
    python3 scripts/nucleus_sign.py rom boot.lmskey.pub bootrom.word.hex -o bootrom_secure.word.hex
    python3 scripts/nucleus_sign.py sign boot.lmskey app.ms32x --svn 1 # writes app.signed.ms32x
    python3 scripts/nucleus_sign.py verify boot.lmskey.pub app.signed.ms32x

Parameter set: LMS_SHA256_M32_H10 with LMOTS_SHA256_N32_W4. Only SHA-256 is involved, so the
boot ROM can check a signature in software and a quantum computer does not break the scheme.

THE KEY FILE HAS STATE. Each signature uses up one of the 1024 leaves, and signing twice with
the same leaf lets an attacker forge signatures. This tool records a leaf as used, on disk,
before it computes the signature. Never restore an old copy of the key file, and never sign
from two copies of it.
"""

from __future__ import annotations

import argparse
import hashlib
import json
import os
import secrets
import struct
import sys
import zlib
from pathlib import Path

LMS_H10, OTS_W4 = 6, 3                  # RFC 8554 type codes
H, N, P, DIGIT_MAX = 10, 32, 67, 15
LEAVES = 1 << H
D_PBLC, D_MESG, D_LEAF, D_INTR = b"\x80\x80", b"\x81\x81", b"\x82\x82", b"\x83\x83"
SIG_LEN = 4 + 4 + N + P * N + 4 + H * N
TRAILER_MAGIC = b"MSIG"
KEY_SLOT = 0x10                         # byte offset in the boot ROM, see boot_rom_stage0.s
ROM_WORDS = 4096


def u32(x: int) -> bytes:
    return x.to_bytes(4, "big")


def sha(*parts: bytes) -> bytes:
    return hashlib.sha256(b"".join(parts)).digest()


def digits(digest: bytes) -> list[int]:
    """The 64 hex digits of the message hash followed by the 3 digits of its checksum."""
    d = [v for b in digest for v in (b >> 4, b & 15)]
    checksum = sum(DIGIT_MAX - v for v in d) << 4
    return d + [checksum >> 12 & 15, checksum >> 8 & 15, checksum >> 4 & 15]


def chain(ident: bytes, q: int, i: int, value: bytes, start: int, end: int) -> bytes:
    prefix = ident + u32(q) + i.to_bytes(2, "big")
    for j in range(start, end):
        value = hashlib.sha256(prefix + bytes([j]) + value).digest()
    return value


def secret(ident: bytes, seed: bytes, q: int, i: int) -> bytes:       # RFC 8554 appendix A
    return sha(ident, u32(q), i.to_bytes(2, "big"), b"\xff", seed)


def ots_public(ident: bytes, seed: bytes, q: int) -> bytes:
    return sha(ident, u32(q), D_PBLC,
               *(chain(ident, q, i, secret(ident, seed, q, i), 0, DIGIT_MAX) for i in range(P)))


def tree(ident: bytes, seed: bytes) -> list[bytes]:
    """All nodes of the Merkle tree by node number (1 = root, 1024 + q = leaf q)."""
    nodes = [b""] * (2 * LEAVES)
    for q in range(LEAVES):
        nodes[LEAVES + q] = sha(ident, u32(LEAVES + q), D_LEAF, ots_public(ident, seed, q))
    for r in range(LEAVES - 1, 0, -1):
        nodes[r] = sha(ident, u32(r), D_INTR, nodes[2 * r], nodes[2 * r + 1])
    return nodes


def public_key(ident: bytes, root: bytes) -> bytes:
    return u32(LMS_H10) + u32(OTS_W4) + ident + root


def lms_sign(ident: bytes, seed: bytes, nodes: list[bytes], q: int, message: bytes, c: bytes) -> bytes:
    digest = sha(ident, u32(q), D_MESG, c, message)
    y = b"".join(chain(ident, q, i, secret(ident, seed, q, i), 0, a) for i, a in enumerate(digits(digest)))
    path, node = b"", LEAVES + q
    while node > 1:
        path += nodes[node ^ 1]
        node >>= 1
    return u32(q) + u32(OTS_W4) + c + y + u32(LMS_H10) + path


def lms_verify(pub: bytes, message: bytes, sig: bytes) -> bool:
    if len(pub) != 24 + N or len(sig) != SIG_LEN or pub[:8] != u32(LMS_H10) + u32(OTS_W4):
        return False
    ident, root = pub[8:24], pub[24:]
    q = int.from_bytes(sig[:4], "big")
    path = sig[-H * N:]
    if sig[4:8] != u32(OTS_W4) or sig[-H * N - 4:-H * N] != u32(LMS_H10) or q >= LEAVES:
        return False
    c, y = sig[8:40], sig[40:40 + P * N]
    digest = sha(ident, u32(q), D_MESG, c, message)
    z = [chain(ident, q, i, y[N * i:N * i + N], a, DIGIT_MAX) for i, a in enumerate(digits(digest))]
    node = LEAVES + q
    value = sha(ident, u32(node), D_LEAF, sha(ident, u32(q), D_PBLC, *z))
    for level in range(H):
        sibling = path[N * level:N * level + N]
        left, right = (sibling, value) if node & 1 else (value, sibling)
        node >>= 1
        value = sha(ident, u32(node), D_INTR, left, right)
    return value == root


# ---- Files ---------------------------------------------------------------------------------

def write_atomic(path: Path, text: str, mode: int) -> None:
    tmp = path.with_name(path.name + ".tmp")
    fd = os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, mode)
    with os.fdopen(fd, "w") as f:
        f.write(text)
        f.flush()
        os.fsync(f.fileno())
    os.replace(tmp, path)
    if hasattr(os, "O_DIRECTORY"):       # make the rename itself durable
        d = os.open(path.resolve().parent, os.O_RDONLY | os.O_DIRECTORY)
        os.fsync(d)
        os.close(d)


def take_leaf(path: Path) -> dict:
    """Reserve the next unused leaf and store that fact before anything is signed with it."""
    lock = path.with_name(path.name + ".lock")
    try:
        os.close(os.open(lock, os.O_CREAT | os.O_EXCL))
    except FileExistsError:
        raise SystemExit(f"{path} is in use (or a signing run was killed: then remove {lock})") from None
    try:
        key = json.loads(path.read_text())
        if key["next_leaf"] >= LEAVES:
            raise SystemExit(f"{path}: all {LEAVES} signatures are used up; make a new key and ROM")
        write_atomic(path, json.dumps(dict(key, next_leaf=key["next_leaf"] + 1), indent=1) + "\n", 0o600)
        return key
    finally:
        lock.unlink()


def split_image(blob: bytes) -> tuple[bytes, bytes]:
    """Return (MS32X container, what follows its padded payload)."""
    if len(blob) < 24 or blob[:4] != b"MS32":
        raise SystemExit("not an MS32X image (bad magic)")
    size, crc = struct.unpack_from("<II", blob, 16)
    if len(blob) < 24 + size or zlib.crc32(blob[24:24 + size]) != crc:
        raise SystemExit("MS32X image is corrupt: CRC-32 does not match its header")
    return blob[:24 + size], blob[24 + (size + 3 & ~3):]


def read_public(path: Path) -> bytes:
    pub = bytes.fromhex(path.read_text())
    if len(pub) != 24 + N or pub[:8] != u32(LMS_H10) + u32(OTS_W4):
        raise SystemExit(f"{path} is not an LMS_SHA256_M32_H10 / LMOTS_SHA256_N32_W4 public key")
    return pub


def sign_image(blob: bytes, key: dict, svn: int) -> bytes:
    image, trailer = split_image(blob)
    if trailer:
        raise SystemExit("this image is already signed")
    ident, seed = bytes.fromhex(key["id"]), bytes.fromhex(key["seed"])
    nodes = tree(ident, seed)
    if nodes[1].hex() != key["root"]:
        raise SystemExit("key file is damaged: seed and root do not match")
    version = struct.pack("<I", svn)
    sig = lms_sign(ident, seed, nodes, key["next_leaf"], version + image, secrets.token_bytes(N))
    if not lms_verify(public_key(ident, nodes[1]), version + image, sig):
        raise SystemExit("internal error: the new signature does not verify")
    return image + b"\0" * (-len(image) % 4) + TRAILER_MAGIC + version + sig


def check_image(blob: bytes, pub: bytes) -> int | None:
    """Security version of a correctly signed image, else None."""
    image, trailer = split_image(blob)
    if len(trailer) != 8 + SIG_LEN or trailer[:4] != TRAILER_MAGIC:
        return None
    return struct.unpack("<I", trailer[4:8])[0] if lms_verify(pub, trailer[4:8] + image, trailer[8:]) else None


def provision(rom_hex: str, pub: bytes, min_svn: int) -> str:
    """Fill the key slot of a $readmemh image (one 32-bit word per entry, optional @address)."""
    words: dict[int, int] = {}
    at = 0
    for token in rom_hex.split():
        if token.startswith("@"):
            at = int(token[1:], 16)
        else:
            words[at] = int(token, 16)
            at += 1
    slot = range(KEY_SLOT // 4, KEY_SLOT // 4 + 16)
    if not words or max(words) >= ROM_WORDS or any(w not in words for w in slot):
        raise SystemExit("this is not a Nucleus boot ROM image (32-bit words, $readmemh format)")
    if any(words[w] for w in slot):
        raise SystemExit("the key slot of this ROM is not empty: start from an unprovisioned ROM")
    content = b"LMSK" + struct.pack("<I", min_svn) + pub
    words.update(zip(slot, (w for (w,) in struct.iter_unpack("<I", content))))
    return "\n".join(f"{words.get(i, 0):08x}" for i in range(max(words) + 1)) + "\n"


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    sub = ap.add_subparsers(dest="cmd", required=True)
    p = sub.add_parser("keygen", help="create a key pair: KEY (secret, has state) and KEY.pub")
    p.add_argument("key", type=Path)
    p = sub.add_parser("sign", help="sign an MS32X image; uses up one signature of the key")
    p.add_argument("key", type=Path)
    p.add_argument("image", type=Path)
    p.add_argument("--svn", type=int, default=0, help="security version of this image (default 0)")
    p.add_argument("-o", "--output", type=Path, help="default: IMAGE.signed.ms32x")
    p = sub.add_parser("verify", help="check a signed image against a public key")
    p.add_argument("pub", type=Path)
    p.add_argument("image", type=Path)
    p = sub.add_parser("rom", help="write a boot ROM that accepts only images signed with this key")
    p.add_argument("pub", type=Path)
    p.add_argument("rom", type=Path, help="unprovisioned ROM, e.g. build/fw/bootrom.word.hex")
    p.add_argument("--min-svn", type=int, default=0, help="refuse images with a lower security version")
    p.add_argument("-o", "--output", type=Path, required=True)
    args = ap.parse_args()

    if args.cmd == "keygen":
        if args.key.exists():
            raise SystemExit(f"{args.key} exists; refusing to overwrite a signing key")
        ident, seed = secrets.token_bytes(16), secrets.token_bytes(32)
        root = tree(ident, seed)[1]
        write_atomic(args.key, json.dumps({"scheme": "LMS_SHA256_M32_H10/LMOTS_SHA256_N32_W4", "next_leaf": 0,
                                           "id": ident.hex(), "root": root.hex(), "seed": seed.hex()},
                                          indent=1) + "\n", 0o600)
        pub = Path(f"{args.key}.pub")
        pub.write_text(public_key(ident, root).hex() + "\n")
        print(f"secret key {args.key} (keep it private, never copy it), public key {pub}")
    elif args.cmd == "sign":
        if not 0 <= args.svn < 1 << 32:
            raise SystemExit("--svn must fit in 32 bits")
        blob = args.image.read_bytes()
        if split_image(blob)[1]:
            raise SystemExit(f"{args.image} is already signed")
        key = take_leaf(args.key)
        out = args.output or args.image.with_name(args.image.stem + ".signed.ms32x")
        out.write_bytes(sign_image(blob, key, args.svn))
        print(f"{out}: security version {args.svn}, signature {key['next_leaf'] + 1} of {LEAVES}")
    elif args.cmd == "verify":
        svn = check_image(args.image.read_bytes(), read_public(args.pub))
        if svn is None:
            print(f"{args.image}: NOT signed by this key", file=sys.stderr)
            return 1
        print(f"{args.image}: signature good, security version {svn}")
    else:
        if not 0 <= args.min_svn < 1 << 32:
            raise SystemExit("--min-svn must fit in 32 bits")
        args.output.write_text(provision(args.rom.read_text(), read_public(args.pub), args.min_svn))
        print(f"{args.output}: secure boot on, minimum security version {args.min_svn}")
    return 0


if __name__ == "__main__":
    try:
        raise SystemExit(main())
    except FileNotFoundError as e:
        raise SystemExit(f"error: {e.filename}: no such file") from None
