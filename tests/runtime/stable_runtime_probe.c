/* Build with llvm-mingw, -lgdi32 -lwinmm -lbcrypt. Run without arguments
 * for CPU, GDI and joystick diagnostics, or pass a small two-track MP4
 * to exercise Wine's internal demuxer ABI (no playback). */
#include <windows.h>
#include <bcrypt.h>
#include <mmsystem.h>
#include <cpuid.h>
#include <stdint.h>
#include <stdio.h>

static void fingerprint(const char *path)
{
    BYTE buf[16384], hash[32];
    DWORD n;
    BCRYPT_ALG_HANDLE alg = NULL;
    BCRYPT_HASH_HANDLE ctx = NULL;
    HANDLE h = CreateFileA(path, GENERIC_READ, FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE,
                           NULL, OPEN_EXISTING, 0, NULL);
    if (h == INVALID_HANDLE_VALUE) { printf("unavailable %s %lu\n", path, GetLastError()); return; }
    if (BCryptOpenAlgorithmProvider(&alg, BCRYPT_SHA256_ALGORITHM, NULL, 0) ||
        BCryptCreateHash(alg, &ctx, NULL, 0, NULL, 0, 0)) goto done;
    for (;;) {
        if (!ReadFile(h, buf, sizeof(buf), &n, NULL)) goto done;
        if (!n) break;
        if (BCryptHashData(ctx, buf, n, 0)) goto done;
    }
    if (!BCryptFinishHash(ctx, hash, sizeof(hash), 0)) {
        printf("sha256 %s ", path);
        for (unsigned i = 0; i < sizeof(hash); ++i) printf("%02x", hash[i]);
        puts("");
    }
done:
    if (ctx) BCryptDestroyHash(ctx);
    if (alg) BCryptCloseAlgorithmProvider(alg, 0);
    CloseHandle(h);
}

static DWORD WINAPI worker(void *arg)
{
    typedef LONG (WINAPI *query_fn)(HANDLE, int, void *, ULONG, ULONG *);
    query_fn query = (query_fn)GetProcAddress(GetModuleHandleA("ntdll.dll"), "NtQueryInformationProcess");
    BYTE data[64];
    if (!query) return 1;
    for (int i = 0; i < 128; ++i) {
        LONG status = query(NULL, 0, data, sizeof(void *) * 6, NULL);
        if ((DWORD)status != 0xc0000008u) return (DWORD)status ? (DWORD)status : 2;
    }
    return 0;
}

static int graphics(void)
{
    BITMAPINFO info = {0};
    HDC dc = CreateCompatibleDC(NULL);
    DWORD *pixels = NULL;
    info.bmiHeader.biSize = sizeof(info.bmiHeader);
    info.bmiHeader.biWidth = 512;
    info.bmiHeader.biHeight = -64;
    info.bmiHeader.biPlanes = 1;
    info.bmiHeader.biBitCount = 32;
    HBITMAP image = CreateDIBSection(dc, &info, DIB_RGB_COLORS, (void **)&pixels, NULL, 0);
    HFONT font = CreateFontW(-28, 0, 0, 0, FW_NORMAL, 0, 0, 0, DEFAULT_CHARSET, 0, 0,
                             NONANTIALIASED_QUALITY, 0, L"Arial");
    if (!dc || !image || !font) return 1;
    HGDIOBJ old_image = SelectObject(dc, image), old_font = SelectObject(dc, font);
    SetTextColor(dc, RGB(255,255,255));
    SetBkMode(dc, TRANSPARENT);
    const WCHAR text[] = L"ABC\u4e2d\u6587\u30ab\u30ca\u65e5\u672c\u8a9e \u0628\u062a";
    int len = ARRAYSIZE(text) - 1, missing = 0, ink = 0;
    DWORD checksum = 0;
    SIZE size = {0};
    WORD glyphs[ARRAYSIZE(text)] = {0};
    memset(pixels, 0, 512 * 64 * 4);
    BOOL ok = GetGlyphIndicesW(dc, text, len, glyphs, GGI_MARK_NONEXISTING_GLYPHS) != GDI_ERROR &&
              GetTextExtentPoint32W(dc, text, len, &size) && TextOutW(dc, 0, 0, text, len);
    GdiFlush();
    for (int i = 0; i < len; ++i) missing += glyphs[i] == 0xffff;
    for (int i = 0; i < 512 * 64; ++i) {
        ink += (pixels[i] & 0xffffff) != 0;
        checksum = checksum * 31 + pixels[i];
    }
    printf("GDI ok=%d width=%ld height=%ld missing_base=%d ink=%d checksum=%08lx\n",
           ok, size.cx, size.cy, missing, ink, checksum);
    SelectObject(dc, old_font);
    SelectObject(dc, old_image);
    DeleteObject(font);
    DeleteObject(image);
    DeleteDC(dc);
    return !ok || !ink;
}

struct stream {
    LONG (__cdecl *seek)(struct stream *, UINT64 *);
    LONG (__cdecl *read)(struct stream *, BYTE *, ULONG *);
    BYTE data[65536];
    ULONG len, pos, reads;
};
struct demuxer { UINT64 handle; };
typedef LONG (__cdecl *create_fn)(const WCHAR *, struct stream *, UINT64, INT64 *, UINT *, WCHAR *, struct demuxer *);
typedef LONG (__cdecl *destroy_fn)(struct demuxer *);
typedef LONG (__cdecl *seek_fn)(struct demuxer, INT64);

