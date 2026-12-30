/* The game's own Linkshell menu, with everyone who is on AltonaShell (Kingdom of Altonis).
   When you open that menu the game asks your world's search server for the list. It only knows your own world. While you
   wear the pearl, the game's search connection goes through a small relay in this file, on this PC. The relay changes one
   thing: the answer for the AltonaShell linkshell, where it adds the others. Searches, auctions, parties and your other
   linkshell pass through untouched, and so does any answer it does not fully understand. Nothing is written to the world.
   How: one entry in the import list of the game's own module (connect), nothing else in the game is changed.
   Packet layout and cipher after XI: Forever Offline / LandSandBoat, src/search and src/common/blowfish.cpp (GPLv3). */
#define WIN32_LEAN_AND_MEAN
#define _CRT_SECURE_NO_WARNINGS
#include <winsock2.h>
#include <windows.h>
#include <bcrypt.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include "searchtable.h"
#define API __declspec(dllexport)
#define SEARCH_PORT 54002
#define MAX_LIST 64             /* as many as the world's own list holds */
#define MAX_PACKET 1000         /* the game takes 1024 */
#define HEAD 24
#define TAIL 20                 /* checksum and key */
typedef unsigned char u8; typedef unsigned int u32;
typedef int(WINAPI *Connect)(SOCKET, const struct sockaddr *, int);
typedef struct { char name[16]; int known, v[8]; } Player;      /* job, level, support job, level, race, nation, rank, zone */
typedef struct { char name[16]; u8 bytes[80]; int size; } Entry;
typedef struct { u32 P[18], S[1024]; } Cipher;

static SRWLOCK guard = SRWLOCK_INIT;
static Player players[MAX_LIST]; static int count; static u32 shell;
static struct sockaddr_in world;
static volatile LONG relayPort, connections, lists, added, odd;
static Connect original; static void **hooked;

/* ---- the cipher */
static u32 mix(u32 w, const u32 *S) { return ((S[256 + ((w >> 8) & 255)] & 1) ^ 32) + ((S[768 + (w >> 24)] & 1) ^ 32) + S[512 + ((w >> 16) & 255)] + S[w & 255]; }
static void lockPair(u32 *l, u32 *r, const Cipher *c) {
    u32 L = *l, R = *r, t; int i;
    for (i = 0; i < 16; i++) { L ^= c->P[i]; R ^= mix(L, c->S); t = L; L = R; R = t; }
    *l = R ^ c->P[17]; *r = L ^ c->P[16];
}
static void openPair(u32 *l, u32 *r, const Cipher *c) {
    u32 L = *l, R = *r, t; int i;
    for (i = 17; i > 1; i--) { L ^= c->P[i]; R ^= mix(L, c->S); t = L; L = R; R = t; }
    *l = R ^ c->P[0]; *r = L ^ c->P[1];
}
static int md5(const u8 *p, int n, u8 out[16]) {
    BCRYPT_ALG_HANDLE a; BCRYPT_HASH_HANDLE h; int ok = 0;
    if (BCryptOpenAlgorithmProvider(&a, BCRYPT_MD5_ALGORITHM, NULL, 0)) return 0;
    if (!BCryptCreateHash(a, &h, NULL, 0, NULL, 0, 0)) {
        ok = !BCryptHashData(h, (u8 *)p, n, 0) && !BCryptFinishHash(h, out, 16, 0);
        BCryptDestroyHash(h);
    }
    BCryptCloseAlgorithmProvider(a, 0);
    return ok;
}
static int keyed(Cipher *c, const u8 *key, int n) {
    signed char h[16]; u32 l = 0, r = 0; int i, k, j = 0;
    if (!md5(key, n, (u8 *)h)) return 0;
    memcpy(c->P, TABLE, 72); memcpy(c->S, TABLE + 72, 4096);
    for (i = 0; i < 18; i++) { u32 d = 0; for (k = 0; k < 4; k++, j = (j + 1) & 15) d = (d << 8) | (u32)(int)h[j]; c->P[i] ^= d; }
    for (i = 0; i < 18; i += 2) { lockPair(&l, &r, c); c->P[i] = l; c->P[i + 1] = r; }
    for (i = 0; i < 1024; i += 2) { lockPair(&l, &r, c); c->S[i] = l; c->S[i + 1] = r; }
    return 1;
}
static void blocks(u8 *p, int n, const Cipher *c, void (*f)(u32 *, u32 *, const Cipher *)) {
    int i, words = (n - 12) / 4; words -= words % 2;
    for (i = 0; i < words; i += 2) { u32 a, b; memcpy(&a, p + 8 + i * 4, 4); memcpy(&b, p + 12 + i * 4, 4); f(&a, &b, c); memcpy(p + 8 + i * 4, &a, 4); memcpy(p + 12 + i * 4, &b, 4); }
}
static int size16(const u8 *p) { return p[0] | p[1] << 8; }
static int unseal(u8 *p, int n, const u8 *key, int keySize) {       /* 1 = opened and its checksum is right */
    Cipher c; u8 h[16];
    if (n < 28 || !keyed(&c, key, keySize)) return 0;
    blocks(p, n, &c, openPair);
    return md5(p + 8, n - 28, h) && !memcmp(h, p + n - 20, 16);
}
static int seal(u8 *p, int n, const u8 key[24]) {
    Cipher c;
    p[0] = (u8)n; p[1] = (u8)(n >> 8); memcpy(p + 4, "IXFF", 4);
    if (!keyed(&c, key, 24) || !md5(p + 8, n - 28, p + n - 20)) return 0;
    blocks(p, n, &c, lockPair);
    memcpy(p + n - 4, key + 16, 4);
    return 1;
}

