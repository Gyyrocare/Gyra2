"""Independent checks for the synthetic JSON examples. Run with Python 3.10+."""
import functools
import json
import operator
import struct
import zlib
from pathlib import Path


def unescape(data):
    iterator = iter(data)
    return bytes(next(iterator) if byte == 0xA5 else byte for byte in iterator)


def check(path):
    obj = json.loads(path.read_text(encoding="utf-8"))
    stream = b"".join(bytes.fromhex(r["hex"]) for r in obj["frames"] if r["d"] == "<")
    assert obj["synthetic"]
    match obj["profile"]:
        case "veteran":
            assert len(stream) == 522
            for i in range(0, len(stream), 87):
                frame = stream[i:i + 87]
                assert zlib.crc32(frame[:83]) == int.from_bytes(frame[83:], "big")
                assert frame[46] in [1, 2, 3, 5, 6, 7]
                start = 59 if frame[46] % 4 == 3 else 53
                assert set(x[0] for x in struct.iter_unpack(">H", frame[start:71 if start == 59 else 83])) == {4000 + 5 * (frame[46] // 4)}
        case "inMotionV1":
            body = unescape(stream[2:-2])
            assert sum(body[:-1]) % 256 == body[-1]
            assert sum(struct.unpack_from("<ii", body, 28)) == 7624
            assert struct.unpack_from("<iI", body, 36) == (-100, 8000)
        case "inMotionV2":
            body = unescape(stream[2:])
            assert len(body) == body[1] + 3 and functools.reduce(operator.xor, body) == 0
            assert struct.unpack_from("<Hhh", body, 4) == (10000, -200, 1500)
            assert struct.unpack_from("b", body, 44)[0] + 80 == 20
        case "ninebotLegacy":
            assert sum(stream[2:-2]) + int.from_bytes(stream[-2:], "little") == 65535
        case "kingsong" if path.stem == "kingsong-settings":
            requests = {0x6D: 0x6E, 0x80: 0x4A, 0x5B: 0x5C, 0x51: 0x52, 0x96: 0x4D}
            pending, settings, packs = {}, {}, {}
            late = 0
            for event in obj["frames"]:
                b = bytes.fromhex(event["hex"])
                assert len(b) == 20 and b[:2] == bytes([170,85]) and b[-2:] == b"ZZ"
                code = b[16]
                if event["d"] == ">":
                    assert code in {*requests, 0x9B, 0x98}
                    if code in requests:
                        pending[requests[code]] = event["t"]
                elif code in pending:
                    if event["t"] - pending.pop(code) > 3000:
                        late += 1
                        continue
                    settings[code] = b[2:14] if code == 0x5C else b[2]
                elif code in (0xF1, 0xF2):
                    voltage, current, remaining, full, cycles, design = struct.unpack_from("<6h", b, 2)
                    packs[code] = (voltage / 100, current / 100, 100 * remaining / full, 100 * full / design, cycles)
            assert late == 1 and not pending
            assert settings == {0x6E: 1, 0x4A: 1, 0x52: 1, 0x4D: 3,
                                0x5C: bytes.fromhex("ff0000 00ff00 0000ff 123456")}
            assert packs == {241: (84, -1, 50, 80, 42), 242: (83.8, -0.95, 60, 80, 28)}
        case "kingsong":
            assert struct.unpack_from("<Hh", stream, 2) == (8400, -1250)
        case "gotway":
            assert len(stream) == 48 and stream[20:24] == stream[-4:] == bytes([90] * 4)
            assert struct.unpack_from(">Hh", stream, 2) == (6000, -500)
            assert struct.unpack_from(">h", stream, 26)[0] == -200
        case _:
            raise ValueError(path)
    print("OK", path.name)


def check_registers():
    # Independent byte vectors for the Swift test cases.
    for raw, expected in [(501001, "501.0.1"), (6123, "6.1.23"), (504012, "504.0.12")]:
        wire = (raw & 65535).to_bytes(2, "big") + bytes([raw >> 16])
        code = (wire[2] << 16) | int.from_bytes(wire[:2], "big")
        assert f"{code//1000}.{code//100%10}.{code%100}" == expected
    assert [v/10 for v in struct.unpack(">HH", bytes.fromhex("00f5012c"))] == [24.5, 30]
    print("OK controller versions and speed thresholds")
    read = bytes.fromhex("aa55" + "00"*13 + "f254145a5a")
    write = bytes.fromhex("aa55000032" + "00"*9 + "01f254145a5a")
    assert len(read) == len(write) == 20
    assert [(i, b) for i, b in enumerate(write) if b != read[i]] == [(4,50),(14,1)]
    assert [v/100 for v in struct.unpack("<HHH", bytes.fromhex("2823401f3421"))] == [90,80,85]
    assert [(raw - 64)*100/64 for raw in (64,96,128)] == [0,50,100]
    print("OK KingSong brightness, P6 PWM, V1 pedals")
    for raw in ("AA AA 14 02 20 20 16", "AA AA 14 03 60 26 46 17"):
        body = unescape(bytes.fromhex(raw)[2:])
        assert len(body) == body[1] + 3 and functools.reduce(operator.xor, body) == 0
    request = bytes.fromhex("55 AA 03 09 01 BC 06 30 FF")
    assert len(request) == request[2] + 6
    assert sum(request[2:-2]) + int.from_bytes(request[-2:], "little") == 65535
    assert struct.unpack("<Hh", bytes.fromhex("70 17 9C FF")) == (6000, -100)
    assert struct.unpack("<HH", bytes.fromhex("50 00 10 27")) == (80, 10000)
    for cmd, remote, checksum in [(0x0F550113, 0, 0x73), (0x0F550114, 1, 0x75)]:
        body = struct.pack("<I8sBBBB", cmd, bytes([255] * 8), 254, 5, 0, remote)
        assert sum(body) % 256 == checksum
        frame = bytes([170, 170]) + body + bytes([checksum, 85, 85])
        assert len(frame[:20]) == 20 and frame[20:] == bytes([85])
    for cmd, value, arg, checksum in [(0x0F55060A, 6500, 0, 254), (0x0F550116, 178, 15, 73),
                                      (0x0F55010D, 0, 0, 127), (0x0F55010D, 1, 0, 128)]:
        body = struct.pack("<IIIBBBB", cmd, value, arg, 8, 5, 0, 0)
        assert sum(body) % 256 == checksum
        packet = bytes([170, 170]) + body + bytes([checksum, 85, 85])
        first, final = packet[:19], packet[19:]
        assert len(first) == 19 and final == bytes([85, 85])
        assert struct.unpack_from("<II", first, 2) == (cmd, value)
        assert sum(first[2:-1]) % 256 == first[-1]
    import zlib
    for payload, expected in [
        ("4c6441701c0102" + "80"*16 + "37", 0xcab87266),
        ("4c6b41700d01808001", 0x57ed3bd5),
        ("4c6441700d01008001", 0x6ff832f9),
        ("4c644170140102" + "80"*8 + "32", 0xec9452c7),
        ("4c644170170102" + "80"*11 + "01", 0x1ff96e85),
    ]:
        raw = bytes.fromhex(payload)
        assert len(raw) + 4 == raw[4] and zlib.crc32(raw) == expected
    assert 20 ^ 3 ^ 96 ^ 80 ^ 1 == 0x26
    assert 20 ^ 3 ^ 96 ^ 45 ^ 1 == 0x5b
    print("OK P6 settings, Ninebot registers, V1 short writes")


def check_comparison():
    for label, bit in (("avant", 0), ("apres", 1)):
        path = Path(__file__).parent / "comparison" / f"V8-{label}.json"
        log = json.loads(path.read_text())
        assert log["synthetic"] and all(f["d"] == "<" for f in log["frames"])
        wire = b"".join(bytes.fromhex(f["hex"]) for f in log["frames"][2:])
        assert wire.startswith(bytes([170, 170])) and wire.endswith(bytes([85, 85]))
        packet = unescape(wire[2:-2])
        assert sum(packet[:-1]) % 256 == packet[-1]
        status = packet[16:-1]
        assert len(status) == 131 and status[107] == 8 and status[104] == 0
        assert status[80] == bit and status[130] == bit
        assert struct.unpack_from("<H", status, 125)[0] == 6000 + bit * 500
    print("OK V8 comparison before/after, input frames only")


if __name__ == "__main__":
    check_registers()
    check_comparison()
    paths = sorted(Path(__file__).parent.glob("*.json"))
    assert len(paths) == 7
    for fixture in paths:
        check(fixture)
