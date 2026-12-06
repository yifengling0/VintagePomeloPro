#include "Embedded.h"
#include "compositor/frame/geometry.h"
#include "graphics/game_presentation.h"
#include "graphics/renderer_repaint_state.h"
#include <cassert>
#include <cerrno>
#include <condition_variable>
#include <cstdio>
#include <memory>
#include <mutex>
#include <thread>

enum class Fault { Gamescope, Ordinary, Init, ShutdownDuringDrain };
struct Session {
    Fault fault = Fault::Gamescope;
    bool running = true, direct = false, released = false;
    unsigned initialized = 0, frames = 0;
};
static bool useDirect;
static uint64_t PerfNowUs() { return 1; }
#define OH_LOG_WARN(...) ((void)0)

namespace winehua::direct {
static bool DirectDesktopVulkanEnabled() { return useDirect; }
struct DirectVulkanDesktopCompositor {
    Session& s;
    bool gamescope = true;
    uint64_t serial = 0;
    explicit DirectVulkanDesktopCompositor(Session& session) : s(session) {}
    ~DirectVulkanDesktopCompositor() {
        if (gamescope) {
            s.released = true;
            game::fgState.store(VPP_FG_OFF);
            if (s.fault == Fault::ShutdownDuringDrain) s.running = false;
        }
    }
    bool UsesGamescope() const { return gamescope; }
    bool Initialize(void* window, int w, int h, bool tryGamescope) {
        assert(s.direct && s.released && !tryGamescope);
        assert(window == &s && w == 900 && h == 600);
        gamescope = false;
        ++s.initialized;
        return s.fault != Fault::Init;
    }
    bool Render(int w, int h, bool paused, bool repaint) {
        assert(w == 900 && h == 600 && !paused);
        if (gamescope || s.fault == Fault::Ordinary) return false;
        assert(repaint == (s.frames == 0));
        ++serial;
        if (++s.frames == 2) s.running = false;
        return true;
    }
    uint64_t PresentationSerial() const { return serial; }
    int Width() const { return 900; }
    int Height() const { return 600; }
    int ContentWidth() const { return 600; }
    int ContentHeight() const { return 400; }
};
}

using winehua::direct::DirectVulkanDesktopCompositor;
struct EglRenderer {
    Session compositor_;
    bool& running_ = compositor_.running;
    void* window_ = &compositor_;
    std::unique_ptr<DirectVulkanDesktopCompositor> vulkanDesktop_;
    winehua::RendererRepaintState repaint_;
    std::atomic<bool> renderPaused_{false};
    std::mutex vsyncMutex_;
    std::condition_variable vsyncCv_;
    int expectW_ = 900, expectH_ = 600, width_ = 800, height_ = 500;
    int frameW_ = 0, frameH_ = 0, contentW_ = 0, contentH_ = 0;
    FitRect letterbox_;
    bool InitEglSurface() {
        assert(!useDirect && compositor_.released && !vulkanDesktop_);
        ++compositor_.initialized;
        return compositor_.fault != Fault::Init;
    }
    void RenderLoop() {
        assert(running_ && repaint_.NeedsRedraw(repaint_.CaptureRequest()));
        ++compositor_.frames;
        running_ = false;
    }
    void VulkanRenderLoop();
};
#include "render_loop.inc"

static void TestHandoff(bool direct, Fault fault) {
    EglRenderer r;
    auto& s = r.compositor_;
    s.direct = useDirect = direct;
    s.fault = fault;
    winehua::game::fgState.store(VPP_FG_RUNNING);
    r.vulkanDesktop_ = std::make_unique<DirectVulkanDesktopCompositor>(s);
    r.vulkanDesktop_->gamescope = fault != Fault::Ordinary;
    r.repaint_.DidPresent(r.repaint_.CaptureRequest());
    r.VulkanRenderLoop();
    bool switched = fault == Fault::Gamescope || fault == Fault::Init;
    assert(!s.running && !r.vulkanDesktop_);
    assert(s.initialized == unsigned(switched));
    assert(s.frames == (fault == Fault::Gamescope ? (direct ? 2u : 1u) : 0u));
    assert((winehua::game::fgState.load() == VPP_FG_FAILED) == switched);
    if (direct && s.frames) {
        assert(r.width_ == 900 && r.height_ == 600 && r.letterbox_.dstW == 900);
    }
}

static bool SameGpuDesktopScene(int a, int b) { return a == b; }
static void WaitForDesktopCompositorActivity(uint64_t, std::chrono::milliseconds) {}

static void TestStaticRetry() {
    bool gamescopeResetHistory_ = false;
    int scene_ = 1, submissions = 0;
    auto render = [&](int next, int result) {
        const bool fresh = false, repaint = false, policyChanged = false;
        const int width = 900, height = 600, gamescopeWidth_ = 900, gamescopeHeight_ = 600;
        const uint64_t gamescopeNextTickNs_ = 0, nowNs = 1;
        const uint64_t activityBefore = 0;
#include "skip_idle.inc"
        scene_ = next;
        ++submissions;
#include "retry.inc"
        gamescopeResetHistory_ = false;
        return result == 0;
    };
    assert(render(2, -EAGAIN) && submissions == 1);
    assert(render(2, 0) && submissions == 2);
    assert(render(2, 0) && submissions == 2);
}

int main() {
    for (bool direct : {false, true})
        for (auto fault : {Fault::Gamescope, Fault::Init, Fault::Ordinary, Fault::ShutdownDuringDrain})
            TestHandoff(direct, fault);
    TestStaticRetry();
    puts("Present recovery PASS: Direct/EGL handoff, repaint, bounded failure, shutdown, static out-of-date retry");
}
