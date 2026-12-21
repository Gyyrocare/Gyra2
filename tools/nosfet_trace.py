"""Local, read-only NOSFET and LeaperKim pedal-angle comparison for Android H4 btsnoop files.

No radio access. Only the model, firmware, angle values and relative times
leave this process. A match never authorizes or generates a controller write.
"""
import argparse
import json
import struct
import zlib
from collections import deque

MODELS = {3: "Sherman S", 4: "Patton", 5: "Lynx", 6: "Sherman L",
          7: "Patton S", 8: "Oryx", 9: "Lynx S", 10: "Sherman P",
          501: "Apex", 502: "Aero", 503: "Aeon", 504: "Xeno"}
SYNC = b"\xdc\x5a\x5c"


def records(stream):
    if stream.read(16) != b"btsnoop\x00" + struct.pack(">II", 1, 1002):
        raise ValueError("Format attendu : journal Android btsnoop H4 complet")
    previous = None
    while True:
        header = stream.read(24)
        if not header:
            return
        if len(header) != 24:
            raise ValueError("En-tête de paquet incomplet")
        original, size, flags, drops, stamp = struct.unpack(">IIIIQ", header)
        if not 1 <= size <= 65540 or size != original or drops:
            raise ValueError("Journal tronqué ou paquets perdus")
        if previous is not None and stamp < previous:
            raise ValueError("Horodatage non chronologique")
        previous = stamp
        packet = stream.read(size)
        if len(packet) != size:
            raise ValueError("Fin de journal incomplète")
        yield stamp, flags & 1, packet


def valid_crc(data):
    return len(data) >= 5 and zlib.crc32(data[:-4]) == int.from_bytes(data[-4:], "big")


class Wheel:
    def __init__(self):
        self.buffer = bytearray()
        self.previous = None
        self.pending = None
        self.report = None

    def stop(self):
        self.pending = self.previous = None
        self.buffer.clear()

    def write(self, at, payload):
        if self.pending:
            self.report["etat"] = "écriture supplémentaire avant confirmation"
            self.pending = None
        old, self.previous = self.previous, None
        if self.buffer or old is None:
            self.buffer.clear()
            return None
        stamp, code, angle = old
        if not 0 < at - stamp <= 3_000_000:
            return None
        series, revision = code // 1000, code % 100
        modern = (8 <= series <= 10 or (series == 7 and revision > 1)
                  or (series == 6 and revision > 6))

        def valid(packet, new):
            header = b"LdAp" if new else b"LkAp"
            fields = bytes([16, 1, 0 if new else 128, 128, 128, 128, 128])
            return len(packet) == 16 and packet.startswith(header + fields) and valid_crc(packet)

        if len(payload) == 32 and 3 <= series <= 10 and series != 4:
            if not (valid(payload[:16], False) and valid(payload[16:], True)
                    and payload[11] == payload[27]):
                return None
            variant = "LkAp+LdAp"
        elif valid(payload, modern):
            variant = "LdAp" if modern else "LkAp"
        else:
            return None
        target = int.from_bytes(payload[11:12], "big", signed=True)
        if abs(target) > 80 or angle == target * 10:
            return None
        self.report = dict(modele=MODELS[code // 1000], firmware=code,
                           avant_deg=angle / 100, demande_deg=target / 10,
                           variante=variant,
                           etat="deux relectures concordantes manquantes")
        self.pending = (at, code, angle, target * 10, None)
        return self.report

    def read(self, at, data):
        self.buffer.extend(data)
        while self.buffer:
            if not self.buffer.startswith(SYNC):
                if len(self.buffer) < 3 and SYNC.startswith(self.buffer):
                    return
                self.previous = self.pending = None
                start = self.buffer.find(SYNC)
                if start < 0:
                    self.buffer.clear()
                    return
                del self.buffer[:start]
            if len(self.buffer) < 4:
                return
            size = self.buffer[3] + 4
            if len(self.buffer) < size:
                return
            frame = bytes(self.buffer[:size])
            del self.buffer[:size]
            if size < 51 or not valid_crc(frame):
                self.stop()
                return
            code = (frame[30] << 16) | int.from_bytes(frame[28:30], "big")
            if (code // 1000 not in MODELS or code % 100 == 0
                    or frame[4:6] == b"\0\0" or frame[6:8] != b"\0\0"):
                self.stop()
                return
            if self.pending and self.pending[1] != code:
                self.stop()
                return
            if self.previous and self.previous[1] != code:
                self.previous = None
            if frame[46] not in (0, 4):
                continue
            angle = int.from_bytes(frame[67:69], "big", signed=True)
            if size < 73 or abs(angle) > 800:
                self.stop()
                return
            self.previous = (at, code, angle)
            if not self.pending:
                continue
            sent, _, old, target, first = self.pending
            if not 0 < at - sent <= 12_000_000:
                self.pending = None
            elif angle == target:
                if first is None:
                    self.pending = (sent, code, old, target, at)
                elif at > first:
                    self.report.update(etat="deux lectures concordantes",
                                       delai_ms=(at - sent) // 1000, relu_deg=angle / 100)
                    self.pending = None
            elif first is not None or angle != old:
                self.report["etat"] = "lecture contradictoire"
                self.pending = None


def analyze(stream):
    wheels = {}
    fragments = {}
    results = deque(maxlen=50)

    def reset(link):
        for table in (wheels, fragments):
            for key in list(table):
                if key[0] == link:
                    del table[key]

    for stamp, incoming, packet in records(stream):
        if packet[0] == 4:
            if len(packet) >= 6 and packet[1] == 5:
                reset(int.from_bytes(packet[4:6], "little") & 4095)
            elif len(packet) >= 7 and packet[1] == 62 and packet[3] in (1, 10, 41) and not packet[4]:
                reset(int.from_bytes(packet[5:7], "little") & 4095)
            continue
        if packet[0] != 2 or len(packet) < 5:
            continue
        flags, length = struct.unpack_from("<HH", packet, 1)
        link = flags & 4095
        key = (link, incoming)
        if length != len(packet) - 5:
            reset(link)
            continue
        if (flags >> 12) & 3 == 1:
            if key not in fragments:
                reset(link)
                continue
            data = fragments.pop(key) + packet[5:]
        else:
            if key in fragments:
                reset(link)
            data = packet[5:]
        if len(data) < 4:
            reset(link)
            continue
        size, cid = struct.unpack_from("<HH", data)
        if len(data) < size + 4:
            fragments[key] = data
            continue
        if len(data) != size + 4:
            reset(link)
            continue
        if cid != 4 or size < 4:
            continue
        opcode, handle = struct.unpack_from("<BH", data, 4)
        channel = (link, handle)
        payload = data[7:]
        if incoming and opcode in (27, 29):
            if channel not in wheels:
                if not payload.startswith(SYNC) or len(wheels) >= 64:
                    continue
                wheels[channel] = Wheel()
            wheels[channel].read(stamp, payload)
        elif not incoming and opcode in (18, 82) and channel in wheels:
            report = wheels[channel].write(stamp, payload)
            if report:
                results.append(report)
    return list(results)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("journal")
    args = parser.parse_args()
    try:
        with open(args.journal, "rb") as stream:
            rows = analyze(stream)
        print(json.dumps({"observations": rows}, indent=2, ensure_ascii=False))
    except (OSError, ValueError) as error:
        parser.exit(1, str(error) + "\n")
