Configuration
=============

System configuration.

Registers
---------

=============== =============
Register        Address
=============== =============
CONFIG          BASE_IO + 36
FB_ADDR         BASE_IO + 40
VSYNC           BASE_IO + 44
HW_CONFIG       BASE_IO + 56
ZOOM            BASE_IO + 128
PIXFMT          BASE_IO + 144
PALETTE         0xE0010000
=============== =============

CONFIG
^^^^^^

Read:

======= ============================
Field   Description
======= ============================
[15:0]  Vertical video resolution
[31:16] Horizontal video resolution
======= ============================

Write:

======= ============================
Field   Description
======= ============================
[0]     0=no action, 1=flush cache
======= ============================


FB_ADDR
^^^^^^^

Read:

======= ============================
Field   Description
======= ============================
[31:0]  Frame buffer address
======= ============================

Write:

======= ============================
Field   Description
======= ============================
[31:0]  Frame buffer address
======= ============================

VSYNC
^^^^^

Read:

======= ============================
Field   Description
======= ============================
[0]     VSYNC?
======= ============================

Write: -

HW_CONFIG
^^^^^^^^^

Read:

======= ========================================
Field   Description
======= ========================================
[0]     Is video available?
[1]     Is PS/2 keyboard available?
[2]     Is PS/2 mouse available?
[3]     Is USB host available?
[4]     Is Graphite available?
[5]     Is HDMI PCM audio available?
[7:6]   Number of USB host controllers available
[31]    Is simulation?
======= ========================================

Write: -

ZOOM
^^^^

Read / write. Takes effect on the next vertical blank. ``CONFIG`` then reports the active framebuffer size.

======= ============================
Field   Description
======= ============================
[1:0]   0 = native, 1 = half width and height, 2 = quarter width and height
======= ============================

HDMI timing does not change. Level 1 displays each source pixel as a 2×2 block. Level 2 displays each source pixel as a 4×4 block, so 1280×720 becomes a 320×180 framebuffer that still fills the screen.

PIXFMT
^^^^^^^

Read / write. Takes effect on the next vertical blank, together with ``ZOOM``. The read returns the requested value. Reset is RGB565, so existing framebuffers are unchanged until software selects another format. Graphite still writes RGB565.

======= ============================
Field   Description
======= ============================
[1:0]   0 = RGB565, 1 = 8 bpp, 2 = 4 bpp, 3 = 1 bpp
======= ============================

Indexed modes look each pixel up in ``PALETTE``. 8 bpp uses entries 0 to 255, 4 bpp uses 0 to 15, and 1 bpp uses entries 0 and 1. The same 256-entry table is used for every indexed mode.

Pixels are packed from low addresses. The low byte of a 16-bit word is the earlier pixel. In a 4 bpp byte the high nibble is the left pixel. In a 1 bpp byte, bit 7 is the left pixel.

Each line is read in 32-byte bursts. Software places the next line at the padded stride:

.. code-block:: text

   row_bytes = width * bpp / 8
   stride    = (row_bytes + 31) & ~31

``width`` is the framebuffer width after zoom. RGB565, 8 bpp, and 4 bpp lines of the standard VGA, 720p, and 1080p sizes are already multiples of 32. A 1 bpp VGA line is 80 bytes of pixels and a 96-byte stride; the extra bytes are fetched and not displayed.

PALETTE
^^^^^^^

512 bytes at ``0xE0010000``: 256 little-endian RGB565 halfwords. A ``uint16_t`` store writes one entry. A word store writes two consecutive entries. Byte stores update a single byte. Scanout reads the table as it is; fill it before selecting an indexed format. Reset does not clear it.