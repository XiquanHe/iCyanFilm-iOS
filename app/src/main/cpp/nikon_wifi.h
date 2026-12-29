#ifndef ICYAN_NIKON_WIFI_H
#define ICYAN_NIKON_WIFI_H
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

// Blocking calls for one serial worker. Only nk_cancel and nk_received may run concurrently.
// Commands return 0 on success except nk_preview_size. Text is owned by the
// session until its next command.
void *nk_create(void);
void nk_destroy(void *ctx);
// Terminal cancellation. Wait for in-flight calls to return before destroying.
void nk_cancel(void *ctx);
int nk_set_id(void *ctx, const char *uuid);
int nk_connect(void *ctx, const char *host, uint16_t port, uint64_t androidNetwork);
// offset=0 refreshes the card index. Pass the opaque next offset until next=-1.
// nk_result: {"next":N,"items":[{"id":unsigned,"name":"...","size":bytes,
//   "kind":"jpg|raw|video|other","deletable":bool}]}
int nk_list(void *ctx, int offset, int limit);
int nk_list_filtered(void *ctx, int offset, int limit, const char *filter);
// Only after explicit user confirmation for the named still on the current
// page. Never retry a deletion. Refresh the album after each attempt.
int nk_delete(void *ctx, uint32_t handle);
const char *nk_result(void *ctx);
const char *nk_error(void *ctx);
// Destinations are app-owned scratch paths. Contents replaced only on success.
int nk_thumb(void *ctx, uint32_t id, const char *file);
int nk_download(void *ctx, uint32_t id, const char *file);
int64_t nk_received(void *ctx);
int nk_live(void *ctx, int enabled);
int nk_streaming(void *ctx);
// 0 = query, 1..3 = request a size, 4 = restore the session's initial size.
// Returns the actual size (1..3), 0 if unavailable/refused or -1 on failure.
int nk_preview_size(void *ctx, int wanted);
// Issue one read while the command channel is idle. Zero means responsive.
int nk_keepalive(void *ctx);
int nk_frame(void *ctx, const char *file);
// Borrowed JPEG data valid until the next command on this session. Copy it
// before dispatching to another queue. No file is created by either call.
int nk_frame_bytes(void *ctx, const uint8_t **bytes, size_t *length);
// Optional viewfinder cover. Returns 0 with NULL and length 0 if unavailable.
int nk_latest_thumb(void *ctx, const uint8_t **bytes, size_t *length);
int nk_capture(void *ctx);
// Both return the current controls JSON in nk_result. Only write choice IDs
// returned for the selected control. The camera is re-checked before writing.
int nk_controls(void *ctx);
int nk_set_control(void *ctx, const char *key, const char *value);

#ifdef __cplusplus
}
#endif
#endif
