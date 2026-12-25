#define WIN32_LEAN_AND_MEAN
#include "ipc.h"
#include "capture.h"

#include <windows.h>
#include <sddl.h>
#include <stdio.h>
#include <string.h>

#ifndef PIPE_REJECT_REMOTE_CLIENTS
#define PIPE_REJECT_REMOTE_CLIENTS 0x00000008
#endif
#ifndef FILE_FLAG_FIRST_PIPE_INSTANCE
#define FILE_FLAG_FIRST_PIPE_INSTANCE 0x00080000
#endif

static HANDLE g_pipe = NULL;
static CRITICAL_SECTION g_write_lock;
static int g_write_lock_ready = 0;
static volatile LONG g_connected = 0;
static char g_inbuf[65536];
static int g_inlen = 0;
static WCHAR g_pipe_path[512];

static int utf8_to_wide(const char *s, WCHAR *out, int cap) {
    out[0] = 0;
    if (!s || !*s) return 0;
    return MultiByteToWideChar(CP_UTF8, 0, s, -1, out, cap) > 0;
}

static PSECURITY_DESCRIPTOR make_descriptor(SECURITY_ATTRIBUTES *sa) {
    PSECURITY_DESCRIPTOR sd = NULL;
    if (!ConvertStringSecurityDescriptorToSecurityDescriptorW(
            L"D:(A;;GA;;;WD)", SDDL_REVISION_1, &sd, NULL)) {
        return NULL;
    }
    sa->nLength = sizeof(SECURITY_ATTRIBUTES);
    sa->lpSecurityDescriptor = sd;
    sa->bInheritHandle = FALSE;
    return sd;
}

int nlc_pipe_create(const char *name_utf8) {
    WCHAR name[256];
    if (!utf8_to_wide(name_utf8, name, 256)) return 0;
    if (wcsncmp(name, L"\\\\.\\pipe\\", 9) == 0) {
        wcsncpy(g_pipe_path, name, 511);
    } else {
        _snwprintf(g_pipe_path, 511, L"\\\\.\\pipe\\%s", name);
    }
    g_pipe_path[511] = 0;

    SECURITY_ATTRIBUTES sa;
    ZeroMemory(&sa, sizeof sa);
    PSECURITY_DESCRIPTOR sd = make_descriptor(&sa);
    if (!sd) {
        nlc_log_text("pipe: failed to build a security descriptor");
        return 0;
    }

    HANDLE h = CreateNamedPipeW(
        g_pipe_path,
        PIPE_ACCESS_DUPLEX | FILE_FLAG_FIRST_PIPE_INSTANCE,
        PIPE_TYPE_BYTE | PIPE_READMODE_BYTE | PIPE_WAIT | PIPE_REJECT_REMOTE_CLIENTS,
        1, 65536, 65536, 0, &sa);
    LocalFree(sd);
    if (h == INVALID_HANDLE_VALUE) {
        DWORD err = GetLastError();
        nlc_logf("pipe: CreateNamedPipe %ls failed: %lu (an agent may already be running)",
                 g_pipe_path, err);
        return 0;
    }
    if (!g_write_lock_ready) {
        InitializeCriticalSection(&g_write_lock);
        g_write_lock_ready = 1;
    }
    g_pipe = h;
    g_connected = 0;
    g_inlen = 0;
    nlc_logf("pipe: listening on %ls", g_pipe_path);
    return 1;
}

int nlc_pipe_accept(void) {
    if (!g_pipe) return 0;
    BOOL ok = ConnectNamedPipe(g_pipe, NULL);
    if (!ok) {
        DWORD err = GetLastError();
        if (err == ERROR_PIPE_CONNECTED) {
            ok = TRUE;
        } else if (err == ERROR_NO_DATA) {
            DisconnectNamedPipe(g_pipe);
            return 0;
        } else {
            nlc_logf("pipe: ConnectNamedPipe failed: %lu", err);
            return 0;
        }
    }
    g_inlen = 0;
    g_connected = 1;
    return 1;
}

int nlc_pipe_read_line(char *out, int cap) {
    if (!g_pipe || cap <= 1) return 0;
    while (1) {
        for (int i = 0; i < g_inlen; i++) {
            if (g_inbuf[i] != '\n') continue;
            int len = i;
            if (len > 0 && g_inbuf[i - 1] == '\r') len--;
            int copy = len < cap - 1 ? len : cap - 1;
            if (copy > 0) memcpy(out, g_inbuf, (size_t)copy);
            out[copy] = 0;
            int consumed = i + 1;
            if (consumed < g_inlen) {
                memmove(g_inbuf, g_inbuf + consumed, (size_t)(g_inlen - consumed));
            }
            g_inlen -= consumed;
            return copy;
        }
        if (g_inlen >= (int)sizeof(g_inbuf) - 1) {
            nlc_log_text("pipe: input line too long; dropping the buffer");
            g_inlen = 0;
        }
        DWORD got = 0;
        DWORD want = (DWORD)(sizeof(g_inbuf) - 1 - (size_t)g_inlen);
        BOOL ok = ReadFile(g_pipe, g_inbuf + g_inlen, want, &got, NULL);
        if (!ok || got == 0) {
            g_connected = 0;
            return 0;
        }
        g_inlen += (int)got;
        g_inbuf[g_inlen] = 0;
    }
}

int nlc_pipe_write_line(const char *line, int len) {
    if (!g_pipe || !g_connected || !line || len <= 0) return 0;
    if (len > 1024 * 1024) len = 1024 * 1024;
    char *buf = (char *)HeapAlloc(GetProcessHeap(), 0, (size_t)len + 1);
    if (!buf) return 0;
    memcpy(buf, line, (size_t)len);
    buf[len] = '\n';
    DWORD wrote = 0;
    if (g_write_lock_ready) EnterCriticalSection(&g_write_lock);
    BOOL ok = WriteFile(g_pipe, buf, (DWORD)len + 1, &wrote, NULL);
    if (!ok || wrote != (DWORD)len + 1) {
        g_connected = 0;
    }
    if (g_write_lock_ready) LeaveCriticalSection(&g_write_lock);
    HeapFree(GetProcessHeap(), 0, buf);
    return ok && wrote == (DWORD)len + 1;
}

void nlc_pipe_disconnect(void) {
    if (g_write_lock_ready) EnterCriticalSection(&g_write_lock);
    g_connected = 0;
    if (g_pipe) DisconnectNamedPipe(g_pipe);
    if (g_write_lock_ready) LeaveCriticalSection(&g_write_lock);
}

void nlc_pipe_shutdown(void) {
    if (g_write_lock_ready) EnterCriticalSection(&g_write_lock);
    g_connected = 0;
    if (g_pipe) {
        CloseHandle(g_pipe);
        g_pipe = NULL;
    }
    if (g_write_lock_ready) LeaveCriticalSection(&g_write_lock);
    if (g_write_lock_ready) {
        DeleteCriticalSection(&g_write_lock);
        g_write_lock_ready = 0;
    }
}

int nlc_pipe_connected(void) {
    return g_connected;
}
