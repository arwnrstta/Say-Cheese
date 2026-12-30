"""Every 16 picture pixels one entry; the FPGA interpolates between four entries.
The right belt uses the same table with x mirrored. Uses the geometry in gen_path.py."""
import sys
sys.path.insert(0, "../draw_test")
import gen_path as g
MM = 0.8        # millimetres on paper per picture pixel -> up to 256 x 192 mm
UP = 20.0       # mm: the picture centre (160,120) is this far above HOME
def exact(x, y):          # belt steps for picture pixel (x, y)
    a, b = g.belt_lengths(g.HOME[0] + (x-160)*MM, g.HOME[1] - UP + (y-120)*MM)
    return (a-g.L1_HOME)*g.STEPS_PER_MM, (b-g.L2_HOME)*g.STEPS_PER_MM
def table():
    return {(j, i): round(8*exact(i*16, j*16)[0]) for j in range(17) for i in range(22)}
if __name__ == "__main__":
    t = table()
    print("range", min(t.values()), max(t.values()))
    assert max(map(abs, t.values())) < 8192
    with open("belt_lut.sv", "w") as f:
        f.write("// Belt position (1/8 step) for picture point (16*col, 16*row). Made by gen_lut.py.\n"
                "// NOTE FOR REPORT: AI-generated (Claude, Anthropic); must be cited.\n"
                f"// {MM} mm per pixel, picture centre {UP} mm above HOME, D={g.D} ATTACH=({g.ATTACH_X},{g.ATTACH_Y}) HOME={g.HOME}\n"
                "module belt_lut (\n    input  logic              clk,\n    input  logic [4:0]        row,\n"
                "    input  logic [4:0]        col,\n    output logic signed [13:0] v\n);\n"
                "    (* rom_style = \"block\" *)\n    always_ff @(posedge clk) case ({row, col})\n")
        for (j, i), v in sorted(t.items()):
            f.write(f"        {{5'd{j}, 5'd{i}}}: v <= {'-' if v<0 else ''}14'sd{abs(v)};\n")
        f.write("        default: v <= 14'sd0;\n    endcase\nendmodule\n")
