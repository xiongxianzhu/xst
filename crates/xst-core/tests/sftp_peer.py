"""Minimal SFTP v3 test peer. Drop the pipe at a chosen byte offset."""
import struct
import sys
from pathlib import Path

reader, writer = sys.stdin.buffer, sys.stdout.buffer
cut = int(sys.argv[1])


def u32(n):
    return struct.pack(">I", n)


def string(value):
    return u32(len(value)) + value


def reply(kind, data):
    writer.write(string(bytes([kind]) + sequence + data))
    writer.flush()


def field():
    global body
    n = int.from_bytes(body[:4], "big")
    value, body = body[4:4+n], body[4+n:]
    return value


while header := reader.read(4):
    packet = reader.read(int.from_bytes(header, "big"))
    op, sequence, body = packet[0], packet[1:5], packet[5:]
    if op == 1:
        reply(2, b"")
        continue
    path = Path(field().decode())
    assert not path.is_absolute() and ".." not in path.parts
    if op == 7:
        if not path.exists():
            reply(101, u32(2) + string(b"missing"))
        else:
            st = path.stat()
            reply(105, struct.pack(">IQIII", 13, st.st_size, st.st_mode, 0, int(st.st_mtime)))
        continue
    if op == 3:
        flags = int.from_bytes(body[:4], "big")
        handle = path.open({42: "xb", 2: "r+b", 1: "rb"}[flags])
        reply(102, string(b"handle"))
        continue
    if op == 4:
        handle.close()
    elif op in (5, 6):
        offset, length = struct.unpack(">QI", body[:12])
        if offset >= cut:
            sys.exit(0)
        handle.seek(offset)
        if op == 6 or length > 4096:
            with open("offsets", "a") as log:
                print(op, offset, file=log)
        if op == 5:
            data = handle.read(length)
            if data:
                reply(103, string(data))
            else:
                reply(101, u32(1))
            continue
        handle.write(body[12:])
        handle.flush()
    elif op == 14:
        path.mkdir()
    elif op == 18:
        dest = Path(field().decode())
        assert dest in (Path("remote"), Path("docs/report.txt"))
        path.rename(dest)
    elif op == 13:
        path.unlink()
    elif op == 15:
        path.rmdir()
    else:
        assert op == 10
    reply(101, u32(0))
