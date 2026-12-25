"""Run selected Wine production functions after replaying 0116-0119.

The DirectInput and GDI fakes model device state and font coverage. They
cannot establish that a physical pad, installed font or game works on OHOS.
"""
import argparse
from pathlib import Path
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[1]


def function(source, name):
    start = source.index(name)
    return source[start:source.index('\n}\n', start) + 3]


PRELUDE = r'''
#include <assert.h>
#include <stdbool.h>
#include <stdlib.h>
#include <stdint.h>
#include <string.h>
#include <stdio.h>
typedef int BOOL, HRESULT, HDC;
typedef uint16_t WCHAR, WORD;
typedef void *HANDLE;
#define TRUE 1
#define FALSE 0
#define TRACE(...) ((void)0)
#define WARN(...) ((void)0)
#define ERR(...) ((void)0)
#define ARRAY_SIZE(x) (sizeof(x) / sizeof(*(x)))
#define SUCCEEDED(x) ((x) >= 0)
#define FAILED(x) ((x) < 0)
#define DIERR_INPUTLOST -1
#define DIERR_NOTACQUIRED -2
typedef struct { int guidInstance; } DIDEVICEINSTANCEW;
typedef struct { int status, acquire, released; } IDirectInputDevice8W;
static IDirectInputDevice8W devices[5];
struct joystick_state { int axis; };
static struct joystick {
    DIDEVICEINSTANCEW instance;
    IDirectInputDevice8W *device;
    HANDLE event;
    BOOL disconnected;
} joysticks[3];
#define IDirectInputDevice8_GetDeviceState(d,n,s) ((void)(s), (d)->status)
#define IDirectInputDevice8_Acquire(d) ((d)->acquire)
#define IDirectInputDevice8_Release(d) ((d)->released++)
#define IDirectInput8_CreateDevice(i,g,d,o) (*(d)=&devices[*(g)],0)
#define IDirectInputDevice8_SetEventNotification(d,e) 0
#define IDirectInputDevice8_SetCooperativeLevel(d,w,f) 0
#define set_data_format(d) 0
#define CreateEventW(...) malloc(1)
#define CloseHandle(e) free(e)
#define HeapAlloc(h,f,n) malloc(n)
#define HeapFree(h,f,p) free(p)
#define GDI_ERROR (-1)
#define NtGdiGetGlyphIndicesW(dc,str,count,out,flags) indices(str,count,out)
static int indices(const WCHAR *text, int count, WORD *out)
{
    for (int i = 0; i < count; ++i) out[i] = text[i] == 'A' ? 7 : 0xffff;
    return count;
}
enum { WG_MAJOR_TYPE_AUDIO, WG_MAJOR_TYPE_VIDEO, WG_MAJOR_TYPE_VIDEO_MPEG1 };
struct wg_format { int major_type; };
struct parser_source { int wg_stream; };
typedef int AM_MEDIA_TYPE;
#define S_OK 0
#define E_OUTOFMEMORY (-1)
#define wg_parser_stream_get_current_format(s,f) ((f)->major_type = (s))
#define amt_from_wg_format(m,f,t) (*(m) = (f)->major_type, true)
static HRESULT get_raw_media_type(struct wg_format *fmt, unsigned int index, AM_MEDIA_TYPE *mt)
{
    *mt = fmt->major_type;
    return 10 + index;
}
'''

MAIN = r'''
int main(void)
{
    DIDEVICEINSTANCEW pad[] = {{1},{2},{3},{4}};
    add_joystick(&pad[0]); add_joystick(&pad[0]); add_joystick(&pad[1]);
    assert(joysticks[0].device == &devices[1] && joysticks[1].device == &devices[2]);
    assert(!joysticks[2].device);
    devices[1].status = DIERR_INPUTLOST;
    devices[1].acquire = -1;
    update_connected_state();
    assert(joysticks[0].disconnected && !joysticks[1].disconnected);
    add_joystick(&pad[2]);
    assert(joysticks[2].device == &devices[3]);
    devices[1].status = DIERR_NOTACQUIRED;
    devices[1].acquire = 0;
    update_connected_state();
    assert(!joysticks[0].disconnected && joysticks[0].device == &devices[1]);
    devices[1].acquire = -1;
    update_connected_state();
    add_joystick(&pad[3]);
    assert(devices[1].released == 1 && joysticks[0].device == &devices[4]);
    assert(joysticks[1].device == &devices[2]);
    for (unsigned int i = 0; i < ARRAY_SIZE(joysticks); ++i) CloseHandle(joysticks[i].event);
    puts("PASS WinMM deduplication, slot retention, reacquire and replacement");

    const WCHAR text[] = {'A', '\t', 0x4e2d};
    assert(!run_needs_font_linking(0, text, 3));
    assert(!run_needs_font_linking(1, text, 2));
    assert(run_needs_font_linking(1, text, 3));
    puts("PASS GDI missing printable glyph, ignore control and no DC");

    struct parser_source pin = {WG_MAJOR_TYPE_VIDEO};
    AM_MEDIA_TYPE mt;
    unsetenv("SteamGameId");
    assert(decodebin_parser_source_get_media_type(&pin, 0, &mt) == 10 && mt == WG_MAJOR_TYPE_VIDEO);
    setenv("SteamGameId", "12007201", 1);
    assert(decodebin_parser_source_get_media_type(&pin, 0, &mt) == 10 && mt == WG_MAJOR_TYPE_VIDEO);
    setenv("SteamGameId", "1200720", 1);
    assert(decodebin_parser_source_get_media_type(&pin, 0, &mt) == S_OK && mt == WG_MAJOR_TYPE_VIDEO_MPEG1);
    assert(decodebin_parser_source_get_media_type(&pin, 1, &mt) == 10 && mt == WG_MAJOR_TYPE_VIDEO);
    pin.wg_stream = WG_MAJOR_TYPE_AUDIO;
    assert(decodebin_parser_source_get_media_type(&pin, 0, &mt) == 10 && mt == WG_MAJOR_TYPE_AUDIO);
    puts("PASS Making Lovers video-only type and enumeration order");
}
'''


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--wine-src', type=Path, default=ROOT / 'thirdparty/wine-valve',
                        help='Wine source with the production patch stack applied')
    source = parser.parse_args().wine_src / 'dlls'
    joystick = (source / 'winmm/joystick.c').read_text()
    text = (source / 'gdi32/text.c').read_text()
    parser_c = (source / 'winegstreamer/quartz_parser.c').read_text()
    with tempfile.TemporaryDirectory() as tmp:
        src = Path(tmp) / 'test.c'
        binary = Path(tmp) / 'test'
        src.write_text(PRELUDE + function(joystick, 'static void update_connected_state(')
                       + function(joystick, 'static void add_joystick(')
                       + function(text, 'static BOOL run_needs_font_linking(')
                       + function(parser_c, 'static HRESULT decodebin_parser_source_get_media_type(')
                       + MAIN)
        subprocess.run(['cc', '-std=gnu11', '-Wall', '-Werror', src, '-o', binary],
                       check=True, timeout=30)
        subprocess.run([binary], check=True, timeout=10)


if __name__ == '__main__':
    main()
