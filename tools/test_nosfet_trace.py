import io
import struct
import unittest
import zlib

from nosfet_trace import analyze

START = b"btsnoop\x00" + struct.pack(">II", 1, 1002)
WRITE = bytes.fromhex("4c 6b 41 70 10 01 80 80 80 80 80 fb d4 88 02 98")


def record(ms, packet, rx=1):
    return struct.pack(">IIIIQ", len(packet), len(packet), rx, 0, ms*1000) + packet


def acl(ms, value, rx=1, handle=12, split=False, link=1):
    pdu = struct.pack("<BH", 27 if rx else 82, handle) + value
    data = struct.pack("<HH", len(pdu), 4) + pdu
    def part(payload, flag):
        return record(ms, struct.pack("<BHH", 2, flag | link, len(payload)) + payload, rx)
    if split:
        return part(data[:10], 8192) + part(data[10:], 4096)
    return part(data, 8192)


def page(angle, code=504005, moving=False):
    data = bytearray(83)
    data[:6] = bytes([220,90,92,83,45,0])
    data[7] = int(moving)
    data[28:31] = struct.pack(">HB", code & 65535, code >> 16)
    data[67:69] = struct.pack(">h", angle)
    return data + struct.pack(">I", zlib.crc32(data))


class Trace(unittest.TestCase):
    def setUp(self):
        self.before = START + acl(0, page(0))
        self.begin = self.before + acl(50, WRITE, 0)

    def test_models(self):
        for code in (501001,502001,503001,504005):
            data = page(0, code)
            head = START + acl(0, data[:20]) + acl(10, data[20:], split=True)
            rows = analyze(io.BytesIO(head + acl(50, WRITE, 0) +
                           acl(60, page(-50, code)) + acl(90, page(-50, code))))
            self.assertEqual(len(rows), 1)
            self.assertEqual(rows[0]["firmware"], code)
            self.assertEqual(rows[0]["relu_deg"], -0.5)
            self.assertEqual(rows[0]["delai_ms"], 40)

    def test_firmware_variants(self):
        def modern(target):
            data = b"LdAp" + bytes([16, 1, 0, 128, 128, 128, 128, target])
            return data + struct.pack(">I", zlib.crc32(data))

        new = modern(251)
        for code in (3001,4001,5001,6006,6007,7001,7002,8001,9001,10001,504005):
            def inspect(packet):
                return analyze(io.BytesIO(START + acl(0, page(0, code)) + acl(10, packet, 0)
                    + acl(20, page(-50, code)) + acl(30, page(-50, code))))
            expected = code in (6007,7002,8001,9001,10001)
            self.assertEqual(inspect(new if expected else WRITE)[0]["relu_deg"], -0.5)
            self.assertEqual(inspect(WRITE if expected else new), [])
            self.assertEqual(bool(inspect(WRITE + new)), code not in (4001,504005))
            self.assertEqual(inspect(WRITE + modern(250)), [])
            self.assertEqual(inspect(WRITE + new[:-1] + bytes([new[-1] ^ 1])), [])

    def test_incomplete(self):
        for event in (acl(70, page(-50, moving=True)), acl(70, page(-50, 504006)),
                      acl(70, page(-50), handle=13), acl(70, page(-50), link=2),
                      acl(70, page(0)), acl(60, page(-50)), acl(12051, page(-50)),
                      acl(70, WRITE, 0), acl(70, page(-50)[:-1]+b"\0"),
                      record(70, bytes([4,5,4,0,1,0,19])) + acl(90, page(-50))):
            rows = analyze(io.BytesIO(self.begin + acl(60, page(-50)) + event))
            self.assertNotIn("relu_deg", rows[0])

    def test_unrelated(self):
        for tx in (acl(10, WRITE, 0, handle=24), acl(10, WRITE[:-1]+b"\0", 0),
                   acl(10, b"private", 0), acl(3001, WRITE, 0)):
            self.assertEqual(analyze(io.BytesIO(self.before + tx)), [])

    def test_incomplete_log(self):
        for data in (b"", self.before[:-1], self.before + b"a"):
            with self.assertRaises(ValueError):
                analyze(io.BytesIO(data))


if __name__ == "__main__":
    unittest.main()
