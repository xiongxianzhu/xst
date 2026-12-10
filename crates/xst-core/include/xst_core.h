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
/* Longest completed OSC 133 command in seconds since the last call, or zero. */
double xst_take_command_duration(Grid *);
void xst_resize(Grid *, uint32_t, uint32_t);
uint32_t xst_scroll_position(const Grid *, uint32_t *offset);
/* Search from a viewport selection boundary and reveal the matched cells. */
bool xst_find(Grid *, const uint8_t *, size_t, uint32_t from, bool backward, uint32_t *start, uint32_t *end);
bool xst_scroll(Grid *, int32_t lines);
/* step -1/0/+1: previous/refresh/next. Empty query clears highlights. */
uint32_t xst_search(Grid *, const uint8_t *, size_t, int32_t step, uint32_t *current);
enum { XST_SEARCH_MATCH = 8, XST_SEARCH_CURRENT = 16 };
void xst_paint_extent(const Grid *, uint32_t *cols, uint32_t *rows);
/* Before visiting dirty rows, move count raster rows from source to destination.
   Pass reuse=false for a new backing, resize, selection, or font/palette change. */
typedef struct { uint32_t source, destination, count; } XScrollCopy;
XScrollCopy xst_begin_frame(Grid *, uint32_t visible_rows, bool reuse);
bool xst_row_dirty(const Grid *, uint32_t);
bool xst_row(Grid *, uint32_t, bool, void *,
             void (*)(void *, uint32_t, const uint8_t *, size_t, uint8_t, XStyle));
uint32_t xst_cursor(const Grid *, uint32_t *, uint32_t *);
void xst_prompt_line(const Grid *, void *, void (*)(void *, const uint8_t *, size_t));
bool xst_word_range(const Grid *, uint32_t row, uint32_t col, uint32_t *start, uint32_t *end);
/* Add a viewport boundary to this origin to anchor a selection across scrolls. */
uint64_t xst_viewport_origin(const Grid *);
void xst_history_selection(const Grid *, uint64_t, uint64_t, void *, void (*)(void *, const uint8_t *, size_t));
void xst_selection(const Grid *, uint32_t, uint32_t, void *, void (*)(void *, const uint8_t *, size_t));
void xst_reply(Grid *, void *, void (*)(void *, const uint8_t *, size_t));
void xst_cell(const Grid *, uint32_t, uint32_t, void *,
              void (*)(void *, uint32_t, const uint8_t *, size_t, uint8_t, XStyle));
#ifdef __cplusplus
}
#endif
