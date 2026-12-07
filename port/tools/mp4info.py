"""Print the video facts an export is checked against: size, rate, codec,
and duration, straight from the file's boxes (no ffprobe on this machine).

Usage: python mp4info.py <file.mp4>
"""

import json
import struct
import sys


def boxes(data, start, end):
    at = start
    while at + 8 <= end:
        size = struct.unpack(">I", data[at : at + 4])[0]
        kind = data[at + 4 : at + 8].decode("latin-1")
        if size == 1:
            size = struct.unpack(">Q", data[at + 8 : at + 16])[0]
            header = 16
        elif size == 0:
            size = end - at
            header = 8
        else:
            header = 8
        if size < header:
            return
        yield kind, at + header, at + size
        at += size


def find(data, path, start=0, end=None):
    end = len(data) if end is None else end
    for kind, body, stop in boxes(data, start, end):
        if kind == path[0]:
            if len(path) == 1:
                return body, stop
            return find(data, path[1:], body, stop)
    return None


def main(path):
    data = open(path, "rb").read()
    facts = {"bytes": len(data)}
    mvhd = find(data, ["moov", "mvhd"])
    if mvhd:
        version = data[mvhd[0]]
        if version == 1:
            timescale, duration = struct.unpack(">IQ", data[mvhd[0] + 20 : mvhd[0] + 32])
        else:
            timescale, duration = struct.unpack(">II", data[mvhd[0] + 12 : mvhd[0] + 20])
        facts["timescale"] = timescale
        facts["duration_ticks"] = duration
        facts["duration_s"] = round(duration / timescale, 3) if timescale else None
    trak = find(data, ["moov", "trak", "mdia", "minf", "stbl", "stsd"])
    if trak:
        body = trak[0]
        count = struct.unpack(">I", data[body + 4 : body + 8])[0]
        if count:
            sample = body + 8
            entry = data[sample + 4 : sample + 8].decode("latin-1")
            facts["codec"] = entry
            if entry in ("avc1", "hvc1", "hev1"):
                # VisualSampleEntry: 8-byte box header, then 6 reserved,
                # 2 data reference, 2 pre-defined, 2 reserved, 12 pre-defined,
                # and only then the 16-bit width and height.
                off = sample + 32
                width, height = struct.unpack(">HH", data[off : off + 4])
                facts["width"] = width
                facts["height"] = height
    print(json.dumps(facts, ensure_ascii=False, indent=2))


if __name__ == "__main__":
    main(sys.argv[1])
