#!/usr/bin/env python3
"""Drop one library's symbol-version requirement from an ELF (x86-64, in place).

    elf-drop-verneed.py <soname> <elf>...

Why: binaries built on EL link Red Hat's libpq, whose symbols carry the RH-only
version RHPG_9.6. Debian's libpq5 defines no symbol versions, so glibc prints
"libpq.so.5: no version information available" on every start. patchelf
--clear-symbol-version (run first, by mkpkg.sh) makes each symbol reference
unversioned, but leaves the Verneed record (libpq.so.5 -> RHPG_9.6) in
.gnu.version_r, and that record alone is what glibc checks and warns about.
This removes it: the remaining records are re-packed from the section start
(DT_VERNEED's address does not move), and sh_info / DT_VERNEEDNUM drop by one.

Refuses (exit 1) when a symbol still uses one of the dropped version indices:
clear those with patchelf first. A file with no record for <soname> is left
untouched. Standard library only (runs in the EL9 builder).
"""
import struct
import sys

SHT_DYNAMIC, SHT_GNU_VERNEED, SHT_GNU_VERSYM = 6, 0x6FFFFFFE, 0x6FFFFFFF
DT_NULL, DT_VERNEEDNUM = 0, 0x6FFFFFFF


def die(msg):
    sys.exit(f"elf-drop-verneed: {msg}")


def sections(b):
    if b[:4] != b"\x7fELF" or b[4] != 2 or b[5] != 1:
        die("not a 64-bit little-endian ELF")
    shoff, = struct.unpack_from("<Q", b, 0x28)
    shentsize, shnum, shstrndx = struct.unpack_from("<HHH", b, 0x3A)
    out = []
    for i in range(shnum):
        # name, type, flags, addr, offset, size, link, info, align, entsize
        out.append(list(struct.unpack_from("<IIQQQQIIQQ", b, shoff + i * shentsize)) + [shoff + i * shentsize])
    return out


def drop(path, soname):
    with open(path, "rb") as f:
        b = bytearray(f.read())
    secs = sections(b)
    by_type = {s[1]: s for s in secs}
    vn, vs, dyn = by_type.get(SHT_GNU_VERNEED), by_type.get(SHT_GNU_VERSYM), by_type.get(SHT_DYNAMIC)
    if vn is None:
        return False
    strtab = secs[vn[6]][4]  # sh_link -> .dynstr

    def cstr(off):
        return bytes(b[strtab + off:b.index(b"\0", strtab + off)]).decode()

    base, count = vn[4], vn[7]
    keep, dropped, off = [], set(), base
    for _ in range(count):
        ver, cnt, file_, aux, nxt = struct.unpack_from("<HHIII", b, off)
        auxes, a = [], off + aux
        for _ in range(cnt):
            hsh, flags, other, name, anext = struct.unpack_from("<IHHII", b, a)
            auxes.append((hsh, flags, other, name))
            a += anext
        if cstr(file_) == soname:
            dropped.update(x[2] for x in auxes)
        else:
            keep.append((ver, file_, auxes))
        if nxt == 0:
            break
        off += nxt
    if not dropped:
        return False
    if not keep:
        # glibc walks DT_VERNEED without looking at DT_VERNEEDNUM: an empty
        # section would need the tag removed, which never happens here (libc)
        die(f"{path}: {soname} is the only version need; refusing to empty .gnu.version_r")

    if vs is not None:
        n = vs[5] // 2
        used = {struct.unpack_from("<H", b, vs[4] + 2 * i)[0] & 0x7FFF for i in range(n)}
        if used & dropped:
            die(f"{path}: symbols still use the {soname} version(s); clear them with patchelf first")

    old_size = vn[5]
    out = bytearray()
    for i, (ver, file_, auxes) in enumerate(keep):
        size = 16 + 16 * len(auxes)
        out += struct.pack("<HHIII", ver, len(auxes), file_, 16, 0 if i == len(keep) - 1 else size)
        for j, (hsh, flags, other, name) in enumerate(auxes):
            out += struct.pack("<IHHII", hsh, flags, other, name, 0 if j == len(auxes) - 1 else 16)
    b[base:base + old_size] = out + bytes(old_size - len(out))
    struct.pack_into("<I", b, vn[10] + 0x2C, len(keep))  # sh_info

    if dyn is not None:
        for i in range(dyn[5] // 16):
            tag, val = struct.unpack_from("<qQ", b, dyn[4] + 16 * i)
            if tag == DT_NULL:
                break
            if tag == DT_VERNEEDNUM:
                struct.pack_into("<qQ", b, dyn[4] + 16 * i, tag, len(keep))
    with open(path, "r+b") as f:
        f.write(b)
    return True


def main():
    if len(sys.argv) < 3:
        die("usage: elf-drop-verneed.py <soname> <elf>...")
    soname = sys.argv[1]
    for path in sys.argv[2:]:
        if drop(path, soname):
            print(f"    dropped the {soname} version need from {path}")


if __name__ == "__main__":
    main()