/* ---- one line of the list: a stream of bits, highest first */
static void put(u8 *p, int *at, u32 v, int bits) { int i; for (i = bits - 1; i >= 0; i--, ++*at) if (v >> i & 1) p[*at >> 3] |= (u8)(0x80 >> (*at & 7)); }
static u32 get(const u8 *p, int at, int bits) { u32 v = 0; int i; for (i = 0; i < bits; i++, at++) v = v << 1 | (p[at >> 3] >> (7 - (at & 7)) & 1); return v; }
static void write(Entry *e, const Player *q, u32 id, u32 ls) {
    int at = 8, i, n = (int)strlen(q->name); u32 flags = q->known ? 0 : 0x4000 /* anonymous */; u8 *p = e->bytes;
    memset(e, 0, sizeof *e); strcpy(e->name, q->name);
    put(p, &at, 0, 5); put(p, &at, n, 4); for (i = 0; i < n; i++) put(p, &at, q->name[i], 7);
    put(p, &at, 1, 5); put(p, &at, q->known ? q->v[7] : 0, 10);
    if (q->known) {
        put(p, &at, 2, 5); put(p, &at, q->v[5], 2);
        put(p, &at, 3, 5); put(p, &at, q->v[0], 5); put(p, &at, q->v[2], 5);
        put(p, &at, 4, 5); put(p, &at, q->v[1], 8); put(p, &at, q->v[3], 8);
        put(p, &at, 5, 5); put(p, &at, q->v[4], 4);
        put(p, &at, 16, 5); put(p, &at, q->v[6], 8);
    }
    put(p, &at, 6, 5); put(p, &at, flags, 16);
    put(p, &at, 8, 5); put(p, &at, id, 20);
    put(p, &at, 13, 5); put(p, &at, 3, 8); put(p, &at, 0, 16); put(p, &at, ls, 32); put(p, &at, 0, 32); put(p, &at, 0, 32);
    put(p, &at, 14, 5); put(p, &at, 0, 32);
    put(p, &at, 22, 5); put(p, &at, flags, 32);
    put(p, &at, 23, 5); put(p, &at, 0, 16);
    e->size = (at + 7) / 8; p[0] = (u8)(e->size - 1);
}
static int byName(const void *a, const void *b) { return _stricmp(((const Entry *)a)->name, ((const Entry *)b)->name); }

/* ---- one connection of the game */
typedef struct { SOCKET game, real; u8 in[8192], out[65536]; int inSize, outSize, raw, waiting; u8 key[24]; u32 ls; ULONGLONG since; } Line;
static const u8 KEY[16] = { 0x30, 0x73, 0x3D, 0x6D, 0x3C, 0x31, 0x49, 0x5A, 0x32, 0x7A, 0x42, 0x43, 0x63, 0x38, 0x7B, 0x7E };

static int all(SOCKET s, const u8 *p, int n) { while (n > 0) { int k = send(s, (const char *)p, n, 0); if (k <= 0) return 0; p += k; n -= k; } return 1; }

