/* Link with -lmfplat -lmf -lmfreadwrite -lmfuuid -lole32 -luuid.
 * Use a silent 4-frame 64x64 H.264 AVI named sample.avi. Read compressed
 * samples to test the Media Foundation source, independent of the decoder. */
#define COBJMACROS
#include <windows.h>
#include <stdio.h>
#include <mfapi.h>
#include <mferror.h>
#include <mfidl.h>
#include <mfreadwrite.h>

#define CHECK(call) do { HRESULT hr = (call); if (FAILED(hr)) { \
    printf("FAIL %s hr=%08lx\n", #call, hr); return 1; } } while (0)

int main(void)
{
    IMFSourceResolver *resolver;
    WCHAR path[MAX_PATH];
    setvbuf(stdout, NULL, _IONBF, 0);
    printf("PE%u Media Foundation\n", (unsigned)sizeof(void *) * 8);
    DWORD len = GetFullPathNameW(L"sample.avi", MAX_PATH, path, NULL);
    if (!len || len >= MAX_PATH) return 2;
    CHECK(CoInitializeEx(NULL, COINIT_MULTITHREADED));
    CHECK(MFStartup(MF_VERSION, MFSTARTUP_FULL));
    CHECK(MFCreateSourceResolver(&resolver));
    for (int i = 0; i < 6; ++i) {
        IUnknown *obj;
        IMFMediaSource *source;
        IMFSourceReader *reader;
        MF_OBJECT_TYPE type;
        HMODULE provider;
        char dll[MAX_PATH];
        CHECK(IMFSourceResolver_CreateObjectFromURL(resolver, path, MF_RESOLUTION_MEDIASOURCE,
                                                     NULL, &type, &obj));
        CHECK(IUnknown_QueryInterface(obj, &IID_IMFMediaSource, (void **)&source));
        IUnknown_Release(obj);
        if (!GetModuleHandleExA(GET_MODULE_HANDLE_EX_FLAG_FROM_ADDRESS | GET_MODULE_HANDLE_EX_FLAG_UNCHANGED_REFCOUNT,
                                (LPCSTR)source->lpVtbl, &provider) ||
            !GetModuleFileNameA(provider, dll, sizeof(dll))) return 3;
        printf("open=%d source=%s winedmo=%d\n", i, dll, !!GetModuleHandleA("winedmo.dll"));
        if (provider != GetModuleHandleA("mfsrcsnk.dll") || !GetModuleHandleA("winedmo.dll")) return 4;
        CHECK(MFCreateSourceReaderFromMediaSource(source, NULL, &reader));
        unsigned count = 0, eos = 0;
        for (int j = 0; j < 16 && !eos; ++j) {
            DWORD flags = 0;
            IMFSample *sample = NULL;
            CHECK(IMFSourceReader_ReadSample(reader, MF_SOURCE_READER_FIRST_VIDEO_STREAM, 0, NULL,
                                               &flags, NULL, &sample));
            if (sample) {
                ++count;
                IMFSample_Release(sample);
            }
            if (flags & MF_SOURCE_READERF_ERROR) return 5;
            eos = !!(flags & MF_SOURCE_READERF_ENDOFSTREAM);
            if (i % 2 && count) {
                CHECK(IMFSourceReader_Flush(reader, MF_SOURCE_READER_ALL_STREAMS));
                break;
            }
        }
        printf("samples=%u eos=%u\n", count, eos);
        IMFSourceReader_Release(reader);
        HRESULT shutdown = IMFMediaSource_Shutdown(source);
        IMFMediaSource_Release(source);
        if (FAILED(shutdown) && shutdown != MF_E_SHUTDOWN) return 6;
        if ((i % 2 && count != 1) || (!(i % 2) && (count != 4 || !eos))) return 7;
    }
    IMFSourceResolver_Release(resolver);
    CHECK(MFShutdown());
    CoUninitialize();
    puts("PASS eof=3 flush=3");
    return 0;
}
