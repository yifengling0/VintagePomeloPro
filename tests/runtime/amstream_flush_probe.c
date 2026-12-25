/* llvm-mingw: -lole32 -lamstrmid -lstrmiids -luuid
 * Regression for blocked DirectDraw allocator waiters during a video skip. */
#define COBJMACROS
#include <windows.h>
#include <stdio.h>
#include <dshow.h>
#include <amstream.h>
#include <vfwmsgs.h>

struct request {
    IMemAllocator *allocator;
    HANDLE ready;
    HRESULT result;
};

static DWORD WINAPI get_buffer(void *arg)
{
    struct request *req = arg;
    IMediaSample *sample = NULL;
    SetEvent(req->ready);
    req->result = IMemAllocator_GetBuffer(req->allocator, &sample, NULL, NULL, 0);
    if (sample) IMediaSample_Release(sample);
    return 0;
}

#define CHECK(call) do { HRESULT hr = (call); if (FAILED(hr)) { \
    printf("FAIL %s hr=%08lx\n", #call, hr); return 1; } } while (0)

int main(void)
{
    IAMMultiMediaStream *mm;
    IMediaStream *stream;
    IPin *pin;
    IMemAllocator *alloc;
    setvbuf(stdout, NULL, _IONBF, 0);
    printf("PE%u AMStream\n", (unsigned)sizeof(void *) * 8);
    CHECK(CoInitializeEx(NULL, COINIT_MULTITHREADED));
    CHECK(CoCreateInstance(&CLSID_AMMultiMediaStream, NULL, CLSCTX_INPROC_SERVER,
                           &IID_IAMMultiMediaStream, (void **)&mm));
    CHECK(IAMMultiMediaStream_Initialize(mm, STREAMTYPE_READ, 0, NULL));
    CHECK(IAMMultiMediaStream_AddMediaStream(mm, NULL, &MSPID_PrimaryVideo, 0, &stream));
    CHECK(IMediaStream_QueryInterface(stream, &IID_IPin, (void **)&pin));
    CHECK(IMediaStream_QueryInterface(stream, &IID_IMemAllocator, (void **)&alloc));
    int failed = 0;
    for (unsigned round = 0; round < 3 && !failed; ++round) {
        struct request req[2] = {0};
        HANDLE threads[2];
        CHECK(IMemAllocator_Commit(alloc));
        for (int i = 0; i < 2; ++i) {
            req[i].allocator = alloc;
            req[i].ready = CreateEventW(NULL, TRUE, FALSE, NULL);
            threads[i] = CreateThread(NULL, 0, get_buffer, &req[i], 0, NULL);
            if (!threads[i] || WaitForSingleObject(req[i].ready, 3000)) return 2;
        }
        if (WaitForMultipleObjects(2, threads, FALSE, 150) != WAIT_TIMEOUT) return 3;
        CHECK(IPin_BeginFlush(pin));
        DWORD wait = WaitForMultipleObjects(2, threads, TRUE, 1500);
        /* Always release old implementations that do not signal on BeginFlush. */
        CHECK(IMemAllocator_Decommit(alloc));
        if (WaitForMultipleObjects(2, threads, TRUE, 3000)) return 4;
        CHECK(IPin_EndFlush(pin));
        printf("round=%u wait_before_decommit=%lu hr=%08lx,%08lx\n",
               round, wait, req[0].result, req[1].result);
        failed = wait != WAIT_OBJECT_0;
        for (int i = 0; i < 2; ++i) {
            failed |= req[i].result != VFW_E_NOT_COMMITTED;
            CloseHandle(req[i].ready);
            CloseHandle(threads[i]);
        }
    }
    IMemAllocator_Release(alloc);
    IPin_Release(pin);
    IMediaStream_Release(stream);
    IAMMultiMediaStream_Release(mm);
    CoUninitialize();
    puts(failed ? "FAIL flush" : "PASS flush");
    return failed ? 5 : 0;
}
