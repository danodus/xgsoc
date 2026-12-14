Memory Map
==========

======================== ==============
Address Range            Description
======================== ==============
0x00000000 - 0x002000000 SDRAM (32 MiB)
0xE0000000 - 0xE000000FF Devices
0xE0010000 - 0xE00101FF   Palette (256 RGB565 entries)
0xF0000000 - 0xF00000FFF ROM (4 KiB)
======================== ==============

BASE_IO: 0xE0000000

==================  ===============
Device              Address
==================  ===============
CLOCK               BASE_IO + 0
LED                 BASE_IO + 4
UART                BASE_IO + 8
SD_CARD             BASE_IO + 16
PS2_KEYBOARD        BASE_IO + 24
GRAPHITE            BASE_IO + 32
CONFIG (1)          BASE_IO + 36
CONFIG (2)          BASE_IO + 40
CONFIG (3)          BASE_IO + 44
PS2_MOUSE           BASE_IO + 48
CONFIG (4)          BASE_IO + 56
PCM                 BASE_IO + 60
USB                 BASE_IO + 64
ZOOM                BASE_IO + 128
MTIMECMP            BASE_IO + 132
MTIMECMPH           BASE_IO + 136
MSIP                BASE_IO + 140
PIXFMT              BASE_IO + 144
PALETTE             0xE0010000
==================  ===============

``time`` and ``timeh`` are the 64-bit cycle counter. ``MTIP`` is pending while that counter is greater than or equal to the compare value in ``MTIMECMP`` / ``MTIMECMPH``. ``MSIP`` bit 0 is the machine software interrupt. The machine external interrupt is the USB interrupt when the USB host is built. The millisecond counter at ``CLOCK`` is not the interrupt time base.
