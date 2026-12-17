# XGSoC 

FPGA based system on chip.

The documentation is available here: https://danodus.github.io/xgsoc/

# Features

- RISC-V (RV32IMFC) with machine-mode timer, software, and external interrupts
- UART (1000000-N-8-1)
- SDRAM (32MiB shared between CPU and video)
- Set associative cache (4-way with LRU replacement policy)
- VGA (60 Hz), 720p (60 Hz) or 1080p (30 Hz) HDMI video output with an RGB565 framebuffer, or 8-bit, 4-bit, and 1-bit palette modes. The ZOOM register can show that framebuffer at full size, half size, or quarter size in any video mode
- Graphite 2D/3D graphics accelerator (textured triangles)
- PS/2 Keyboard
- PS/2 Mouse
- USB host for keyboard and mouse
- SD Card with hardware SPI
- HDMI stereo PCM audio (48 kHz)

# Requirements

- OSS CAD Suite (https://github.com/YosysHQ/oss-cad-suite-build) (*)
- xPack RISC-V Embedded GCC (https://github.com/xpack-dev-tools/riscv-none-elf-gcc-xpack/releases) (*)
- Python3 with the following PIP3 packages installed: `pyserial`
- picocom
- SDL2 (for simulation only)

(*) Extract and add the `bin` directory to the path.

Note: Tested with `oss-cad-suite-darwin-arm64-20260901` and `xpack-riscv-none-elf-gcc-15.2.0-1-darwin-arm64`.

# Getting Started

## Clone and Update

### Clone

```bash
git clone --recurse-submodules https://github.com/danodus/xgsoc.git
cd xgsoc
```

If the repository has been cloned without the `--recurse-submodules` option, do the following:
```
git submodule update --init
```

### Update

```bash
git pull
git submodule update --recursive
```

## ULX3S

```bash
cd rtl/ulx3s
make clean;make CONF=<conf> VIDEO=<video mode> prog # for example, CONF=bvkm VIDEO=vga (see below)
cd ../../src/hello
make run SERIAL=<serial device>
picocom -b 1000000 <serial device>
```

For the PS/2 keyboard and/or PS/2 mouse, you need a Digilent PS/2 PMOD connected to the top-left.

## Icepi Zero

```bash
cd rtl/icepi-zero
make clean;make CONF=<conf> VIDEO=<video mode> prog # for example, CONF=bvkm VIDEO=vga (see below)
cd ../../src/hello
make run SERIAL=<serial device>
picocom -b 1000000 <serial device>
```

The PS/2 keyboard and PS/2 mouse must be connected to USB1 and USB2 respectively. 

## Configurations

| Identifier | Description           |
| ---------- | --------------------- |
| b          | Base (UART, SD Card)  |
| v          | Video                 |
| g          | Graphite              |
| k          | PS/2 Keyboard         |
| m          | PS/2 Mouse            |
| u          | USB host, one port. On IcePi Zero this is the keyboard connector and overrides `k`. `m` can stay on the mouse connector. On ULX3S, `u` and `U` are the same single port |
| U          | USB host, both IcePi Zero connectors. Overrides `k` and `m`. On ULX3S this is the same as `u` |
| a          | HDMI PCM audio        |

By default, the configuration is `bvgkma`.

The C extension is enabled by default (`RVC=1`, RV32IMFC). `RVC=0` builds an RV32IMF core: compressed encodings are illegal, and instruction addresses are word-aligned. The XGStation root Makefile passes `RVC=0`.

The CPU clock is 25 MHz by default (`SPEED=NORMAL`). `SPEED=FAST` runs it at 50 MHz. SDRAM stays at 100 MHz and the USB clock stays at 60 MHz.

The following video modes are available:
| Video Mode     | Description        |
| -------------- | ------------------ |
| vga            | 640x480 60Hz       |
| 720p           | 1280x720 60Hz      |
| 1080p          | 1920x1080 30Hz     |

By default, the video mode is `vga`.

Write the ZOOM register (`BASE_IO + 128`, `0xE0000080`) to scale the framebuffer in the current mode: `0` native, `1` half width and height, `2` quarter width and height. HDMI timing does not change. `CONFIG` reports the active size after the next vertical blank.

Write `PIXFMT` (`BASE_IO + 144`, `0xE0000090`) to select the scanout format. `0` is RGB565, the reset value. `1`, `2`, and `3` are 8-bit, 4-bit, and 1-bit palette modes. The new format is used after the next vertical blank. The 256-entry RGB565 palette is a memory region at `0xE0010000`.

## System Simulation

```bash
cd src/test_video
make
cd ../../rtl/sim
make run PROGRAM=../../src/test_video/program.hex
```

## Programs

To upload and run the program to the FPGA platform:

```bash
cd src/<program name>
make run SERIAL=<serial device>
picocom -b 1000000 <serial device>
```

The following programs are available:

| Name            | Description                                         | Min. Config.  |
| --------------- | --------------------------------------------------- | ------------- |
| test_mem        | Test memory                                         | `b`           |
| test_fs         | Test filesystem (SD card content erased)            | `b`           |
| bench_dhrystone | Benchmark Dhrystone                                 | `b`           |
| bench_coremark  | Benchmark Coremark                                  | `b`           |
| write_sd_image  | Write bootable SD card image (see section below)    | `b`           |
| hello           | Hello world example                                 | `b`           |
| test_irq        | Machine timer interrupt                             | `b`           |
| factorial       | Factorial example                                   | `b`           |
| sinus           | Sinus example                                       | `b`           |
| forth           | Forth language                                      | `b`           |
| lua             | Lua language                                        | `b`           |
| test_ps2_kbd    | Test PS/2 keyboard                                  | `bk`          |
| test_ps2_mouse  | Test PS/2 mouse                                     | `bm`          |
| test_usb        | Test USB host. On IcePi Zero, `u` is one host on the keyboard connector (`k` is dropped, `m` still fits) and `U` is both connectors (`k` and `m` are dropped). ULX3S has one host, so `u` and `U` are the same there | `bu`          |
| test_video      | Test video display                                  | `bv`          |
| test_graphite   | Test graphite subsystem                             | `bvg`         |
| test_audio      | Stereo PCM tone on HDMI (440 Hz / 880 Hz)           | `bva`         |

# Write Bootable Image

- Insert the SD card
- Open a serial terminal
- Start the image writer utility:
```bash
cd src/write_sd_image
make run SERIAL=<serial device>
```
- Send the data to write:
```
cd ../<program name>
make write SERIAL=<serial device>
```
Press a key when completed. The SD card image will automatically be read and executed unless a key is sent via UART during the first seconds of the boot process.

## Acknowledgements

- The SoC is based on the Oberon project for the ULX3S available here: https://github.com/emard/oberon
- The RISC-V processor is based on Icicle available here: https://github.com/grahamedgecombe/icicle/tree/v1
- The USB host is based on usb_host available here: https://gitlab.com/pnru/usb_host