static void look(Line *l, const u8 *frame, int n) {             /* is this the question we wait for? */
    u8 p[4096]; u32 v[4], ls;
    l->waiting = 0;
    if (n < 0x20 + TAIL || n > (int)sizeof p) return;
    memcpy(p, frame, n); memcpy(l->key, KEY, 16); memcpy(l->key + 16, p + n - 4, 4);
    if (!unseal(p, n, l->key, 20) || p[0x0B] != 2) return;
    memcpy(v, p + 0x10, 16); ls = v[2] ? v[2] : v[3];
    AcquireSRWLockShared(&guard);
    if (!v[0] && !v[1] && ls && ls == shell && count) { memcpy(l->key + 20, p + n - 24, 4); l->ls = ls; l->waiting = 1; l->since = GetTickCount64(); }
    ReleaseSRWLockShared(&guard);
}

/* 0 = the answer is not complete yet, 1 = sent with the others in it, -1 = not as expected: the caller sends the original */
static int answer(Line *l) {
    static const int ROOM = MAX_LIST * 2;
    u8 p[1024], head[HEAD]; Entry *e; int at = 0, n = 0, k, i, last = 0, first = 1, own, done = -1; u32 used = 0;
    if ((e = calloc(ROOM, sizeof *e)) == NULL) return -1;
    while (!last) {
        int size, end, q;
        if (l->outSize - at < 2) { done = 0; goto out; }
        size = size16(l->out + at);
        if (size < HEAD + TAIL || size > (int)sizeof p) goto out;
        if (l->outSize - at < size) { done = 0; goto out; }
        memcpy(p, l->out + at, size); at += size;
        if (!unseal(p, size, l->key, 24) || p[0x0B] != 0x82) goto out;
        if (first) memcpy(head, p, HEAD);
        first = 0; last = p[0x0A] & 0x80; end = size - TAIL;
        if (size16(p + 8) != end && !(end == HEAD && !size16(p + 8))) goto out;
        for (q = HEAD; q < end; q += 1 + p[q]) {
            Entry *x = &e[n]; int c, len;
            if (!p[q] || q + 1 + p[q] > end || p[q] >= sizeof x->bytes || n >= MAX_LIST) goto out;
            x->size = 1 + p[q]; memcpy(x->bytes, p + q, x->size);
            if (get(x->bytes, 8, 5) != 0) goto out;             /* a line starts with the name */
            for (len = get(x->bytes, 13, 4), c = 0; c < len; c++) x->name[c] = (char)get(x->bytes, 17 + 7 * c, 7);
            n++;
        }
    }
    own = n;
    AcquireSRWLockShared(&guard);
    for (i = 0; i < count && n < MAX_LIST; i++) {
        for (k = 0; k < own && _stricmp(e[k].name, players[i].name); k++) ;
        if (k == own) { write(&e[n++], &players[i], 0xFFF00 + i, l->ls); used++; }
    }
    ReleaseSRWLockShared(&guard);
    qsort(e, n, sizeof *e, byName);
    i = 0; done = 1;
    do {
        int size = HEAD;
        memset(p, 0, sizeof p); memcpy(p, head, HEAD);
        for (; i < n && size + e[i].size + TAIL <= MAX_PACKET; i++) { memcpy(p + size, e[i].bytes, e[i].size); size += e[i].size; }
        p[8] = (u8)size; p[9] = (u8)(size >> 8); p[0x0A] = i == n ? 0x80 : 0; p[0x0E] = (u8)n; p[0x0F] = 0;
        if (!seal(p, size + TAIL, l->key) || !all(l->game, p, size + TAIL)) { l->raw = 2; break; }
    } while (i < n);
    memmove(l->out, l->out + at, l->outSize -= at);
    InterlockedIncrement(&lists); InterlockedExchange(&added, (LONG)used);
out:
    free(e);
    return done;
}
static int flush(Line *l) { int ok = all(l->game, l->out, l->outSize); l->outSize = l->waiting = 0; return ok; }

