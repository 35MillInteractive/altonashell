/* altonalink.dll: AltonaShell's internet connection (Kingdom of Altonis).
   A game add-on must never wait for the internet, so the waiting happens here, on two threads of our own: one for the
   long poll, one for everything else. Windows (WinHTTP) does the secure connection and checks the certificate.
   It only sends what the add-on hands it, only to the one address given to alt_open. https only, except this PC itself. */
#define WIN32_LEAN_AND_MEAN
#define _CRT_SECURE_NO_WARNINGS
#include <windows.h>
#include <winhttp.h>
#include <bcrypt.h>
#include <stdlib.h>
#include <string.h>
#define API __declspec(dllexport)
#define LANES 2
#ifdef ALT_NEUTRAL      /* lab check against a public site: say nothing about who we are */
#define AGENT L"client"
#define KEYNAME L"X-Key"
#else
#define AGENT L"AltonaShell"
#define KEYNAME L"X-Altona-Key"
#endif
#define MAX_WAITING 32
#define MAX_ANSWER 65536

typedef struct Job { struct Job *next; int tag, status, len; LONG gen; wchar_t path[64]; char *text; } Job;
static CRITICAL_SECTION lock;
static INIT_ONCE once = INIT_ONCE_STATIC_INIT;
static HANDLE wake[LANES];
static Job *todo[LANES], *done;
static HINTERNET volatile busy[LANES];
static volatile LONG gen;
static wchar_t host[256], headers[256];
static INTERNET_PORT port;
static int secure, ready;

static void drop(Job *j) { while (j) { Job *n = j->next; free(j->text); free(j); j = n; } }
static void push(Job **list, Job *j) { while (*list) list = &(*list)->next; j->next = NULL; *list = j; }
static void closeBusy(int lane) { HINTERNET h = InterlockedExchangePointer((void *volatile *)&busy[lane], NULL); if (h) WinHttpCloseHandle(h); }

static const char *why(DWORD e) {
    switch (e) {
    case ERROR_WINHTTP_SECURE_FAILURE: return "certificate";
    case ERROR_WINHTTP_NAME_NOT_RESOLVED: return "address not found";
    case ERROR_WINHTTP_CANNOT_CONNECT: return "cannot connect";
    case ERROR_WINHTTP_TIMEOUT: return "no answer in time";
    default: return "connection lost";
    }
}

static void run(HINTERNET session, int lane, Job *j, const wchar_t *h, INTERNET_PORT p, int s, const wchar_t *head) {
    char *body = j->text, *out = malloc(MAX_ANSWER + 1);
    DWORD code = 0, size = sizeof code, got = 0, total = 0, err = 0, off = WINHTTP_DISABLE_REDIRECTS | WINHTTP_DISABLE_COOKIES;
    HINTERNET c = NULL, r = NULL;
    int ok = 0;
    j->status = 0;
    if (out && session && (c = WinHttpConnect(session, h, p, 0)) != NULL &&
        (r = WinHttpOpenRequest(c, L"POST", j->path, NULL, WINHTTP_NO_REFERER, WINHTTP_DEFAULT_ACCEPT_TYPES, s ? WINHTTP_FLAG_SECURE : 0)) != NULL) {
        WinHttpSetOption(r, WINHTTP_OPTION_DISABLE_FEATURE, &off, sizeof off);
        InterlockedExchangePointer((void *volatile *)&busy[lane], r);
        if (j->gen == gen) {
            DWORD n = (DWORD)strlen(body);
            ok = WinHttpSendRequest(r, head, (DWORD)-1, body, n, n, 0) && WinHttpReceiveResponse(r, NULL) &&
                 WinHttpQueryHeaders(r, WINHTTP_QUERY_STATUS_CODE | WINHTTP_QUERY_FLAG_NUMBER, NULL, &code, &size, NULL);
            while (ok) {
                if (!WinHttpReadData(r, out + total, MAX_ANSWER - total, &got)) { ok = 0; break; }
                if (!got) break;
                if ((total += got) >= MAX_ANSWER) { ok = 0; break; }
            }
            if (!ok) err = GetLastError();
        }
        closeBusy(lane);
    } else err = GetLastError();
    if (c) WinHttpCloseHandle(c);
    if (ok) { out[total] = 0; j->text = out; j->len = (int)total; j->status = (int)code; free(body); }
    else { free(out); free(body); j->text = _strdup(why(err)); j->len = j->text ? (int)strlen(j->text) : 0; }
}

static DWORD WINAPI worker(void *arg) {
    int lane = (int)(INT_PTR)arg;
    DWORD tls = WINHTTP_FLAG_SECURE_PROTOCOL_TLS1_2 | 0x2000 /* TLS 1.3 */;
    HINTERNET s = WinHttpOpen(AGENT, 4 /* the PC's own proxy setting */, NULL, NULL, 0);
    if (!s) s = WinHttpOpen(AGENT, WINHTTP_ACCESS_TYPE_DEFAULT_PROXY, NULL, NULL, 0);
    if (s) {
        WinHttpSetTimeouts(s, 10000, 10000, 10000, 40000);
        if (!WinHttpSetOption(s, WINHTTP_OPTION_SECURE_PROTOCOLS, &tls, sizeof tls)) {
            tls = WINHTTP_FLAG_SECURE_PROTOCOL_TLS1_2;
            WinHttpSetOption(s, WINHTTP_OPTION_SECURE_PROTOCOLS, &tls, sizeof tls);
        }
    }
    for (;;) {
        Job *j; wchar_t h[256], head[256]; INTERNET_PORT p; int sec;
        EnterCriticalSection(&lock);
        j = todo[lane];
        if (j) { todo[lane] = j->next; j->next = NULL; }
        wcscpy(h, host); wcscpy(head, headers); p = port; sec = secure;
        LeaveCriticalSection(&lock);
        if (!j) { WaitForSingleObject(wake[lane], INFINITE); continue; }
        run(s, lane, j, h, p, sec, head);
        EnterCriticalSection(&lock);
        if (j->gen == gen && j->text) { push(&done, j); j = NULL; }
        LeaveCriticalSection(&lock);
        drop(j);
    }
}

