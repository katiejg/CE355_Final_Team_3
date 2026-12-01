#!/usr/bin/env python3
"""compare.py -- compare the VHDL simulation results with the C model.

The testbenches only WRITE their results (sim/out/); this script, run
later on a machine that has the C model's dumps, does all the checking.

    cd software/hw_model && make dump     # C results -> vhdl/render3d/tb_data/<shape>/
    python3 sim/compare.py                # every shape folder in sim/out/
    python3 sim/compare.py square star    # only these shapes

Text files (same format as the C dumps, see software/hw_model/dump.h):
    grid.hex, normals.hex             from tb_shape_builder
    verts_fNN, tris_fNN, groups_fNN   from tb_frame_setup (FRAME = NN)
Images:
    render3d_fNN.ppm                  from tb_render3d; the expected picture
                                      is obj_fNN.hex + the test camera pattern
    system_fNN.ppm                    from tb_image_processor (whole system):
                                      the same, plus the overlay -- cursor
                                      crosshair on the last point, point dots
For each image it also writes out/expected_fNN.ppm and out/diff_fNN.ppm
(VHDL frame dimmed; red = wrong where the object should be, yellow =
object drawn where the camera should be).

Prints OK or the first mismatches for each file; exit code 1 if any differ.
No third-party packages needed.
"""
import glob
import os
import re
import sys

W, H = 640, 480
GRID = 32
HERE = os.path.dirname(os.path.abspath(__file__))
OUT_ROOT = os.path.join(HERE, "out")
DATA_ROOT = os.path.join(HERE, "..", "vhdl", "render3d", "tb_data")
OUT = DATA = ""                             # this shape's folders (set in main)
SHOW = 10                                   # mismatches listed per file


# ---------------------------------------------------------------- text files

def label(name, k):
    """What line k (0-based) of a result file holds, for messages."""
    if name == "grid":
        if k == 0:
            return "params x0 y0 shift cx cy"
        a = k - 1
        return f"grid j={a // GRID} i={a % GRID}"
    if name == "normals":
        return f"normal j={k >> 6} i={(k >> 1) & 31} half={k & 1}"
    if name.startswith("verts"):
        return f"vertex layer={k >> 10} j={(k >> 5) & 31} i={k & 31}"
    if name.startswith("tris"):
        return "triangle count" if k == 0 else f"triangle {k - 1}"
    if name.startswith("groups"):
        return f"group {k} (layer {k // 31}, cell row {k % 31})"
    return f"line {k + 1}"


def skip(name, k, exp, got):
    """Lines whose difference doesn't matter."""
    if name == "normals":
        # cells with i or j = 31 have no triangles; never written in VHDL
        return (k >> 6) > GRID - 2 or ((k >> 1) & 31) > GRID - 2
    if name.startswith("groups") and len(exp) == 4 and len(got) == 4:
        # 'first' is meaningless for an empty group: compare the other three
        return int(exp[3], 16) == 0 and same(exp[:2] + exp[3:], got[:2] + got[3:])
    return False


def same(exp, got):
    if len(exp) != len(got):
        return False
    for e, g in zip(exp, got):
        if re.fullmatch(r"[0-9A-Fa-f]+", g) is None:      # X, U, ... in VHDL output
            return False
        if int(e, 16) != int(g, 16):
            return False
    return True


def compare_text(name):
    got_path = os.path.join(OUT, name + ".hex")
    exp_path = os.path.join(DATA, name + ".hex")
    if not os.path.exists(exp_path):
        print(f"{name}: no C result {exp_path} (run make dump)")
        return False
    with open(exp_path) as f:
        exp = [l.split() for l in f if l.strip()]
    with open(got_path) as f:
        got = [l.split() for l in f if l.strip()]

    bad = []
    for k in range(max(len(exp), len(got))):
        e = exp[k] if k < len(exp) else ["(missing)"]
        g = got[k] if k < len(got) else ["(missing)"]
        if not same(e, g) and not skip(name, k, e, g):
            bad.append((k, e, g))

    if not bad:
        print(f"{name}: OK ({len(exp)} lines)")
        return True
    print(f"{name}: {len(bad)} of {max(len(exp), len(got))} lines differ")
    if len(exp) != len(got):
        print(f"  line count: C {len(exp)}, VHDL {len(got)}")
    for k, e, g in bad[:SHOW]:
        print(f"  {label(name, k)}:  C [{' '.join(e)}]  VHDL [{' '.join(g)}]")
    if len(bad) > SHOW:
        print(f"  ... {len(bad) - SHOW} more")
    return False