static DWORD WINAPI serve(void *arg) {
    Line *l = arg; struct sockaddr_in to; ULONGLONG quiet = GetTickCount64();
    AcquireSRWLockShared(&guard); to = world; ReleaseSRWLockShared(&guard);
    l->real = socket(AF_INET, SOCK_STREAM, IPPROTO_TCP);
    if (l->real != INVALID_SOCKET && !connect(l->real, (struct sockaddr *)&to, sizeof to)) for (;;) {
        fd_set r; struct timeval tv = { 0, 250000 }; int k;
        FD_ZERO(&r); FD_SET(l->game, &r); FD_SET(l->real, &r);
        k = select(0, &r, NULL, NULL, &tv);
        if (k < 0) break;
        if (l->waiting && GetTickCount64() - l->since > 3000) { InterlockedIncrement(&odd); if (!flush(l)) break; }
        if (!k) {
            if (l->inSize) { l->raw = 1; if (!all(l->real, l->in, l->inSize)) break; l->inSize = 0; }     /* half a question and no more: not ours */
            if (GetTickCount64() - quiet > 120000) break;
            continue;
        }
        quiet = GetTickCount64();
        if (FD_ISSET(l->game, &r)) {
            int at = 0;
            if ((k = recv(l->game, (char *)l->in + l->inSize, sizeof l->in - l->inSize, 0)) <= 0) break;
            l->inSize += k;
            while (!l->raw && l->inSize - at >= 2) {
                int size = size16(l->in + at);
                if (size < 28 || size > 4096) { l->raw = 1; break; }
                if (l->inSize - at < size) break;
                if (l->waiting && !flush(l)) goto end;
                look(l, l->in + at, size);
                if (!all(l->real, l->in + at, size)) goto end;
                at += size;
            }
            if (l->raw) { if (!all(l->real, l->in + at, l->inSize - at)) break; at = l->inSize; }
            memmove(l->in, l->in + at, l->inSize -= at);
        }
        if (FD_ISSET(l->real, &r)) {
            if ((k = recv(l->real, (char *)l->out + l->outSize, sizeof l->out - l->outSize, 0)) <= 0) break;
            l->outSize += k;
            if (l->waiting) {
                k = answer(l);
                if (l->raw == 2) break;
                if (!k && l->outSize < (int)sizeof l->out) continue;
                if (k <= 0) InterlockedIncrement(&odd);
                l->waiting = 0;
            }
            if (!flush(l)) break;
        }
    }
end:
    if (l->outSize) flush(l);
    if (l->real != INVALID_SOCKET) closesocket(l->real);
    shutdown(l->game, SD_SEND); closesocket(l->game);
    free(l);
    return 0;
}

static DWORD WINAPI relay(void *arg) {
    SOCKET s = (SOCKET)arg;
    for (;;) {
        SOCKET g = accept(s, NULL, NULL); Line *l; HANDLE t;
        if (g == INVALID_SOCKET) { Sleep(200); continue; }
        l = calloc(1, sizeof *l);
        if (l) { l->game = g; l->real = INVALID_SOCKET; }
        t = l ? CreateThread(NULL, 0, serve, l, 0, NULL) : NULL;
        if (t) CloseHandle(t); else { free(l); closesocket(g); }
    }
}
static int openRelay(void) {
    WSADATA w; struct sockaddr_in a = { 0 }; int n = sizeof a, yes = 1; SOCKET s; HANDLE t;
    if (relayPort) return 1;
    if (WSAStartup(0x202, &w)) return 0;
    s = socket(AF_INET, SOCK_STREAM, IPPROTO_TCP);
    if (s == INVALID_SOCKET) return 0;
    a.sin_family = AF_INET; a.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
    setsockopt(s, SOL_SOCKET, SO_EXCLUSIVEADDRUSE, (char *)&yes, sizeof yes);
    if (bind(s, (struct sockaddr *)&a, sizeof a) || listen(s, 8) || getsockname(s, (struct sockaddr *)&a, &n) || (t = CreateThread(NULL, 0, relay, (void *)s, 0, NULL)) == NULL) { closesocket(s); return 0; }
    CloseHandle(t);
    InterlockedExchange(&relayPort, ntohs(a.sin_port));
    return 1;
}

