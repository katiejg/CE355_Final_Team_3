#!/usr/bin/env python3
"""compare_frame.py -- compare a frame saved by tb_render3d with the C model.

    python3 compare_frame.py 0        # out/render3d_f00.ppm vs tb_data/obj_f00.hex
    python3 compare_frame.py 4

Builds the expected picture the same way tb_render3d checks it: the object
colour where obj_fNN.hex says covered, otherwise the test camera pattern
('0' & pixel address, as RGB686). Writes, next to the input:
    out/expected_fNN.ppm   what the C model says should be on screen
    out/diff_fNN.ppm       the VHDL frame dimmed, mismatches in red
                           (missing object = red, extra object = yellow)
and prints a summary. No third-party packages needed.
"""
import os
import sys

W, H = 640, 480
HERE = os.path.dirname(os.path.abspath(__file__))
DATA = os.path.join(HERE, "..", "vhdl", "render3d", "tb_data")
OUT = os.path.join(HERE, "out")


def unpack686(w):
    r6, g8, b6 = (w >> 14) & 0x3F, (w >> 6) & 0xFF, w & 0x3F
    return ((r6 << 2) | (r6 >> 4), g8, (b6 << 2) | (b6 >> 4))


def read_ppm(path):
    with open(path, "rb") as f:
        data = f.read()
    # header: P6, width, height, maxval, then one whitespace byte
    fields, pos = [], 0
    while len(fields) < 4:
        while data[pos:pos + 1].isspace():
            pos += 1
        start = pos
        while not data[pos:pos + 1].isspace():
            pos += 1
        fields.append(data[start:pos])
    pos += 1
    assert fields[0] == b"P6" and int(fields[1]) == W and int(fields[2]) == H, path
    px = data[pos:]
    if len(px) < W * H * 3:
        print(f"warning: {path} is short ({len(px) // 3} of {W * H} pixels) -- "
              "the simulation probably stopped mid-frame")
        px = px + bytes(W * H * 3 - len(px))
    return px


def write_ppm(path, px):
    with open(path, "wb") as f:
        f.write(b"P6\n%d %d\n255\n" % (W, H))
        f.write(bytes(px))


def main():
    frame = int(sys.argv[1]) if len(sys.argv) > 1 else 0
    got_path = os.path.join(OUT, f"render3d_f{frame:02d}.ppm")
    obj_path = os.path.join(DATA, f"obj_f{frame:02d}.hex")
    got = read_ppm(got_path)

    with open(obj_path) as f:
        obj = [line.split() for line in f]
    assert len(obj) == W * H, obj_path

    expected = bytearray(W * H * 3)
    diff = bytearray(W * H * 3)
    bad = bad_obj = bad_cam = 0
    missing = extra = 0
    x0, y0, x1, y1 = W, H, -1, -1
    examples = []

    for p in range(W * H):
        covered = obj[p][0] == "1"
        exp = unpack686(int(obj[p][1], 16)) if covered else unpack686(p)
        g = tuple(got[3 * p:3 * p + 3])
        expected[3 * p:3 * p + 3] = bytes(exp)
        if g == exp:
            diff[3 * p:3 * p + 3] = bytes(c // 3 for c in g)
            continue
        bad += 1
        x, y = p % W, p // W
        x0, y0, x1, y1 = min(x0, x), min(y0, y), max(x1, x), max(y1, y)
        # was the camera shown where the object should be, or vice versa?
        shows_cam = g == unpack686(p)
        if covered:
            bad_obj += 1
            missing += shows_cam
            diff[3 * p:3 * p + 3] = b"\xff\x00\x00"
        else:
            bad_cam += 1
            extra += 1
            diff[3 * p:3 * p + 3] = b"\xff\xff\x00"
        if len(examples) < 10:
            examples.append(f"  ({x}, {y}) {'object' if covered else 'camera'}: "
                            f"expected {exp}, got {g}")

    write_ppm(os.path.join(OUT, f"expected_f{frame:02d}.ppm"), expected)
    write_ppm(os.path.join(OUT, f"diff_f{frame:02d}.ppm"), diff)

    n_obj = sum(1 for o in obj if o[0] == "1")
    print(f"frame {frame}: {bad} of {W * H} pixels differ")
    print(f"  object pixels (C model): {n_obj}")
    print(f"  wrong where object should be: {bad_obj} "
          f"({missing} show camera instead = object missing)")
    print(f"  wrong where camera should be: {bad_cam} (object drawn where it shouldn't)")
    if bad:
        print(f"  mismatch box: x {x0}..{x1}, y {y0}..{y1}")
        print("  first mismatches:")
        print("\n".join(examples))
    print(f"wrote out/expected_f{frame:02d}.ppm and out/diff_f{frame:02d}.ppm")
    return 1 if bad else 0


if __name__ == "__main__":
    sys.exit(main())