# -------------------------------------------------------------------- images

def unpack686(w):
    r6, g8, b6 = (w >> 14) & 0x3F, (w >> 6) & 0xFF, w & 0x3F
    return ((r6 << 2) | (r6 >> 4), g8, (b6 << 2) | (b6 >> 4))


def read_ppm(path):
    with open(path, "rb") as f:
        data = f.read()
    fields, pos = [], 0
    while len(fields) < 4:                  # P6, width, height, maxval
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
        print(f"  warning: {os.path.basename(path)} is short ({len(px) // 3} of {W * H} "
              "pixels) -- the simulation probably stopped mid-frame")
        px = px + bytes(W * H * 3 - len(px))
    return px


def write_ppm(path, px):
    with open(path, "wb") as f:
        f.write(b"P6\n%d %d\n255\n" % (W, H))
        f.write(bytes(px))


# Overlay drawn by the compositor (keep in step with compositor.vhd /
# render_pkg.vhd): priority cursor > point > object > camera.
CROSS_ARM, CROSS_HALF = 10, 1
CURSOR_RGB = (0xFF, 0xFF, 0xFF)
POINT_RGB = (0xFF, 0x30, 0x30)


def overlay_map():
    """pixel -> overlay colour, from this shape's points.hex: a 3x3 dot per
    point and the crosshair on the last one (where the cursor was left)."""
    with open(os.path.join(DATA, "points.hex")) as f:
        lines = f.read().split()
    n = int(lines[0], 16)
    pts = [(int(lines[1 + 2 * k], 16), int(lines[2 + 2 * k], 16)) for k in range(n)]
    ov = {}
    for px, py in pts:
        for y in range(py - 1, py + 2):
            for x in range(px - 1, px + 2):
                if 0 <= x < W and 0 <= y < H:
                    ov[y * W + x] = POINT_RGB
    cx, cy = pts[-1]
    for y in range(cy - CROSS_ARM, cy + CROSS_ARM + 1):
        for x in range(cx - CROSS_ARM, cx + CROSS_ARM + 1):
            if not (0 <= x < W and 0 <= y < H):
                continue
            if (abs(y - cy) <= CROSS_HALF) or (abs(x - cx) <= CROSS_HALF):
                ov[y * W + x] = CURSOR_RGB
    return ov


