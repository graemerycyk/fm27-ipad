#include "BC.h"
#include <stdio.h>
#include <string.h>

#define CHECK(expr) do { \
    if (!(expr)) { \
        fprintf(stderr, "Line %d failed: %s\n", __LINE__, #expr); \
        return 1; \
    } \
} while (0)

int main(void) {
    /* Four solid BC1 blocks, with four bytes of padding per block row. */
    const uint8_t blocks[40] = {
        [1] = 0xf8, [8] = 0xe0, [9] = 0x07, [20] = 0x1f,
        [28] = 0xff, [29] = 0xff
    };
    const uint8_t colors[4][4] = {
        {255, 0, 0, 255}, {0, 255, 0, 255},
        {0, 0, 255, 255}, {255, 255, 255, 255}
    };
    uint8_t image[6][24];
    memset(image, 0xa5, sizeof image);
    CHECK(bc_decode(130, blocks, 20, image, 24, 5, 5));
    for (size_t y = 0; y < 5; ++y) {
        for (size_t x = 0; x < 5; ++x)
            CHECK(memcmp(image[y] + 4*x, colors[(y/4)*2 + x/4], 4) == 0);
        for (size_t i = 20; i < 24; ++i) CHECK(image[y][i] == 0xa5);
    }
    for (size_t i = 0; i < 24; ++i) CHECK(image[5][i] == 0xa5);

    uint8_t row[12];
    const uint8_t bc1[8] = {[4] = 3}; /* Transparent index, then opaque black. */
    CHECK(bc_decode(131, bc1, 0, row, 12, 2, 1));
    CHECK(row[3] == 0 && row[7] == 255);

    const uint8_t bc2[16] = {0xf5, [8] = 0x1f};
    CHECK(bc_decode(132, bc2, 0, row, 12, 2, 1));
    CHECK(row[2] == 255 && row[3] == 85 && row[7] == 255);

    /* BC3 alpha indices 2, 6, 7 select interpolation, zero and full opacity. */
    const uint8_t bc3[16] = {10, 110, 0xf2, 1, [9] = 0xf8};
    CHECK(bc_decode(135, bc3, 0, row, 12, 3, 1));
    CHECK(row[0] == 255 && row[3] == 30 && row[7] == 0 && row[11] == 255);

    CHECK(!bc_decode(129, blocks, 20, image, 24, 5, 5));
    CHECK(!bc_decode(130, NULL, 20, image, 24, 5, 5));
    CHECK(!bc_decode(130, blocks, 20, NULL, 24, 5, 5));
    CHECK(!bc_decode(130, blocks, 20, image, 24, 0, 5));
    CHECK(!bc_decode(130, blocks, 15, image, 24, 5, 5));
    CHECK(!bc_decode(130, blocks, 20, image, 19, 5, 5));
    CHECK(!bc_decode(130, blocks, 20, image, 24, SIZE_MAX, 5));
    /* Metal A1BGR5 and ABGR4 place alpha in the low bits and red in the high bits.
       Check against fixed values, independently of the decoder's bit math. */
    const uint8_t rgb1[24] = {[1]=0xf8, [8]=0xe0, [9]=0x07, [16]=0x1f};
    const uint8_t rgb3[48] = {[0]=255, [9]=0xf8, [16]=255, [24]=0xe0, [25]=0x07,
                              [32]=255, [40]=0x1f};
    uint8_t packed[24];
    CHECK(bc_decode_pixels(130, rgb1, 0, packed, 24, 12, 1, 2));
    CHECK(bc_read16(packed) == 0xf801);
    CHECK(bc_read16(packed+8) == 0x07c1);
    CHECK(bc_read16(packed+16) == 0x003f);
    CHECK(bc_decode_pixels(130, bc1, 0, packed, 4, 2, 1, 2));
    CHECK(bc_read16(packed) == 0 && bc_read16(packed+2) == 1);
    CHECK(bc_decode_pixels(132, bc2, 0, packed, 4, 2, 1, 2));
    CHECK(bc_read16(packed) == 0x00f5 && bc_read16(packed+2) == 0x00ff);
    CHECK(bc_decode_pixels(134, rgb3, 0, packed, 24, 12, 1, 2));
    CHECK(bc_read16(packed) == 0xf00f);
    CHECK(bc_read16(packed+8) == 0x0f0f);
    CHECK(bc_read16(packed+16) == 0x00ff);
    CHECK(!bc_decode_pixels(135, rgb3, 0, packed, 24, 12, 1, 2));
    CHECK(!bc_decode_pixels(130, rgb1, 0, packed, 23, 12, 1, 2));
    CHECK(!bc_decode_pixels(130, rgb1, 0, packed, 24, 12, 1, 0));

    /* Original compressed rows are padded. The last strip is three pixels tall. */
    uint8_t whole[67*36], split[67*36];
    for (unsigned fmt=130; fmt<=135; ++fmt) {
        for (size_t bpp=2; bpp<=4; bpp+=2) {
            if (bpp==2 && (fmt&1)) continue;
            const size_t stride=9*bpp;
            const size_t srcStride=(fmt<132 ? 24 : 48)+3;
            uint8_t padded[17*51];
            for (size_t i=0; i<sizeof(padded); ++i) padded[i]=(uint8_t)(i*11+23);
            CHECK(bc_decode_pixels(fmt,padded,srcStride,whole,stride,9,67,bpp));
            CHECK(bc_decode_pixels(fmt,padded,srcStride,split,stride,9,64,bpp));
            CHECK(bc_decode_pixels(fmt,padded+16*srcStride,srcStride,split+64*stride,stride,9,3,bpp));
            CHECK(memcmp(whole,split,67*stride)==0);
        }
    }
    puts("BC1, BC2 and BC3 textures, channel order and strip checks passed");
    return 0;
}
