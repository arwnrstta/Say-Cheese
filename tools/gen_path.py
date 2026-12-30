"""
Coordinate system (all in mm):
  origin = centre of the LEFT pulley, x to the right, y downwards.
  right pulley is at (D, 0).

MEASURE THESE ON YOUR BOARD and edit before running:
  D        distance between the two pulley centres
  ATTACH_X horizontal distance from pen centre to each belt hole on the CD
  ATTACH_Y vertical distance from pen centre UP to the belt holes
  HOME     where the pen sits when you press "start" (mark it on the board)
"""
import math

# ---------------- geometry (edit these) ----------------
D = 495.0            # mm between pulley centres (measured 27 Dec)
ATTACH_X = 50.0      # mm, pen centre -> where the belt leaves the CD, sideways (from a photo)
ATTACH_Y = 33.0      # mm, pen centre -> where the belt leaves the CD, upwards (from a photo)
COM_Y = 10.0         # mm, centre of mass below the pen (rough estimate)
HOME = (247.5, 233.0)  # mm: belt 28.1 cm on both sides (fitted to drawing test 2)

# ---------------- motion ----------------
STEPS_PER_MM = 200 / 40.0   # 200 full steps per rev, GT2 20-tooth = 40 mm per rev
SEG_MM = 2.0                # split every line into pieces this long

# ---------------- test pattern (pen-down polylines) ----------------
cx, cy = HOME
S = 60.0     # half side of the square (12 cm square)
R = 50.0     # circle radius (10 cm circle)
square = [(cx - S, cy - S), (cx + S, cy - S), (cx + S, cy + S),
          (cx - S, cy + S), (cx - S, cy - S)]
circle = [(cx + R * math.cos(2 * math.pi * k / 120),
           cy + R * math.sin(2 * math.pi * k / 120)) for k in range(121)]
diag1 = [(cx - S, cy - S), (cx + S, cy + S)]
diag2 = [(cx + S, cy - S), (cx - S, cy + S)]
STROKES = [square, circle, diag1, diag2]


def belt_lengths(x, y):
    """Belt length from each pulley centre to its attachment on the CD.
    The CD tilts as it moves sideways: it hangs so that the lines of the two
    belts cross exactly above (or below) its centre of mass."""
    def attach(t):
        c, s = math.cos(t), math.sin(t)
        rot = lambda u, v: (x + c * u - s * v, y + s * u + c * v)
        return rot(-ATTACH_X, -ATTACH_Y), rot(ATTACH_X, -ATTACH_Y), rot(0, COM_Y)

    def torque(t):
        (lx, ly), (rx, ry), (mx, _) = attach(t)
        ml, mr = ly / lx, ry / (rx - D)           # slopes of the two belts
        return (-mr * D) / (ml - mr) - mx         # crossing point minus c.o.m.

    lo, hi = -0.5, 0.5
    flo = torque(lo)
    assert flo * torque(hi) < 0, "no hanging position found"
    for _ in range(60):
        mid = (lo + hi) / 2
        if torque(mid) * flo > 0:
            lo = mid
        else:
            hi = mid
    (lx, ly), (rx, ry), _ = attach((lo + hi) / 2)
    return math.hypot(lx, ly), math.hypot(rx - D, ry)


L1_HOME, L2_HOME = belt_lengths(*HOME)


def to_steps(x, y):
    l1, l2 = belt_lengths(x, y)
    return (round((l1 - L1_HOME) * STEPS_PER_MM),
            round((l2 - L2_HOME) * STEPS_PER_MM))


def subdivide(p, q):
    n = max(1, math.ceil(math.dist(p, q) / SEG_MM))
    return [(p[0] + (q[0] - p[0]) * i / n, p[1] + (q[1] - p[1]) * i / n)
            for i in range(1, n + 1)]


def build():
    """List of (pen_down, x, y). The machine moves in a straight belt-space
    line between consecutive points; short pieces keep the drawn line straight."""
    pts = []
    cur = HOME
    for stroke in STROKES:
        # travel with pen up to the start of the stroke
        for q in subdivide(cur, stroke[0]):
            pts.append((0, *q))
        cur = stroke[0]
        # draw the stroke with pen down
        for q in stroke[1:]:
            for r in subdivide(cur, q):
                pts.append((1, *r))
            cur = q
    for q in subdivide(cur, HOME):   # back home, pen up
        pts.append((0, *q))
    return pts


def word(pen, s1, s2, end=0):
    """36-bit ROM word: bit34 END, bit32 PEN, [31:16] L1 steps, [15:0] L2 steps."""
    return (end << 34) | (pen << 32) | ((s1 & 0xFFFF) << 16) | (s2 & 0xFFFF)


if __name__ == "__main__":
    pts = build()
    words = [word(p, *to_steps(x, y)) for p, x, y in pts]
    words.append(word(0, 0, 0, end=1))
    assert len(words) <= 1024, "pattern too long for the 1024-word ROM"
    with open("path_rom.sv", "w") as f:
        f.write("// Belt positions for the test pattern. Made by gen_path.py, do not edit by hand.\n"
                "// NOTE FOR REPORT: AI-generated (Claude, Anthropic); must be cited.\n"
                f"// D={D} ATTACH=({ATTACH_X},{ATTACH_Y}) HOME={HOME} mm\n"
                "// bit34 = end, bit32 = pen down, [31:16] = left steps, [15:0] = right steps\n"
                "module path_rom (\n    input  logic        clk,\n    input  logic [9:0]  addr,\n"
                "    output logic [35:0] word\n);\n    (* rom_style = \"block\" *)\n"
                "    always_ff @(posedge clk) case (addr)\n")
        for i, w in enumerate(words):
            f.write(f"        10'd{i}: word <= 36'h{w:09X};\n")
        f.write("        default: word <= 36'h400000000;\n    endcase\nendmodule\n")
    s = [to_steps(x, y) for _, x, y in pts]
    print(f"{len(words)} ROM words written to path_rom.sv")
    print(f"L1 steps range {min(a for a, _ in s)} .. {max(a for a, _ in s)}")
    print(f"L2 steps range {min(b for _, b in s)} .. {max(b for _, b in s)}")