static LONG __cdecl seek_data(struct stream *s, UINT64 *pos)
{
    if (*pos > s->len) return (LONG)0xc000000d;
    s->pos = (ULONG)*pos;
    return 0;
}

static LONG __cdecl read_data(struct stream *s, BYTE *buffer, ULONG *size)
{
    if (*size > s->len - s->pos) *size = s->len - s->pos;
    memcpy(buffer, s->data + s->pos, *size);
    s->pos += *size;
    ++s->reads;
    return 0;
}

static int media(const char *filename)
{
    static struct stream s;
    FILE *input = fopen(filename, "rb");
    if (!input) return 10;
    ULONG len = (ULONG)fread(s.data, 1, sizeof(s.data), input);
    fclose(input);
    if (len < 64 || len == sizeof(s.data)) return 11;
    s.seek = seek_data;
    s.read = read_data;
    HMODULE lib = LoadLibraryW(L"winedmo.dll");
    if (!lib) { printf("winedmo unavailable %lu\n", GetLastError()); return 12; }
    create_fn create = (create_fn)GetProcAddress(lib, "winedmo_demuxer_create");
    destroy_fn destroy = (destroy_fn)GetProcAddress(lib, "winedmo_demuxer_destroy");
    seek_fn seek = (seek_fn)GetProcAddress(lib, "winedmo_demuxer_seek");
    if (!create || !destroy || !seek) return 13;
    puts("winedmo loaded");
    for (int i = 0; i < 16; ++i) {
        WCHAR mime[256] = {0};
        INT64 duration = 0;
        UINT streams = 0;
        struct demuxer d = {0};
        BOOL truncated = i % 4 == 1;
        s.len = truncated ? 5 : len;
        s.pos = 0;
        LONG status = create(L"sample.mp4", &s, s.len, &duration, &streams, mime, &d);
        printf("open=%d status=%08lx streams=%u reads=%lu\n", i, status, streams, s.reads);
        /* An access violation can surface as an NTSTATUS with no handle. */
        if (truncated && (DWORD)status == 0xc0000001u && !d.handle && !streams) continue;
        if (status || !d.handle) return 14;
        BOOL valid = !truncated && streams == 2 && !wcscmp(mime, L"video/mp4") && duration > 0;
        if (valid && i % 2 == 0 && seek(d, duration / 2)) valid = FALSE;
        if (destroy(&d) || d.handle || destroy(&d)) return 15;
        if (!valid) return 16;
    }
    puts("PASS opens=12 truncated=4 seeks=8 double_destroy=12");
    FreeLibrary(lib);
    return 0;
}

int main(int argc, char **argv)
{
    setvbuf(stdout, NULL, _IONBF, 0);
    printf("PE%u\n", (unsigned)sizeof(void *) * 8);
    if (argc == 2) return media(argv[1]);
    SYSTEM_INFO info;
    DWORD_PTR process = 0, system = 0;
    unsigned a, b, c, d;
    GetSystemInfo(&info);
    GetProcessAffinityMask(GetCurrentProcess(), &process, &system);
    __cpuid(1, a, b, c, d);
    printf("HTT=%u logical=%u system=%lu affinity=%llx/%llx max=%p\n",
           d >> 28 & 1, b >> 16 & 255, info.dwNumberOfProcessors,
           (unsigned long long)process, (unsigned long long)system, info.lpMaximumApplicationAddress);
    BYTE *ptr = VirtualAlloc((void *)(uintptr_t)0x90000000u, 65536, MEM_COMMIT | MEM_RESERVE, PAGE_READWRITE);
    if (ptr) {
        ptr[65535] = 0xa5;
        printf("high_address=%p value=%02x\n", ptr, ptr[65535]);
        VirtualFree(ptr, 0, MEM_RELEASE);
    } else printf("high_address unavailable %lu\n", GetLastError());
    for (int i = 0; i < 8; ++i) {
        HANDLE thread = CreateThread(NULL, 0, worker, NULL, 0, NULL);
        DWORD code = 1;
        if (!thread || WaitForSingleObject(thread, 5000) || !GetExitCodeThread(thread, &code) || code) {
            printf("system service failure=%08lx\n", code);
            return 2;
        }
        CloseHandle(thread);
    }
    puts("PASS threads=8 status=c0000008 calls=1024");
#ifdef _WIN64
    fingerprint("C:\\windows\\system32\\libarm64ecfex.dll");
    fingerprint("C:\\windows\\system32\\libwow64fex.dll");
#endif
    const char *modules[] = {"gdi32.dll", "winmm.dll", "amstream.dll", "winegstreamer.dll"};
    for (unsigned i = 0; i < ARRAYSIZE(modules); ++i) {
        char path[MAX_PATH];
        HMODULE mod = LoadLibraryA(modules[i]);
        if (mod && GetModuleFileNameA(mod, path, sizeof(path))) fingerprint(path);
        else printf("unavailable %s %lu\n", modules[i], GetLastError());
        if (mod) FreeLibrary(mod);
    }
    int result = graphics();
    JOYINFOEX joy = {0};
    joy.dwSize = sizeof(joy);
    joy.dwFlags = JOY_RETURNALL;
    UINT slots = joyGetNumDevs();
    printf("WinMM slots=%u", slots);
    for (UINT i = 0; i < 2; ++i)
        printf(" joy%u=%u", i, joyGetPosEx(i, &joy));
    puts("");
    return result;
}
