// Exercise the production session pipeline; only platform runtime discovery
// is stubbed. Protect the transport invariant across overlays and app extras.
#include "wine/env_profiles.h"
#include "proc/wine_spawn_compatibility.h"
#include "proc/wine_image_policy.h"
#include <filesystem>
#include <fstream>
#include "wine/wine_env.h"
#include "graphics/graphics_profile.h"
#include <algorithm>
#include <cassert>
#include <cstdlib>
#include <iostream>

std::vector<std::string> BuildWineEnv(const std::string&, const std::string&,
    const std::string&, const std::string&, int, const std::string&,
    const std::string&, const std::string&) { return {}; }
void UpsertEnvLine(std::vector<std::string>& env, const std::string& line) {
    auto prefix = line.substr(0, line.find('=') + 1);
    env.erase(std::remove_if(env.begin(), env.end(), [&](const auto& old) {
        return old.rfind(prefix, 0) == 0;
    }), env.end());
    env.push_back(line);
}
void RemoveEnvLine(std::vector<std::string>& env, const std::string& key) {
    const auto prefix = key + '=';
    env.erase(std::remove_if(env.begin(), env.end(), [&](const auto& line) {
        return line.rfind(prefix, 0) == 0;
    }), env.end());
}
void AppendD3dBackendEnv(std::vector<std::string>& env, const std::string& backend,
    const std::string& dxvk, const std::string&) {
    const bool vkd3d = winehua::IsVkd3dBackend(winehua::ParseD3dBackend(backend));
    UpsertEnvLine(env, "WINEHUA_D3D_BACKEND=" + (vkd3d ? std::string("vkd3d_limited_500k") : backend));
    UpsertEnvLine(env, "WINEHUA_DXVK_BACKEND_FOR_TEST=" + dxvk);
    UpsertEnvLine(env, "DXVK_WINEHUA_PRECISE_SHADOW=1");
}
void AppendWineDpiEnv(std::vector<std::string>& env) {
    UpsertEnvLine(env, "WINEHUA_LOGPIXELS=192");
}
static int runtimeEnvironmentCalls = 0;
void AppendVulkanRuntimeEnv(std::vector<std::string>& env, const std::string& binDir) {
    ++runtimeEnvironmentCalls;
    UpsertEnvLine(env, "VK_DRIVER_FILES=" + binDir + "/venus.json");
    UpsertEnvLine(env, "VK_ICD_FILENAMES=" + binDir + "/venus.json");
}
static bool Has(const std::vector<std::string>& env, const std::string& line) {
    return std::count(env.begin(), env.end(), line) == 1;
}
static void TestCleanProcessGraphics() {
    using namespace winehua::spawn;
    char path[] = "/tmp/vp-clean-graphics-XXXXXX";
    assert(mkdtemp(path));
    const std::filesystem::path runtime(path);
    const auto icd = runtime / "guest_vulkan/share/vulkan/icd.d" / (std::string("venus_icd.") + WINE_WINE_ARCH + ".json");
    std::filesystem::create_directories(icd.parent_path());
    std::ofstream(icd) << "{}";
    Request original; original.home = "/home/session";original.bin = runtime;
    original.argv = {"wine", "Z:/folder with spaces/sample.exe", "中文参数"};
    original.names = {"wineserver_sock", "wine_audio_bootstrap"};
    original.env = {"WINEHUA_VULKAN_BACKEND=venus", "WINEHUA_VULKAN_BACKEND=direct",
        "WINEHUA_D3D_BACKEND=dxvk_legacy", "WINEHUA_VK_PRECISE_MAP=1",
        "FEX_SMCCHECKS=1", "FEX_X87REDUCEDPRECISION=0", "WINEPREFIX=/kept-prefix"};
    auto request = original;
    assert(ConfigureFreshWineGraphics(request, false, true) == FreshWineGraphics::Unchanged);
    assert(request.env == original.env && runtimeEnvironmentCalls == 0);
    winehua::SetProductDirectVulkanVerified(true);
    assert(ConfigureFreshWineGraphics(request, true, false) == FreshWineGraphics::Venus);
    assert(runtimeEnvironmentCalls == 1 && winehua::IsProductDirectVulkanVerified());
    assert(request.argv == original.argv && request.names == original.names && request.home == original.home);
    assert(Has(request.env, "WINEHUA_VULKAN_BACKEND=venus"));
    assert(!Has(request.env, "WINEHUA_VULKAN_BACKEND=direct"));
    assert(Has(request.env, "WINEHUA_VK_PRECISE_MAP=0"));
    assert(Has(request.env, "VN_WINEHUA_STRONG_RING_BARRIER=1"));
    assert(Has(request.env, "VN_WINEHUA_ALWAYS_NOTIFY_RING=1"));
    assert(Has(request.env, "DXVK_WINEHUA_PRECISE_SHADOW=1"));
    assert(Has(request.env, "VN_WINEHUA_PERF_SUMMARY=0"));
    assert(Has(request.env, "FEX_SMCCHECKS=1") && Has(request.env, "FEX_X87REDUCEDPRECISION=0"));
    assert(Has(request.env, "WINEPREFIX=/kept-prefix"));
    const auto resolved = request.env;
    assert(ConfigureFreshWineGraphics(request, true, false) == FreshWineGraphics::Unchanged);
    assert(ConfigureFreshWineGraphics(request, false, false) == FreshWineGraphics::Unchanged);
    assert(request.env == resolved && runtimeEnvironmentCalls == 1);
    std::vector<unsigned char> packet;
    assert(Encode(request, packet));
    Request decoded; assert(Decode(packet, decoded));
    assert(decoded.env == request.env && decoded.argv == original.argv && decoded.names == original.names);
    auto webhelper = decoded;
    webhelper.argv = {"wine", R"(Z:\Steam\bin\cef\SteamWebHelper.exe)"};
    assert(ConfigureFreshWineGraphics(webhelper, false, true) == FreshWineGraphics::Unchanged);
    assert(webhelper.env == resolved);
    decoded.argv = {"wine", "C:/windows/system32/cmd.exe"};
    assert(ConfigureFreshWineGraphics(decoded, false, true) == FreshWineGraphics::DirectRestored);
    assert(Has(decoded.env, "WINEHUA_VULKAN_BACKEND=direct"));
    assert(Has(decoded.env, "WINEHUA_VK_PRECISE_MAP=1"));
    assert(Has(decoded.env, "FEX_SMCCHECKS=1"));
    assert(!Has(decoded.env, "VK_DRIVER_FILES=" + runtime.string() + "/venus.json"));
    assert(std::none_of(decoded.env.begin(), decoded.env.end(), [](const auto& line) {
        return line.rfind("WINEHUA_BEFORE_FRESH_VENUS_", 0) == 0;
    }));
    decoded.argv = {"wine", "Z:/Steam/steamapps/common/Game/game64.exe"};
    assert(ConfigureFreshWineGraphics(decoded, false, true) == FreshWineGraphics::Unchanged);
    assert(Has(decoded.env, "WINEHUA_VULKAN_BACKEND=direct"));
    Request venus = original;
    UpsertEnvLine(venus.env, "WINEHUA_VULKAN_BACKEND=venus");
    assert(ConfigureFreshWineGraphics(venus, false, true) == FreshWineGraphics::Unchanged);
    assert(Has(venus.env, "WINEHUA_VULKAN_BACKEND=venus"));
    // The copy-reduction experiment must retain the production Venus/ring
    // route and require all legacy DXVK publication hooks, including coherent
    // dynamic mappings. Unsupported clients keep their whole-map fallback.
    auto precise = original;
    UpsertEnvLine(precise.env, "WINEHUA_FRESH_VENUS_PRECISE_MAP=1");
    UpsertEnvLine(precise.env, "DXVK_WINEHUA_PRECISE_SHADOW=1");
    UpsertEnvLine(precise.env, "DXVK_WINEHUA_FLUSH_DYNAMIC_MAPPED=1");
    const auto experiment = precise;
    assert(ConfigureFreshWineGraphics(precise, true, false) == FreshWineGraphics::Venus);
    assert(Has(precise.env, "WINEHUA_VK_PRECISE_MAP=1"));
    assert(Has(precise.env, "WINEHUA_VULKAN_BACKEND=venus"));
    assert(Has(precise.env, "VN_WINEHUA_STRONG_RING_BARRIER=1"));
    assert(Has(precise.env, "VN_WINEHUA_ALWAYS_NOTIFY_RING=1"));
    assert(precise.argv == original.argv && precise.names == original.names);
    const auto reject = [&](const std::string& line) {
        auto unsupported = experiment;
        UpsertEnvLine(unsupported.env, line);
        assert(ConfigureFreshWineGraphics(unsupported, true, false) == FreshWineGraphics::Venus);
        assert(Has(unsupported.env, "WINEHUA_VK_PRECISE_MAP=0"));
    };
    reject("DXVK_WINEHUA_PRECISE_SHADOW=0");
    reject("DXVK_WINEHUA_FLUSH_DYNAMIC_MAPPED=0");
    reject("WINEHUA_D3D_BACKEND=dxvk_modern_2_6");
    reject("WINEHUA_D3D_BACKEND=vkd3d_limited_500k");
    reject("WINEHUA_FRESH_VENUS_PRECISE_MAP=0");
    reject("WINEHUA_FRESH_VENUS_PRECISE_MAP=10");
    auto observed = experiment;
    UpsertEnvLine(observed.env, "WINEHUA_FRESH_VENUS_PERF_SUMMARY=1");
    const auto observation = observed;
    assert(ConfigureFreshWineGraphics(observed, true, false) == FreshWineGraphics::Venus);
    assert(Has(observed.env, "VN_WINEHUA_PERF_SUMMARY=1"));
    auto withoutCounters = precise.env;
    auto withCounters = observed.env;
    const auto removeCounterKeys = [](auto& env) {
        env.erase(std::remove_if(env.begin(), env.end(), [](const auto& line) {
            return line.rfind("WINEHUA_FRESH_VENUS_PERF_SUMMARY=", 0) == 0 ||
                   line.rfind("VN_WINEHUA_PERF_SUMMARY=", 0) == 0 ||
                   line.rfind("WINEHUA_BEFORE_FRESH_VENUS_VN_WINEHUA_PERF_SUMMARY=", 0) == 0;
        }), env.end());
    };
    removeCounterKeys(withoutCounters);
    removeCounterKeys(withCounters);
    assert(withoutCounters == withCounters);
    for (const char* value : {"0", "10", ""}) {
        observed = observation;
        UpsertEnvLine(observed.env, std::string("WINEHUA_FRESH_VENUS_PERF_SUMMARY=") + value);
        assert(ConfigureFreshWineGraphics(observed, true, false) == FreshWineGraphics::Venus);
        assert(Has(observed.env, "VN_WINEHUA_PERF_SUMMARY=0"));
    }
    const int callsBeforeMissing = runtimeEnvironmentCalls;
    std::filesystem::remove(icd);
    request = original;
    assert(ConfigureFreshWineGraphics(request, true, false) == FreshWineGraphics::MissingRuntime);
    assert(request.env == original.env && runtimeEnvironmentCalls == callsBeforeMissing);
    std::filesystem::remove_all(runtime);
    winehua::SetProductDirectVulkanVerified(false);
}

