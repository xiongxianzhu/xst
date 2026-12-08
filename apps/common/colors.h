#pragma once
#include <stdint.h>
static const uint32_t xst_dark_ansi[16] = {0x20252B, 0xF48686, 0x95CCA0, 0xE5C489, 0x8DAFE8, 0xC6A2D8,
                                           0x83C8C0, 0xD9DCE0, 0x838C96, 0xFFA2A2, 0xB2E8BA, 0xFFE0A4,
                                           0xAEC9FF, 0xE2BEF4, 0xA4E4DD, 0xFFFFFF};
static const uint32_t xst_light_ansi[16] = {0x262A31, 0xAA3239, 0x286A40, 0x835E12, 0x315E99, 0x815394,
                                            0x226A70, 0xC4C8CA, 0x616A74, 0xB93F47, 0x39774B, 0x906917,
                                            0x496CA4, 0x9066A1, 0x35797F, 0xE3E5E7};
static inline uint32_t xst_rgb(uint32_t value, uint32_t fallback, const uint32_t *ansi) {
    if (value == UINT32_MAX)
        return fallback;
    if (value < 16)
        return ansi[value];
    if (value < 232) {
        static const unsigned levels[] = {0, 95, 135, 175, 215, 255};
        unsigned index = value - 16;
        return levels[index / 36] << 16 | levels[index / 6 % 6] << 8 | levels[index % 6];
    }
    if (value < 256)
        return (8 + 10 * (value - 232)) * 0x010101;
    return value & 0xffffff;
}
