#pragma once
#include <stdint.h>
#include "capture.h"

#ifdef __cplusplus
extern "C" {
#endif

#define NLC_RING_MAGIC       0x4E4C5247u /* NLRG */
#define NLC_RING_VERSION     1u
#define NLC_RING_HEADER_SIZE 4096u
#define NLC_RING_SLOTS       3u
#define NLC_PREVIEW_WIDTH    480
#define NLC_PREVIEW_HEIGHT   270

/* Creates a file-backed shared frame ring for low-rate preview frames.
 * The NSH side maps the same file read-only. The layout is documented in
 * framering.c and mirrored by the NSH reader. */
int nlc_framering_create(const char *path_utf8, int width, int height);
int nlc_framering_write(const NlcFrame *frame);
void nlc_framering_error(const char *message);
uint64_t nlc_framering_seq(void);
int nlc_framering_state(void);
void nlc_framering_close(void);

#ifdef __cplusplus
}
#endif