static int WINAPI ourConnect(SOCKET s, const struct sockaddr *name, int size) {
    const struct sockaddr_in *a = (const struct sockaddr_in *)name; struct sockaddr_in to; int use = 0;
    if (a && size >= (int)sizeof *a && a->sin_family == AF_INET && a->sin_port == htons(SEARCH_PORT) && relayPort) {
        AcquireSRWLockExclusive(&guard);
        if (shell && count) { world = *a; use = 1; }
        ReleaseSRWLockExclusive(&guard);
    }
    if (!use) return original(s, name, size);
    InterlockedIncrement(&connections);
    memset(&to, 0, sizeof to); to.sin_family = AF_INET; to.sin_port = htons((u_short)relayPort); to.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
    return original(s, (struct sockaddr *)&to, sizeof to);
}

/* The game module's own import of connect (WS2_32, number 4 or by name). 1 = it goes through us */
static int hook(void) {
    u8 *m = (u8 *)GetModuleHandleW(L"FFXiMain.dll"); IMAGE_NT_HEADERS *h; IMAGE_IMPORT_DESCRIPTOR *d; DWORD old; int found = 0;
    if (!m) { hooked = NULL; return 0; }
    __try {
        if (hooked && *hooked == (void *)ourConnect) return 1;
        h = (IMAGE_NT_HEADERS *)(m + ((IMAGE_DOS_HEADER *)m)->e_lfanew);
        if (h->Signature != IMAGE_NT_SIGNATURE || !h->OptionalHeader.DataDirectory[1].VirtualAddress) return 0;
        for (d = (IMAGE_IMPORT_DESCRIPTOR *)(m + h->OptionalHeader.DataDirectory[1].VirtualAddress); d->Name && !found; d++) {
            IMAGE_THUNK_DATA *n, *f;
            if (_stricmp((char *)m + d->Name, "WS2_32.dll") || !d->OriginalFirstThunk) continue;
            n = (IMAGE_THUNK_DATA *)(m + d->OriginalFirstThunk); f = (IMAGE_THUNK_DATA *)(m + d->FirstThunk);
            for (; n->u1.AddressOfData; n++, f++) {
                if (IMAGE_SNAP_BY_ORDINAL(n->u1.Ordinal) ? IMAGE_ORDINAL(n->u1.Ordinal) != 4 : strcmp(((IMAGE_IMPORT_BY_NAME *)(m + n->u1.AddressOfData))->Name, "connect")) continue;
                if ((void *)f->u1.Function != (void *)ourConnect) {
                    if (!f->u1.Function || !VirtualProtect(f, sizeof *f, PAGE_READWRITE, &old)) return 0;
                    original = (Connect)f->u1.Function;
                    InterlockedExchangePointer((void *volatile *)f, (void *)ourConnect);
                    VirtualProtect(f, sizeof *f, old, &old);
                }
                hooked = (void **)f; found = 1; break;
            }
        }
    } __except (EXCEPTION_EXECUTE_HANDLER) { hooked = NULL; return 0; }
    return found;
}

/* The others on the shell, one per line: "Name" or "Name,job,level,support job,level,race,nation,rank,zone".
   id: the shell's number in this world, 0 = off. Answers 1 when the game's menu goes through us. */
API int __cdecl alt_menu(unsigned id, const char *rows) {
    static const int TOP[8] = { 31, 255, 31, 255, 15, 3, 255, 1023 };
    Player list[MAX_LIST]; int n = 0, i;
    if (!id || !rows) rows = "";
    while (*rows && n < MAX_LIST) {
        Player *q = &list[n]; int *v = q->v, len = (int)strspn(rows, "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz"); const char *next = strchr(rows, '\n');
        memset(q, 0, sizeof *q);
        if (len > 0 && len < 16) {
            memcpy(q->name, rows, len);
            q->known = sscanf(rows + len, ",%d,%d,%d,%d,%d,%d,%d,%d", v, v + 1, v + 2, v + 3, v + 4, v + 5, v + 6, v + 7) == 8;
            for (i = 0; i < 8; i++) if (v[i] < 0 || v[i] > TOP[i]) q->known = 0;
            n++;
        }
        if (!next) break;
        rows = next + 1;
    }
    AcquireSRWLockExclusive(&guard);
    shell = n ? id : 0; count = n; memcpy(players, list, sizeof(Player) * n);
    ReleaseSRWLockExclusive(&guard);
    return n && openRelay() && hook();
}
/* for /altona status: search connections, lists opened, players added last time, answers passed on as they were */
API void __cdecl alt_menu_state(int out[4]) { out[0] = connections; out[1] = lists; out[2] = added; out[3] = odd; }