static BOOL CALLBACK begin(PINIT_ONCE o, void *a, void **b) {
    HMODULE self; int i;
    (void)o; (void)a; (void)b;
    InitializeCriticalSection(&lock);
    /* stays loaded until the game closes: reloading the add-on can never pull the code out from under a thread */
    GetModuleHandleExW(GET_MODULE_HANDLE_EX_FLAG_PIN | GET_MODULE_HANDLE_EX_FLAG_FROM_ADDRESS, (LPCWSTR)&begin, &self);
    ready = 1;
    for (i = 0; i < LANES; i++) {
        HANDLE t;
        wake[i] = CreateEventW(NULL, FALSE, FALSE, NULL);
        t = wake[i] ? CreateThread(NULL, 0, worker, (void *)(INT_PTR)i, 0, NULL) : NULL;
        if (t) CloseHandle(t); else ready = 0;
    }
    return TRUE;
}
static void reset(void) {      /* under the lock */
    int i;
    InterlockedIncrement(&gen);
    for (i = 0; i < LANES; i++) { drop(todo[i]); todo[i] = NULL; }
    drop(done); done = NULL;
}

API void __cdecl alt_close(void) {
    int i;
    InitOnceExecuteOnce(&once, begin, NULL, NULL);
    EnterCriticalSection(&lock); reset(); LeaveCriticalSection(&lock);
    for (i = 0; i < LANES; i++) closeBusy(i);
}

/* 1 = fine. key: the 32 hex letters that tell the chat server who we are */
API int __cdecl alt_open(const char *url, const char *key) {
    wchar_t w[256], name[256]; URL_COMPONENTS u; size_t i; int here;
    if (!url || !key || strlen(key) != 32 || strspn(key, "0123456789abcdef") != 32) return 0;
    if (!MultiByteToWideChar(CP_UTF8, 0, url, -1, w, 256)) return 0;
    ZeroMemory(&u, sizeof u); u.dwStructSize = sizeof u; u.lpszHostName = name; u.dwHostNameLength = 256;
    if (!WinHttpCrackUrl(w, 0, 0, &u)) return 0;
    here = !wcscmp(name, L"127.0.0.1");
    if (u.nScheme != INTERNET_SCHEME_HTTPS && !here) return 0;
    alt_close();
    if (!ready) return 0;
    EnterCriticalSection(&lock);
    wcscpy(host, name); port = u.nPort; secure = u.nScheme == INTERNET_SCHEME_HTTPS;
    wcscpy(headers, L"Content-Type: application/json\r\n" KEYNAME L": ");
    for (i = wcslen(headers); *key; key++) headers[i++] = (wchar_t)*key;
    headers[i] = 0;
    LeaveCriticalSection(&lock);
    return 1;
}

API int __cdecl alt_send(int lane, int tag, const char *path, const char *body) {
    Job *j, *q; int n = 0;
    if (!ready || lane < 0 || lane >= LANES || !path || *path != '/' || !body || strlen(body) > 2000) return 0;
    if ((j = calloc(1, sizeof *j)) == NULL) return 0;
    j->tag = tag; j->text = _strdup(body);
    if (!j->text || !MultiByteToWideChar(CP_UTF8, 0, path, -1, j->path, 64)) { drop(j); return 0; }
    EnterCriticalSection(&lock);
    for (q = todo[lane]; q; q = q->next) n++;
    j->gen = gen;
    if (n < MAX_WAITING && host[0]) { push(&todo[lane], j); j = NULL; }
    LeaveCriticalSection(&lock);
    if (j) { drop(j); return 0; }
    SetEvent(wake[lane]);
    return 1;
}

/* The next answer: its length, or -1 when there is none. status 0 = it never arrived, and the text says why */
API int __cdecl alt_next(int *tag, int *status, char *out, int room) {
    Job *j; int n;
    if (!ready || !tag || !status || !out || room < 1) return -1;
    EnterCriticalSection(&lock);
    j = done; if (j) { done = j->next; j->next = NULL; }
    LeaveCriticalSection(&lock);
    if (!j) return -1;
    n = j->len < room - 1 ? j->len : room - 1;
    memcpy(out, j->text, n); out[n] = 0; *tag = j->tag; *status = j->status;
    drop(j);
    return n;
}

/* a new random key: 32 hex letters and a zero */
API int __cdecl alt_key(char *out) {
    unsigned char b[16]; int i;
    if (!out || BCryptGenRandom(NULL, b, 16, BCRYPT_USE_SYSTEM_PREFERRED_RNG)) return 0;
    for (i = 0; i < 16; i++) { out[2 * i] = "0123456789abcdef"[b[i] >> 4]; out[2 * i + 1] = "0123456789abcdef"[b[i] & 15]; }
    out[32] = 0;
    return 1;
}

BOOL WINAPI DllMain(HINSTANCE h, DWORD r, void *x) { (void)x; if (r == DLL_PROCESS_ATTACH) DisableThreadLibraryCalls(h); return TRUE; }
