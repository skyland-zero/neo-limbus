#pragma once
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/* Newline-delimited JSON over a byte-mode named pipe. The pipe accepts
 * local clients only and uses a permissive DACL for the first version so the
 * console (a different session user) can connect; commands that matter are
 * gated by the hello token. */
int nlc_pipe_create(const char *name_utf8);
int nlc_pipe_accept(void);
int nlc_pipe_read_line(char *out, int cap);
int nlc_pipe_write_line(const char *line, int len);
void nlc_pipe_disconnect(void);
void nlc_pipe_shutdown(void);
int nlc_pipe_connected(void);

#ifdef __cplusplus
}
#endif
