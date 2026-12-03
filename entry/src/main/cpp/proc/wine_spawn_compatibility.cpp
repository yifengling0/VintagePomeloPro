#include "wine_spawn_compatibility.h"
#include "program_compat.h"
#include "wine_image_policy.h"
#include "graphics/graphics_profile.h"
#include "wine/wine_env.h"
#include "wine/wine_constants.h"
#include <cstdlib>
#include <map>
#include <mutex>
#include <sys/stat.h>
#include <unistd.h>

namespace winehua::spawn {
namespace {
std::mutex steamGameOpenGLMutex;
std::map<std::string, bool> steamGameOpenGLDirectories;

struct OpenGLOverride {
    const char* key;
    const char* value;
    const char* inheritedKey;
};

constexpr OpenGLOverride steamOpenGLOverrides[] = {
    { "MESA_GL_VERSION_OVERRIDE", "3.3FC", "WINEHUA_STEAM_PREVIOUS_GL_VERSION" },
    { "MESA_GLSL_VERSION_OVERRIDE", "330", "WINEHUA_STEAM_PREVIOUS_GLSL_VERSION" },
};

constexpr std::string_view directEnvPrefix = "WINEHUA_BEFORE_FRESH_VENUS_";

void ApplyFreshVenusEnvironment(Request& request, const std::vector<std::string>& overrides) {
    for (const auto& value : overrides) {
        const auto separator = value.find('=');
        const auto key = value.substr(0, separator + 1);
        auto& env = request.env;
        const auto original = std::find_if(env.rbegin(), env.rend(), [&](const auto& line) {
            return line.rfind(key, 0) == 0;
        });
        if (original != env.rend() && *original == value) continue;
        // Preserve empty values and absent values separately. Wine's following
        // CreateProcess request carries this Unix environment through launchers.
        const std::string saved = original == env.rend() ? "0" : "1" + original->substr(separator + 1);
        UpsertEnvLine(env, std::string(directEnvPrefix) + key + saved);
        UpsertEnvLine(env, value);
    }
}

bool RestoreDirectEnvironment(Request& request) {
    if (ImageEnvironment(request, "WINEHUA_BEFORE_FRESH_VENUS_WINEHUA_VULKAN_BACKEND") != "1direct" ||
        ImageEnvironment(request, "WINEHUA_VULKAN_BACKEND") != "venus")
        return false;
    // CEF is part of Steam's client UI. Retain the client's graphics route
    // for its subprocesses so its dialogs and renderer share that contract.
    if (ProcessImageName(ProcessPath(request)) == "steamwebhelper.exe")
        return false;

    auto& env = request.env;
    std::vector<std::string> saved;
    for (const auto& line : env)
        if (line.rfind(directEnvPrefix, 0) == 0) saved.push_back(line);
    for (const auto& line : saved) {
        const auto separator = line.find('=');
        RemoveEnvLine(env, line.substr(0, separator));
        if (separator == std::string::npos || separator <= directEnvPrefix.size()) continue;
        const auto key = line.substr(directEnvPrefix.size(), separator - directEnvPrefix.size());
        const auto value = line.substr(separator + 1);
        if (value == "0")
            RemoveEnvLine(env, key);
        else if (!value.empty() && value.front() == '1')
            UpsertEnvLine(env, key + '=' + value.substr(1));
    }
    return true;
}

std::string CanonicalPath(const std::string& path) {
    if (path.empty() || path.front() != '/') return {};
    char* resolved = realpath(path.c_str(), nullptr);
    if (!resolved) return {};
    std::string result(resolved);
    free(resolved);
    return result;
}

void RestoreInheritedOpenGL(Request& request, const OpenGLOverride& override) {
    const std::string saved = ImageEnvironment(request, override.inheritedKey);
    if (saved.empty()) return;
    const std::string originalPrefix = std::string(override.key) + '=';
    const std::string inheritedPrefix = std::string(override.inheritedKey) + '=';
    auto& env = request.env;
    env.erase(std::remove_if(env.begin(), env.end(), [&](const std::string& line) {
        return line.rfind(originalPrefix, 0) == 0 || line.rfind(inheritedPrefix, 0) == 0;
    }), env.end());
    if (saved.front() == '1') env.push_back(originalPrefix + saved.substr(1));
}

bool SteamGameOpenGL33Enabled(const Request& request) {
    std::lock_guard<std::mutex> lock(steamGameOpenGLMutex);
    if (steamGameOpenGLDirectories.empty()) return false;
    const std::string image = CanonicalPath(WineImageNativePath(request));
    const auto slash = image.find_last_of('/');
    if (slash == std::string::npos) return false;
    const auto name = ProcessImageName(image);
    if (name.size() < 4 || name.compare(name.size() - 4, 4, ".exe") ||
        name == "steam.exe" || name == "steamwebhelper.exe") return false;
    // Prefer the closest owner, including games that have opted out.
    for (auto parent = slash; parent > 0; parent = image.rfind('/', parent - 1)) {
        const auto entry = steamGameOpenGLDirectories.find(image.substr(0, parent));
        if (entry != steamGameOpenGLDirectories.end()) return entry->second;
    }
    return false;
}
} // namespace

void SetSteamGameOpenGLSettings(const std::vector<SteamGameOpenGLSetting>& settings) {
    std::map<std::string, bool> directories;
    if (std::any_of(settings.begin(), settings.end(), [](const auto& setting) { return setting.enabled; })) {
        for (const auto& setting : settings) {
            const std::string path = CanonicalPath(setting.directory);
            struct stat st{};
            if (path.size() <= 1 || stat(path.c_str(), &st) || !S_ISDIR(st.st_mode)) continue;
            const auto [entry, inserted] = directories.emplace(path, setting.enabled);
            if (!inserted) entry->second = entry->second && setting.enabled;
        }
    }
    std::lock_guard<std::mutex> lock(steamGameOpenGLMutex);
    steamGameOpenGLDirectories.swap(directories);
}

bool ApplySteamGameOpenGLSetting(Request& request) {
    // Wine forwards the creator's Unix environment. Restore its previous
    // values before resolving the new image, even if the setting was removed.
    for (const auto& override : steamOpenGLOverrides) RestoreInheritedOpenGL(request, override);
    if (!SteamGameOpenGL33Enabled(request)) return false;
    for (const auto& override : steamOpenGLOverrides) {
        const std::string prefix = std::string(override.key) + '=';
        const auto original = std::find_if(request.env.rbegin(), request.env.rend(),
            [&](const std::string& line) { return line.rfind(prefix, 0) == 0; });
        const std::string saved = original == request.env.rend() ? "0" : "1" + original->substr(prefix.size());
        UpsertEnvLine(request.env, std::string(override.inheritedKey) + '=' + saved);
        UpsertEnvLine(request.env, prefix + override.value);
    }
    return true;
}

FreshWineGraphics ConfigureFreshWineGraphics(Request& request, bool fresh, bool createIpc) {
    if (!fresh && createIpc && RestoreDirectEnvironment(request))
        return FreshWineGraphics::DirectRestored;
    if (!fresh || ImageEnvironment(request, "WINEHUA_VULKAN_BACKEND") != "direct")
        return FreshWineGraphics::Unchanged;
    const std::string icd = request.bin + "/guest_vulkan/share/vulkan/icd.d/venus_icd."
        WINE_WINE_ARCH ".json";
    if (access(icd.c_str(), R_OK) != 0) return FreshWineGraphics::MissingRuntime;
    // Opt-in A/B for the validated legacy DXVK range-publication contract.
    // HOST_COHERENT clients without these explicit upload hooks still need
    // the whole-map fallback. Capture the request before Venus policy rebuilds it.
    const bool preciseMaps =
        ImageEnvironment(request, "WINEHUA_FRESH_VENUS_PRECISE_MAP") == "1" &&
        ImageEnvironment(request, "WINEHUA_D3D_BACKEND") == "dxvk_legacy" &&
        ImageEnvironment(request, "DXVK_WINEHUA_PRECISE_SHADOW") == "1" &&
        ImageEnvironment(request, "DXVK_WINEHUA_FLUSH_DYNAMIC_MAPPED") == "1";
    // Preserve the route while observing the existing rate-limited ring
    // counters. LAB observation profiles may otherwise rebuild that route.
    const bool ringPerf =
        ImageEnvironment(request, "WINEHUA_FRESH_VENUS_PERF_SUMMARY") == "1";
    std::vector<std::string> environment;
    // Start NCP has a clean low address space but no verified native Vulkan
    // driver/producer IPC. Keep GPU work in the existing renderer process.
    AppendVulkanRuntimeEnv(environment, request.bin);
    std::vector<std::string> venus;
    if (winehua::BuildVenusGuestGraphicsEnvironment(
            winehua::ParseD3dBackend(ImageEnvironment(request, "WINEHUA_D3D_BACKEND")), &venus))
        for (const auto& value : venus) UpsertEnvLine(environment, value);
    UpsertEnvLine(environment, "WINEHUA_VULKAN_BACKEND=venus");
    UpsertEnvLine(environment, preciseMaps ? "WINEHUA_VK_PRECISE_MAP=1"
                                         : "WINEHUA_VK_PRECISE_MAP=0");
    UpsertEnvLine(environment, ringPerf ? "VN_WINEHUA_PERF_SUMMARY=1"
                                      : "VN_WINEHUA_PERF_SUMMARY=0");
    UpsertEnvLine(environment, "WINEHUA_PRESENT_BACKEND=venus_broker_present");
    UpsertEnvLine(environment, "WINEHUA_VULKAN_PRESENT=1");
    ApplyFreshVenusEnvironment(request, environment);
    return FreshWineGraphics::Venus;
}
}