def compare_image(name):
    nn = name[-2:]                                       # render3d_fNN / system_fNN
    ov = overlay_map() if name.startswith("system_f") else {}
    tag = "system_" if ov else ""
    obj_path = os.path.join(DATA, f"obj_f{nn}.hex")
    if not os.path.exists(obj_path):
        print(f"{name}: no C result {obj_path} (run make dump)")
        return False
    got = read_ppm(os.path.join(OUT, name + ".ppm"))
    with open(obj_path) as f:
        obj = [l.split() for l in f]

    expected = bytearray(W * H * 3)
    diff = bytearray(W * H * 3)
    bad_obj = bad_cam = missing = 0
    x0, y0, x1, y1 = W, H, -1, -1
    examples = []
    for p in range(W * H):
        covered = obj[p][0] == "1"
        exp = unpack686(int(obj[p][1], 16)) if covered else unpack686(p)
        if p in ov:
            exp = ov[p]
        g = tuple(got[3 * p:3 * p + 3])
        expected[3 * p:3 * p + 3] = bytes(exp)
        if g == exp:
            diff[3 * p:3 * p + 3] = bytes(c // 3 for c in g)
            continue
        x, y = p % W, p // W
        x0, y0, x1, y1 = min(x0, x), min(y0, y), max(x1, x), max(y1, y)
        if covered:
            bad_obj += 1
            missing += g == unpack686(p)                 # camera shown instead
            diff[3 * p:3 * p + 3] = b"\xff\x00\x00"
        else:
            bad_cam += 1
            diff[3 * p:3 * p + 3] = b"\xff\xff\x00"
        if len(examples) < SHOW:
            examples.append(f"  ({x}, {y}) {'object' if covered else 'camera'}: "
                            f"C {exp}  VHDL {g}")

    write_ppm(os.path.join(OUT, f"expected_{tag}f{nn}.ppm"), expected)
    write_ppm(os.path.join(OUT, f"diff_{tag}f{nn}.ppm"), diff)
    bad = bad_obj + bad_cam
    n_obj = sum(1 for o in obj if o[0] == "1")
    if not bad:
        print(f"{name}: OK ({n_obj} object pixels)")
        return True
    print(f"{name}: {bad} of {W * H} pixels differ (C has {n_obj} object pixels)")
    print(f"  where the object should be: {bad_obj} wrong, {missing} of them show camera")
    print(f"  where the camera should be: {bad_cam} wrong (object or junk drawn there)")
    print(f"  mismatch box: x {x0}..{x1}, y {y0}..{y1}")
    print("\n".join(examples))
    print(f"  see diff_{tag}f{nn}.ppm (red/yellow = wrong) and expected_{tag}f{nn}.ppm")
    return False


# ---------------------------------------------------------------------- main

def log_notes():
    """Timing lines from this shape's logs."""
    notes = []
    for log in sorted(glob.glob(os.path.join(OUT, "*.log"))):
        with open(log, errors="replace") as f:
            for line in f:
                m = re.search(r"(shape built in .*|frame setup took .*|slowest line: .*"
                              r"|no line ran out .*|a line ran out .*|Fatal: .*"
                              r"|tb_cursor_control: .*|FAIL: .*)", line)
                if m:
                    notes.append(f"  {os.path.basename(log)[:-4]}: {m.group(1).strip()}")
    return notes


def compare_shape(shape):
    global OUT, DATA
    OUT = os.path.join(OUT_ROOT, shape)
    DATA = os.path.join(DATA_ROOT, shape)
    print(f"=== {shape}")
    names = sorted(os.path.splitext(os.path.basename(p))[0]
                   for p in glob.glob(os.path.join(OUT, "*.hex"))
                   + glob.glob(os.path.join(OUT, "render3d_f*.ppm"))
                   + glob.glob(os.path.join(OUT, "system_f*.ppm")))
    if not names:
        # self-checking testbenches (tb_cursor_control) only leave a log
        notes = log_notes()
        print("\n".join(notes) if notes else f"  no results in {OUT}")
        return any("PASS" in n for n in notes) and not any("FAIL" in n for n in notes)
    ok = True
    for name in names:
        print("  ", end="")
        if name.startswith(("render3d_f", "system_f")):
            ok &= compare_image(name)
        else:
            ok &= compare_text(name)
    print("\n".join(log_notes()))
    return ok


def main():
    shapes = sys.argv[1:] or sorted(d for d in os.listdir(OUT_ROOT)
                                    if os.path.isdir(os.path.join(OUT_ROOT, d)))
    if not shapes:
        print(f"no shape folders in {OUT_ROOT} -- run the testbenches first")
        return 1
    results = {s: compare_shape(s) for s in shapes}
    print("\n=== summary")
    for s, ok in results.items():
        print(f"  {s:9s} {'all match' if ok else 'DIFFERENCES (see above)'}")
    return 0 if all(results.values()) else 1


if __name__ == "__main__":
    sys.exit(main())
