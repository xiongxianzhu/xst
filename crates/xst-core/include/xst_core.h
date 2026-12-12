#pragma once
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
#ifdef __cplusplus
extern "C" {
#endif
typedef struct Grid Grid;
enum { XST_DIRECTORY_LINK = 64 };
bool xst_directory_hover(Grid *, int32_t row, int32_t col);
void xst_output_directory(Grid *, const char *cwd);
void xst_directory_links(Grid *, const char *cwd);
/* Borrowed until the next refresh. NULL outside a directory link. */
const char *xst_directory_at(const Grid *, uint32_t row, uint32_t col);
/* One owner serializes all calls to a session on a worker thread. All paths
   are UTF-8. Each operation returns NULL on success or an owned error string.
   Port 0 and NULL identity/control paths use the user's OpenSSH configuration. */
typedef struct XSftp XSftp;
typedef void (*XSftpEntry)(void *, const char *name, uint8_t kind, uint64_t size);
XSftp *xst_sftp_open(const char *host, uint16_t port, const char *identity_file,
                     const char *control_path, char **error);
/* One token per file window. Cancel may be called concurrently with a worker
   operation, including the initial SSH handshake. Close the session on its worker. */
typedef struct XSftpCancel XSftpCancel;
XSftpCancel *xst_sftp_cancel_new(void);
void xst_sftp_cancel(const XSftpCancel *);
void xst_sftp_cancel_free(XSftpCancel *);
XSftp *xst_sftp_open_auth(const char *host, uint16_t port, const char *identity, const char *control,
                          const char *password_ref, const XSftpCancel *token, char **error);
XSftp *xst_sftp_open_cancellable(const char *host, uint16_t port, const char *identity_file,
                                const char *control_path, const XSftpCancel *, char **error);
// Called synchronously on the transfer thread. UTF-8 source path is borrowed
// for this call only. Counts refer to this file, including any resumed prefix.
// UINT64_MAX means a directory or unknown size. Pass NULL to clear.
typedef void (*XSftpProgress)(void *, const uint8_t *, size_t, uint64_t, uint64_t);
void xst_sftp_set_progress(XSftp *, XSftpProgress, void *);
void xst_sftp_close(XSftp *);
void xst_sftp_free_string(char *);
char *xst_sftp_realpath(XSftp *, const char *path, char **resolved);
/* name is valid during the callback. Kinds: 1 file, 2 directory, 3 link, 0 other. */
char *xst_sftp_list(XSftp *, const char *path, void *context, XSftpEntry entry);
char *xst_sftp_upload(XSftp *, const char *local, const char *remote);
char *xst_sftp_download(XSftp *, const char *remote, const char *local);
char *xst_sftp_mkdir(XSftp *, const char *path);
char *xst_sftp_rename(XSftp *, const char *from, const char *to);
char *xst_sftp_remove(XSftp *, const char *path);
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
enum { XST_SEARCH_MATCH = 8, XST_SEARCH_CURRENT = 16, XST_PROMPT = 32 };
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
