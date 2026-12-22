#ifndef FM24_BC_H
#define FM24_BC_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

/* Byte reads keep unaligned block pointers valid on all hosts. */
static inline unsigned bc_read16(const uint8_t *p) {
    return (unsigned)p[0] | ((unsigned)p[1] << 8);
}

static inline void bc_rgb565(unsigned c, uint8_t *rgb) {
    unsigned r = c >> 11, g = (c >> 5) & 63u, b = c & 31u;
    rgb[0] = (uint8_t)((r << 3) | (r >> 2));
    rgb[1] = (uint8_t)((g << 2) | (g >> 4));
    rgb[2] = (uint8_t)((b << 3) | (b >> 2));
}

/* One 2D mip or region at a time. Pitches are bytes per compressed block row
   and bytes per output pixel row respectively. Source and target must be
   disjoint and cover their declared extents. No gamma or premultiplication. */
static inline bool bc_decode_pixels(unsigned format, const void *source, size_t srcRow,
                             void *target, size_t dstRow, size_t width, size_t height, size_t pixelBytes) {
    if (pixelBytes != 4u && (pixelBytes != 2u || (format & 1u))) return false;
    if (!source || !target || !width || !height || format < 130u || format > 135u)
        return false;
    const unsigned kind = 1u + (format - 130u) / 2u;
    const size_t bytes = kind == 1u ? 8u : 16u;
    const size_t nx = (width - 1u) / 4u + 1u, ny = (height - 1u) / 4u + 1u;
    const size_t maxspan = (size_t)PTRDIFF_MAX;
    if (nx > maxspan / bytes || width > maxspan / pixelBytes) return false;
    const size_t minSrc = nx * bytes, minDst = width * pixelBytes;
    if (!srcRow) srcRow = minSrc;
    if (srcRow < minSrc || dstRow < minDst ||
        srcRow > maxspan || dstRow > maxspan ||
        ny - 1u > (maxspan - minSrc) / srcRow ||
        height - 1u > (maxspan - minDst) / dstRow) return false;

    const uint8_t *in = (const uint8_t *)source;
    uint8_t *out = (uint8_t *)target;
    for (size_t by = 0; by < ny; ++by) {
        const size_t y0 = 4u * by;
        const size_t bh = height - y0 < 4u ? height - y0 : 4u;
        for (size_t bx = 0; bx < nx; ++bx) {
            const size_t x0 = 4u * bx;
            const size_t bw = width - x0 < 4u ? width - x0 : 4u;
            const uint8_t *p = in + by * srcRow + bx * bytes;
            const uint8_t *c = p + (bytes - 8u);
            const unsigned v0 = bc_read16(c), v1 = bc_read16(c + 2);
            uint8_t pal[4][3];
            bc_rgb565(v0, pal[0]);
            bc_rgb565(v1, pal[1]);
            const bool punch = kind == 1u && v0 <= v1;
            for (unsigned k = 0; k < 3u; ++k) {
                unsigned a = pal[0][k], b = pal[1][k];
                pal[2][k] = (uint8_t)(punch ? (a + b) / 2u : (2u*a + b) / 3u);
                pal[3][k] = (uint8_t)(punch ? 0u : (a + 2u*b) / 3u);
            }
            uint8_t alpha[8] = {0};
            uint64_t selectors = 0;
            if (kind == 3u) {
                alpha[0] = p[0]; alpha[1] = p[1];
                unsigned n = p[0] > p[1] ? 7u : 5u;
                for (unsigned i = 1; i < n; ++i)
                    alpha[i+1] = (uint8_t)(((n-i)*p[0] + i*p[1]) / n);
                if (n == 5u) { alpha[6] = 0; alpha[7] = 255; }
                for (unsigned i = 0; i < 6u; ++i)
                    selectors |= (uint64_t)p[2u+i] << (8u*i);
            }
            for (size_t y = 0; y < bh; ++y) {
                uint8_t *dst = out + (y0 + y) * dstRow + x0 * pixelBytes;
                for (size_t x = 0; x < bw; ++x) {
                    const unsigned idx = ((unsigned)c[4u+y] >> (2u*x)) & 3u;
                    const size_t i = y * 4u + x;
                    uint8_t a = punch && idx == 3u ? 0u : 255u;
                    if (kind == 2u)
                        a = (uint8_t)((((unsigned)p[i/2u] >> (4u*(i&1u))) & 15u)*17u);
                    else if (kind == 3u)
                        a = alpha[(selectors >> (3u*i)) & 7u];
                    const uint8_t *rgb = pal[idx];
                    if (pixelBytes == 4u) {
                        dst[4u*x] = rgb[0];
                        dst[4u*x+1u] = rgb[1];
                        dst[4u*x+2u] = rgb[2];
                        dst[4u*x+3u] = a;
                    } else {
                        // Metal packs these components starting at the low bit
                        // in A, B, G, R order. Write the resulting word little-endian.
                        unsigned v;
                        if (kind == 1u) { // A1BGR5, with BC1 punch-through alpha
                            v = (a >> 7) | ((rgb[2]*31u+127u)/255u << 1) |
                                ((rgb[1]*31u+127u)/255u << 6) |
                                ((rgb[0]*31u+127u)/255u << 11);
                        } else { // ABGR4
                            v = ((a+8u)/17u) | ((rgb[2]+8u)/17u << 4) |
                                ((rgb[1]+8u)/17u << 8) | ((rgb[0]+8u)/17u << 12);
                        }
                        dst[2u*x] = (uint8_t)v;
                        dst[2u*x+1u] = (uint8_t)(v >> 8);
                    }
                }
            }
        }
    }
    return true;
}

static inline bool bc_decode(unsigned format, const void *source, size_t srcRow,
                             void *target, size_t dstRow, size_t width, size_t height) {
    return bc_decode_pixels(format, source, srcRow, target, dstRow, width, height, 4u);
}
#endif
