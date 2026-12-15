#pragma once
#include <stdint.h>
#include <stdbool.h>
#include <string.h>

// Premultiplied RGBA, top row first. Stable per-pixel noise keeps each fragment
// on the same trajectory across frames without retaining a particle array.
static inline void xst_dissolve(const uint32_t *source, uint32_t *out, int w, int h,
                                int pad, float progress, bool fragmentsOnly) {
    const int stride = w + pad * 2;
    const int height = h + pad;
    const float step = 0.58f / w;
    for (int y = 0; y < h; ++y) {
        // Start with the intact image, including the noisy leading edge.
        const float elapsed = progress * 1.052f - 0.052f - 0.08f * y / h;
        int solid = (int)((elapsed + 0.06f) / step);
        if (solid < 0) solid = 0;
        if (solid > w) solid = w;
        const uint32_t *row = source + y * w;
        uint32_t *dest = out + (y + pad) * stride + pad;
        if (!fragmentsOnly) memcpy(dest + solid, row + solid, (w - solid) * sizeof(uint32_t));
        int start = (int)((elapsed - 0.41f) / step);
        for (int x = start > 0 ? start : 0; x < solid; ++x) {
            uint32_t seed = (uint32_t)(y * w + x) + 1;
            seed = (seed ^ (seed >> 16)) * 0x7feb352du;
            seed = (seed ^ (seed >> 15)) * 0x846ca68bu;
            seed ^= seed >> 16;
            float age = elapsed - x * step + ((int)(seed & 255) - 128) * 0.0004f;
            if (age <= 0) {
                if (!fragmentsOnly) dest[x] = row[x];
                continue;
            }
            float t = age / (0.20f + ((seed >> 8) & 255) * 0.00056f);
            if (t >= 1 || (seed >> 28) > 5) continue;
            int dx = (int)((((seed >> 16) & 255) - 100.f) * (pad / 270.f) * t);
            int dy = (int)((0.28f + ((seed >> 24) & 15) * 0.046f) * pad * t);
            int i = (y + pad - dy) * stride + x + pad + dx;
            if ((unsigned)i >= (unsigned)(stride * height)) continue;
            unsigned a = (unsigned)(256.f * (1 - t * t));
            uint32_t c = row[x];
            out[i] = ((((c & 0xff00ffu) * a) >> 8) & 0xff00ffu)
                   | ((((c >> 8) & 0xff00ffu) * a) & 0xff00ff00u);
        }
    }
}
