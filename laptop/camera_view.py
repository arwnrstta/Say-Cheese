import sys
import threading
import time

W, H = 320, 240
SIZE = W * H
BAUD = 2_000_000
LEDS = ["config", "SCL/SDA", "PCLK", "VSYNC", "480 lines", "1280 bytes"]


class Decoder:
    """Frame = 0xFF, LED status, 76800 pixels (never 0xFF)."""

    def __init__(self):
        self.buf = bytearray()

    def feed(self, data):
        self.buf += data
        frames = []
        while True:
            start = self.buf.find(0xFF)
            if start < 0:
                self.buf.clear()
                break
            del self.buf[:start]
            again = self.buf.find(0xFF, 1, SIZE + 2)
            if again > 0:                 # bytes were lost: restart at the next marker
                del self.buf[:again]
                continue
            if len(self.buf) < SIZE + 2:
                break
            frames.append((self.buf[1], bytes(self.buf[2:SIZE + 2])))
            del self.buf[:SIZE + 2]
        return frames


def pgm(pixels):
    return b"P5 %d %d 255\n" % (W, H) + pixels


def find_port():
    from serial.tools import list_ports
    ports = list(list_ports.comports())
    ftdi = sorted(p.device for p in ports if p.vid == 0x0403)
    if ftdi:
        return ftdi[-1]                   # the serial channel is the second one
    sys.exit("Basys 3 not found. Ports seen: "
             + (", ".join(p.device for p in ports) or "none"))


def main():
    import serial
    import tkinter as tk

    port = sys.argv[1] if len(sys.argv) > 1 else find_port()
    try:
        ser = serial.Serial(port, BAUD, timeout=0.1)
    except serial.SerialException as e:
        sys.exit(f"Cannot open {port}: {e}")

    latest = {"frame": None, "n": 0, "bytes": 0, "error": None}

    def reader():
        dec = Decoder()
        try:
            while True:
                data = ser.read(max(1, ser.in_waiting))
                latest["bytes"] += len(data)
                for f in dec.feed(data):
                    latest["frame"] = f
                    latest["n"] += 1
        except Exception as e:            # cable pulled out
            latest["error"] = str(e)

    root = tk.Tk()
    root.title(f"PortraitBot camera - {port}")
    view = tk.Label(root, bg="black", width=80, height=30, fg="white",
                    text="Waiting for a picture...")
    view.pack()
    info = tk.Label(root, font=("Consolas", 11), justify="left")
    info.pack(anchor="w")
    shown = {"n": 0}

    def update():
        if latest["error"]:
            info.config(text="Connection lost: " + latest["error"])
        elif latest["n"] != shown["n"]:
            shown["n"] = latest["n"]
            status, pixels = latest["frame"]
            img = tk.PhotoImage(data=pgm(pixels), format="PPM").zoom(2)
            view.config(image=img, text="", width=W * 2, height=H * 2)
            view.image = img
            flags = "  ".join(f"led{i} {name}: {'ON' if status >> i & 1 else 'off'}"
                              + ("\n" if i == 2 else "") for i, name in enumerate(LEDS))
            info.config(text=f"picture {latest['n']}   darkest {min(pixels)}, "
                             f"brightest {max(pixels)}\n{flags}")
        elif latest["n"] == 0:
            info.config(text=f"{port}: {latest['bytes']} bytes received")
        root.after(50, update)

    def save(_=None):
        if latest["frame"]:
            name = time.strftime("photo_%H%M%S.pgm")
            with open(name, "wb") as f:
                f.write(pgm(latest["frame"][1]))
            print("saved", name)

    root.bind("s", save)
    root.bind("q", lambda _: root.destroy())
    threading.Thread(target=reader, daemon=True).start()
    update()
    root.mainloop()


if __name__ == "__main__":
    main()
