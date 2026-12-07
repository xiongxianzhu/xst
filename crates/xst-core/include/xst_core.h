#pragma once
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
#ifdef __cplusplus
extern "C" {
#endif
typedef struct Grid Grid;
typedef struct {
    uint32_t fg, bg, flags;
} XStyle;
Grid *xst_new(uint32_t, uint32_t);
void xst_free(Grid *);
bool xst_feed(Grid *, const uint8_t *, size_t);
void xst_resize(Grid *, uint32_t, uint32_t);
uint32_t xst_scroll_position(const Grid *, uint32_t *offset);
bool xst_scroll(Grid *, int32_t lines);
bool xst_row_dirty(const Grid *, uint32_t);
bool xst_row(Grid *, uint32_t, bool, void *,
             void (*)(void *, uint32_t, const uint8_t *, size_t, uint8_t, XStyle));
uint32_t xst_cursor(const Grid *, uint32_t *, uint32_t *);
void xst_prompt_line(const Grid *, void *, void (*)(void *, const uint8_t *, size_t));
bool xst_word_range(const Grid *, uint32_t row, uint32_t col, uint32_t *start, uint32_t *end);
void xst_selection(const Grid *, uint32_t, uint32_t, void *, void (*)(void *, const uint8_t *, size_t));
void xst_reply(Grid *, void *, void (*)(void *, const uint8_t *, size_t));
void xst_cell(const Grid *, uint32_t, uint32_t, void *,
              void (*)(void *, uint32_t, const uint8_t *, size_t, uint8_t, XStyle));
#ifdef __cplusplus
}
#endif
