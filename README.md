# Say Cheese! A Portrait-Drawing FPGA Robot

Group 18 (Pen Pals), CS2104 Hardware Design and Lab, NTHU
Darren William, Arwen Rosetta Njoto

The robot takes a photo of a face and draws it on A4 paper with a marker. The marker hangs from two belts. It uses two Basys 3 boards, an OV7670 camera, two stepper motors and a servo.

## Folders

| Folder | Content |
|---|---|
| `board0_camera` | Camera board, top module `portrait_cam` |
| `board1_motor` | Motor board, top module `portrait_draw` |
| `laptop` | Python program: finds the face lines and sends them to the motor board |
| `tools` | `gen_lut.py` and `gen_path.py`, which make `belt_lut.sv` |
| `simulation` | Testbench of the motor board and its test data |
| `bitstream` | Ready-made bitstreams for both boards |

`laptop/belt_lut.sv` is a copy of the file in `board1_motor`. The program reads it to estimate the drawing time.

## Two modes

- **With laptop:** camera board, USB, laptop, USB, motor board. The motor board receives the strokes on pin B18.
- **Without laptop:** the camera board finds the edges itself and sends the strokes over one wire, JA1 to JB1, plus GND. In `motor_usb.xdc`, change the pin of `link_rx` from B18 to A14. This mode drew portraits with an earlier motor version and was not tested again with the final one.

## Build

Make one Vivado project for each board, part `xc7a35tcpg236-1`, 100 MHz. Add the `.sv` and `.xdc` files of its folder and set the top module. Both designs met timing (worst negative slack: camera +1.178 ns, motor +0.894 ns).

## Run

1. Program both boards and connect both USB cables.
2. With the motor power off, move the pen to HOME (both belts 28.1 cm). Switch the power on and press BTN C on the motor board.
3. Open `laptop/Studio.cmd` (Python 3.13). The first start installs the packages and needs internet.
4. Choose the camera port, start the live picture, and take the photo.
5. Choose the motor port and send the drawing. The robot starts by itself. BTN C stops it.

On the motor board, LED 3 means the drawing was received, LED 4 means a transfer error, and LED 1 means finished. SW7 is a dry run with the pen up, and SW8 is half speed. The program also works without boards, using the sample photo.

## Simulation

Run inside `simulation` with Icarus Verilog:

```bash
iverilog -g2012 -s tb -o t.vvp ../board1_motor/belt_lut.sv ../board1_motor/portrait_draw.sv tb.sv
vvp t.vvp
```

## Limits

HOME is set by hand and there is no position sensor. The face model can fail with bad light or a turned face.

## External resources

- Face and hair models, pretrained by Google: [Face Landmarker](https://storage.googleapis.com/mediapipe-models/face_landmarker/face_landmarker/float16/1/face_landmarker.task), [selfie multiclass segmentation](https://storage.googleapis.com/mediapipe-models/image_segmenter/selfie_multiclass_256x256/float32/1/selfie_multiclass_256x256.tflite) (saved here as `hair.tflite`)
- Python packages: MediaPipe, OpenCV, NumPy, pyserial
- Pin names: [Digilent Basys-3-Master.xdc](https://github.com/Digilent/digilent-xdc)
- Camera register values: OV7670 datasheet and the [Linux ov7670 driver](https://github.com/torvalds/linux/blob/master/drivers/media/i2c/ov7670.c)
- Edge detection method: J. Canny, "A Computational Approach to Edge Detection", 1986
- Sample photo `demo.pgm`: NASA astronaut photo from [scikit-image](https://scikit-image.org)
- Font: Nunito (SIL Open Font License)