int main() {
    TestCleanProcessGraphics();
    winehua::SessionEnvPolicy session;
    session.d3dBackend = "dxvk_legacy";
    session.applyStableOverlay = true;
    // Removed laboratory profiles must not bypass the capability gate.
    for (const char* oldProfile : {"isolate-vulkan-direct",
            "isolate-vulkan-direct-precise-map", "isolate-vulkan-direct-whole-map",
            "observe-product-summary"}) {
        setenv("WINEHUA_GRAPHICS_PROFILE", oldProfile, 1);
        const auto protectedEnv = winehua::BuildSessionEnv(session);
        assert(Has(protectedEnv, "WINEHUA_D3D_BACKEND=dxvk_legacy"));
        assert(Has(protectedEnv, "WINEHUA_VULKAN_BACKEND=venus"));
        assert(Has(protectedEnv, "WINEHUA_VK_PRECISE_MAP=0"));
        assert(Has(protectedEnv, "DXVK_WINEHUA_PRECISE_SHADOW=1"));
    }
    session.extraEnv.push_back("WINEHUA_LOGPIXELS=96");
    auto env = winehua::BuildSessionEnv(session);
    assert(Has(env, "WINEHUA_LOGPIXELS=192") && !Has(env, "WINEHUA_LOGPIXELS=96"));
    winehua::SetProductDirectVulkanVerified(true);
    session.extraEnv = {"WINEHUA_VULKAN_BACKEND=venus", "WINEHUA_VK_PRECISE_MAP=0",
        "DXVK_WINEHUA_PRECISE_SHADOW=0", "DXVK_WINEHUA_FLUSH_DYNAMIC_MAPPED=0",
        "WINEHUA_GRAPHICS_PROFILE=isolate-vulkan-direct", "DXVK_LOG_LEVEL=info"};
    env = winehua::BuildSessionEnv(session);
    assert(Has(env, "WINEHUA_GRAPHICS_PROFILE=product-vulkan"));
    assert(Has(env, "WINEHUA_VULKAN_BACKEND=direct"));
    assert(Has(env, "WINEHUA_VK_PRECISE_MAP=1"));
    assert(Has(env, "DXVK_WINEHUA_PRECISE_SHADOW=1"));
    assert(Has(env, "DXVK_WINEHUA_FLUSH_DYNAMIC_MAPPED=1"));
    assert(Has(env, "DXVK_LOG_LEVEL=info"));
    winehua::ProductGraphicsPolicy policy;
    assert(winehua::ResolveProductGraphicsPolicy(winehua::D3dBackendKind::DxvkLegacy, &policy));
    assert(policy.guest.directVulkan && policy.vulkanDesktop);
    auto productEnv = env;
    setenv("WINEHUA_GRAPHICS_PROFILE", "isolate-product-egl-desktop", 1);
    env = winehua::BuildSessionEnv(session);
    assert(Has(env, "WINEHUA_VULKAN_BACKEND=direct"));
    assert(winehua::ResolveProductGraphicsPolicy(winehua::D3dBackendKind::DxvkLegacy, &policy));
    assert(policy.guest.directVulkan && policy.vulkanDesktop);
    // A stale diagnostic environment cannot change the product transport or consumer.
    const auto removeProfile = [](std::vector<std::string>& values) {
        values.erase(std::remove_if(values.begin(), values.end(), [](const auto& value) {
            return value.rfind("WINEHUA_GRAPHICS_PROFILE=", 0) == 0;
        }), values.end());
        std::sort(values.begin(), values.end());
    };
    auto eglEnv = env;
    removeProfile(productEnv);
    removeProfile(eglEnv);
    assert(productEnv == eglEnv);
    setenv("WINEHUA_GRAPHICS_PROFILE", "product-vulkan", 1);
    winehua::SetProductDirectVulkanVerified(false);
    env = winehua::BuildSessionEnv(session);
    assert(Has(env, "WINEHUA_VULKAN_BACKEND=venus"));
    assert(Has(env, "WINEHUA_VK_PRECISE_MAP=0"));
    assert(Has(env, "DXVK_WINEHUA_PRECISE_SHADOW=1"));
    assert(Has(env, "DXVK_WINEHUA_FLUSH_DYNAMIC_MAPPED=1"));
    // A successful NativeBuffer driver probe does not provide Xlib WSI.
    // Check both the desktop policy and the real child environment, including
    // stale per-app Direct overrides; switching back must retain the probe.
    winehua::SetProductDirectVulkanVerified(true);
    winehua::SetProductDirectPresentationSupported(false);
    assert(winehua::IsProductDirectVulkanVerified());
    for (const auto backend : {winehua::D3dBackendKind::DxvkLegacy,
                               winehua::D3dBackendKind::DxvkModern26}) {
        assert(winehua::ResolveProductGraphicsPolicy(backend, &policy));
        assert(!policy.guest.directVulkan && !policy.vulkanDesktop);
        session.d3dBackend = backend == winehua::D3dBackendKind::DxvkLegacy
            ? "dxvk_legacy" : "dxvk_modern_2_6";
        session.extraEnv = {"WINEHUA_VULKAN_BACKEND=direct"};
        env = winehua::BuildSessionEnv(session);
        assert(Has(env, "WINEHUA_VULKAN_BACKEND=venus"));
        assert(!Has(env, "WINEHUA_VULKAN_BACKEND=direct"));
        assert(Has(env, "VN_WINEHUA_STRONG_RING_BARRIER=1"));
    }
    assert(winehua::ResolveProductGraphicsPolicy(winehua::D3dBackendKind::WineD3d, &policy));
    assert(policy.route == winehua::kProductVirglRoute && !policy.guest.directVulkan);
    winehua::SetProductDirectPresentationSupported(true);
    assert(winehua::ResolveProductGraphicsPolicy(winehua::D3dBackendKind::DxvkLegacy, &policy));
    assert(policy.guest.directVulkan && policy.vulkanDesktop);
    session.d3dBackend = "vkd3d_limited_500k";
    env = winehua::BuildSessionEnv(session);
    assert(Has(env, "WINEHUA_D3D_BACKEND=vkd3d_limited_500k"));
    assert(Has(env, "WINEHUA_DXVK_BACKEND_FOR_TEST=dxvk_modern_2_6"));
    assert(Has(env, "WINEHUA_VULKAN_BACKEND=venus"));
    assert(Has(env, "VN_WINEHUA_DIRECT_FENCE_WAIT=1"));
    session.d3dBackend = "vkd3d_limited_500k_direct";
    env = winehua::BuildSessionEnv(session);
    assert(Has(env, "WINEHUA_D3D_BACKEND=vkd3d_limited_500k"));
    assert(Has(env, "WINEHUA_VULKAN_BACKEND=direct"));
    assert(Has(env, "WINEHUA_VK_PRECISE_MAP=0"));
    assert(winehua::ResolveProductGraphicsPolicy(winehua::D3dBackendKind::Vkd3dLimited500kDirect, &policy));
    assert(policy.vulkanDesktop);
    winehua::SetProductDirectPresentationSupported(false);
    env = winehua::BuildSessionEnv(session);
    assert(Has(env, "WINEHUA_VULKAN_BACKEND=venus"));
    assert(Has(env, "VN_WINEHUA_DIRECT_FENCE_WAIT=1"));
    winehua::SetProductDirectPresentationSupported(true);
    winehua::SetProductDirectVulkanVerified(false);
    env = winehua::BuildSessionEnv(session);
    assert(Has(env, "WINEHUA_VULKAN_BACKEND=venus"));
    std::cout << "PASS: automatic Direct, protected mapping, X11 presentation capability and Venus fallback\n";
}
