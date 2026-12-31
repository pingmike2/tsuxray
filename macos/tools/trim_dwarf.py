#!/usr/bin/env python3
"""Remove the __DWARF LC_SEGMENT_64 (and its sections) from a 64-bit Mach-O,
shifting __LINKEDIT down and fixing all __LINKEDIT offsets. Used to strip
compressed Go DWARF (__zdebug_*) that macOS strip(1) leaves behind."""
import struct, sys

LC_SEGMENT_64 = 0x19
LC_SYMTAB = 0x2
LC_DYSYMTAB = 0xb
LC_DYLD_INFO = 0x22
LC_DYLD_INFO_ONLY = 0x80000022
LC_FUNCTION_STARTS = 0x26
LC_DATA_IN_CODE = 0x29
LC_CODE_SIGNATURE = 0x1d
LC_DYLD_EXPORTS_TRIE = 0x80000033
LC_DYLD_CHAINED_FIXUPS = 0x80000034

def main(src, dst):
    data = bytearray(open(src, 'rb').read())
    magic, cpu, sub, ft, ncmds, sizeofcmds, flags, res = struct.unpack_from('<IIIIIIII', data, 0)
    assert magic == 0xfeedfacf, 'not a 64-bit little-endian Mach-O'
    cmds = []
    off = 32
    for _ in range(ncmds):
        cmd, sz = struct.unpack_from('<II', data, off)
        cmds.append((cmd, off, sz))
        off += sz
    assert off == 32 + sizeofcmds
    dwarf = None
    linkedit = None
    for cmd, co, sz in cmds:
        if cmd == LC_SEGMENT_64:
            seg = bytes(data[co+8:co+24]).split(b'\0', 1)[0].decode()
            if seg == '__DWARF':
                dwarf = (co, sz)
            elif seg == '__LINKEDIT':
                linkedit = co
    assert dwarf and linkedit is not None, 'no __DWARF/__LINKEDIT segment'
    dco, dsz = dwarf
    # __DWARF segment values
    vm, vs, d_fileoff, d_filesize = struct.unpack_from('<QQQQ', data, dco+24)
    l_fileoff, l_filesize = struct.unpack_from('<QQ', data, linkedit+40)
    assert d_fileoff + d_filesize <= l_fileoff
    assert all(b == 0 for b in data[d_fileoff + d_filesize:l_fileoff]), 'non-zero gap after __DWARF'
    shift = l_fileoff - d_fileoff
    # 1) remove the LC_SEGMENT_64(__DWARF) load command, compacting the load-command table
    lc_start = 32
    lc_end = 32 + sizeofcmds
    data[dco:lc_end-dsz] = data[dco+dsz:lc_end]
    data[lc_end-dsz:lc_end] = b'\0' * dsz
    sizeofcmds -= dsz
    ncmds -= 1
    # 2) remove the __DWARF file range [d_fileoff, l_fileoff)
    del data[d_fileoff:l_fileoff]
    # 3) fix header ncmds/sizeofcmds
    struct.pack_into('<I', data, 16, ncmds)
    struct.pack_into('<I', data, 20, sizeofcmds)
    # 4) re-walk load commands and adjust every file offset in/after __LINKEDIT
    def adj_off(co, rel):
        v = struct.unpack_from('<I', data, co+rel)[0]
        if v >= l_fileoff:
            struct.pack_into('<I', data, co+rel, v - shift)
    off = 32
    for _ in range(ncmds):
        cmd, sz = struct.unpack_from('<II', data, off)
        if cmd == LC_SEGMENT_64:
            seg = bytes(data[off+8:off+24]).split(b'\0', 1)[0].decode()
            if seg == '__LINKEDIT':
                fo = struct.unpack_from('<Q', data, off+40)[0]
                assert fo == l_fileoff
                struct.pack_into('<Q', data, off+40, l_fileoff - shift)
        elif cmd == LC_SYMTAB:
            adj_off(off, 8); adj_off(off, 16)
        elif cmd == LC_DYSYMTAB:
            for rel in (32, 40, 48, 56, 64, 72):
                adj_off(off, rel)
        elif cmd in (LC_DYLD_INFO, LC_DYLD_INFO_ONLY):
            for rel in (8, 16, 24, 32, 40):
                adj_off(off, rel)
        elif cmd in (LC_FUNCTION_STARTS, LC_DATA_IN_CODE, LC_CODE_SIGNATURE,
                     LC_DYLD_EXPORTS_TRIE, LC_DYLD_CHAINED_FIXUPS):
            adj_off(off, 8)
        off += sz
    assert off == 32 + sizeofcmds
    open(dst, 'wb').write(data)
    print(f'removed __DWARF: fileoff={d_fileoff} size={d_filesize} shift={shift} new_size={len(data)}')

if __name__ == '__main__':
    main(sys.argv[1], sys.argv[2])
