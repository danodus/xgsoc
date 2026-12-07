// program.c
// Copyright (c) 2023-2024 Daniel Cliche
// SPDX-License-Identifier: MIT

#define BASE_IO 0xE0000000
#define BASE_VIDEO 0x1000000

#define TIMER (BASE_IO + 0)
#define LED (BASE_IO + 4)
#define RES (BASE_IO + 36)
#define VSYNC (BASE_IO + 44)
#define PIXFMT (BASE_IO + 144)
#define PALETTE 0xE0010000

/* PIXFMT: 0 RGB565, 1 = 8 bpp, 2 = 4 bpp, 3 = 1 bpp. */

#define MEM_WRITE(_addr_, _value_) (*((volatile unsigned int *)(_addr_)) = _value_)
#define MEM_READ(_addr_) *((volatile unsigned int *)(_addr_))

void delay(unsigned int ms)
{
    unsigned int t = MEM_READ(TIMER) + ms;
    while (MEM_READ(TIMER) < t);
}

unsigned int val(int hres, int vres, int x, int y, unsigned int c)
{
    if (x == 0)
        return 0xf800f800;
    if (x == hres/2-1)
        return 0x07e007e0;
    if (y == 0)
        return 0x001f001f;
    if (y == vres-1)
        return 0xffffffff;
    return c;
}

static unsigned short rgb565(int r, int g, int b)
{
    return (unsigned short)(((r & 0xF8) << 8) | ((g & 0xFC) << 3) | (b >> 3));
}

static void wait_vblank(void)
{
    while (MEM_READ(VSYNC) & 1)
        ;
    while ((MEM_READ(VSYNC) & 1) == 0)
        ;
}

/* One indexed byte. x is the pixel where the byte starts. */
static int indexed_byte(int fmt, int x)
{
    if (fmt == 1)
        return x & 255;
    if (fmt == 2)
        return ((x & 15) << 4) | ((x + 1) & 15);
    {
        int v = 0;
        int i;
        for (i = 0; i < 8; i++) {
            if (((x + i) / 32) & 1)
                v |= 1 << (7 - i);
        }
        return v;
    }
}

static int palette_and_indexed(int hres, int vres)
{
    volatile unsigned short *pal = (volatile unsigned short *)PALETTE;
    int fmt;
    int error = 0;

    for (int i = 0; i < 256; i++)
        pal[i] = rgb565(i, 255 - i, i >> 1);
    for (int i = 0; i < 256; i += 2) {
        unsigned int w = MEM_READ(PALETTE + i * 2);
        unsigned int lo = rgb565(i, 255 - i, i >> 1);
        unsigned int hi = rgb565(i + 1, 255 - (i + 1), (i + 1) >> 1);
        if (w != (lo | (hi << 16)))
            error = 1;
    }

    for (fmt = 1; fmt <= 3; fmt++) {
        int bpp = (fmt == 1) ? 8 : (fmt == 2) ? 4 : 1;
        int row = hres * bpp / 8;
        int stride = (row + 31) & ~31;
        for (int y = 0; y < vres; y++) {
            for (int b = 0; b < row; b += 4) {
                unsigned int w = 0;
                for (int i = 0; i < 4 && b + i < row; i++) {
                    int x = (fmt == 1) ? (b + i) : (fmt == 2) ? (b + i) * 2 : (b + i) * 8;
                    w |= (unsigned int)(indexed_byte(fmt, x) & 0xFF) << (8 * i);
                }
                MEM_WRITE(BASE_VIDEO + y * stride + b, w);
            }
        }
        MEM_WRITE(PIXFMT, fmt);
        if ((MEM_READ(PIXFMT) & 3) != (unsigned int)fmt)
            error = 1;
        wait_vblank();
        wait_vblank();
    }

    MEM_WRITE(PIXFMT, 0);
    wait_vblank();
    return error;
}

void main(void)
{
    unsigned int res = MEM_READ(RES);
    int hres = res >> 16;
    int vres = res & 0xffff;

    unsigned int counter = 0;
    int error_detected = palette_and_indexed(hres, vres);
    for (;;) {

        for (int y = 0; y < vres; ++y) {
            for (int x = 0; x < hres/2; ++x) {
                unsigned int i = y * (hres * 2) + x * 4;
                MEM_WRITE(BASE_VIDEO + i, val(hres, vres, x, y, counter));
            }
        }

        for (int y = 0; y < vres; ++y) {
            for (int x = 0; x < hres/2; ++x) {
                unsigned int i = y * (hres * 2) + x * 4;
                unsigned int v = MEM_READ(BASE_VIDEO + i);
                if (v != val(hres, vres, x, y, counter))
                    error_detected = 1;
            }
        }

        MEM_WRITE(LED, error_detected ? 0xFF : 0x01);

        counter++;
    }
}
