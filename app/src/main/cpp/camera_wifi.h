#pragma once
#include <stdint.h>
#include <stddef.h>
#ifdef __cplusplus
extern "C" {
#endif
// All calls are serial except cancel and progress. The owner must join before destroy.
enum CWOp { CW_CONNECT, CW_LIST, CW_THUMB, CW_DOWNLOAD, CW_START, CW_FRAME, CW_STOP, CW_SHOOT,
            CW_CONTROLS, CW_ADJUST, CW_FOCUS, CW_DELETE };
// CW_LIST: localFile may be "all", "raw", "jpg" or "video" (null means all).
// CW_DELETE: after user confirmation only, item + exact filename from this page.
void *cw_create(const char *brand, const char *host, const char *client, uint64_t network);
int cw_call(void *session, int op, int64_t item, const char *localFile);
// Nikon CW_FRAME or live-view CW_THUMB. Copy before the next serial call.
int cw_nikon_preview(void *session, int op, const uint8_t **bytes, size_t *length);
// 0 = query, 1..3 = request a size, 4 = restore. Returns actual size 1..3,
// 0 if unavailable/refused, -1 for a broken connection or fatal error.
int cw_nikon_preview_size(void *session, int wanted);
int cw_nikon_keepalive(void *session);
const char *cw_text(void *session);
int64_t cw_received(void *session);
void cw_cancel(void *session);
void cw_destroy(void *session);
#ifdef __cplusplus
}
#endif
