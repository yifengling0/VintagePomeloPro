"""Exercise the patched Wine load-order decision with controlled driver and process inputs."""
import argparse
from pathlib import Path
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[1]
PATCH = ROOT / "patches/wine/0102-ntdll-direct-arm64ec-steam-overlay.patch"
parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument("--wine-src", type=Path, default=ROOT / "thirdparty/wine-valve")
args = parser.parse_args()

with tempfile.TemporaryDirectory() as tmp:
    work = Path(tmp)
    name = Path("dlls/ntdll/unix/loadorder.c")
    (work / name).parent.mkdir(parents=True)
    (work / name).write_bytes((args.wine_src / name).read_bytes())
    command = ["patch", "--batch", "--force", "--silent", "-p1", "-i", str(PATCH)]
    applied = subprocess.run(command + ["--dry-run", "-R"], cwd=work, capture_output=True)
    if applied.returncode:
        subprocess.run(command, cwd=work, check=True)
    code = (work / name).read_text()
    start = code.index("    /* first explicit module name */", code.index("enum loadorder get_load_order("))
    end = code.index("    free( module );", start)
    decision = code[start:end]
    unit = r'''
#include <cassert>
#include <cstdlib>
#include <cstring>
#include <cwctype>
#include <string>
// Select the target macros only around Wine code, after including host headers.
#undef __OHOS__
#undef __aarch64__
#if TEST_OHOS
#define __OHOS__ 1
#endif
#if TEST_ARM64
#define __aarch64__ 1
#endif

enum loadorder { LO_INVALID, LO_NATIVE, LO_NATIVE_BUILTIN, LO_DEFAULT, LO_DISABLED };
static bool hybrid;
static std::u16string override_name;
[[maybe_unused]] static bool is_arm64ec() { return hybrid; }

static int wcsicmp(const char16_t *a, const char16_t *b) {
    while (*a && towlower(*a) == towlower(*b)) {
        ++a;
        ++b;
    }
    return towlower(*a) - towlower(*b);
}

static loadorder get_load_order_value(int, int, const char16_t *name) {
    return !override_name.empty() && !wcsicmp(override_name.c_str(), name) ? LO_NATIVE : LO_INVALID;
}

#define TRACE(...)
#define WARN(...)
static loadorder decide(std::u16string path) {
    // Wine has removed the extension and reserved one WCHAR for wildcard lookup.
    std::u16string storage = u" " + path;
    char16_t *module = storage.data();
    size_t sep = path.find_last_of(u'\\');
    char16_t *basename = sep == path.npos ? module + 1 : module + 2 + sep;
    bool main_exe_loaded = true;
    int std_key = 0, app_key = 0;
    loadorder ret = LO_INVALID;
'''
    unit += decision + "    return ret;\n}\n"
    unit += r'''
int main() {
    const auto full = u"Z:\\Steam\\GameOverlayRenderer64";
    setenv("WINEHUA_D3D_BACKEND", "dxvk_legacy", 1);
    setenv("WINEHUA_VULKAN_BACKEND", "direct", 1);
    hybrid = true;
    const auto expected = TEST_OHOS && TEST_ARM64 ? LO_DISABLED : LO_DEFAULT;
    assert(decide(full) == expected);
    assert(decide(u"GAMEOVERLAYRENDERER64") == expected);
    for (auto name : {u"d3d11", u"gameoverlayrenderer", u"steamclient64"})
        assert(decide(name) == LO_DEFAULT);
    for (auto name : {full, u"*gameoverlayrenderer64", u"gameoverlayrenderer64"}) {
        override_name = name;
        assert(decide(full) == LO_NATIVE);
    }
    override_name.clear();
    hybrid = false;
    assert(decide(full) == LO_DEFAULT);
    hybrid = true;
    for (auto backend : {"dxvk_modern_2_6", "dxvk_legacy_d3d9", "vkd3d_limited_500k",
                         "vkd3d_limited_500k_direct", "wined3d_zink"}) {
        setenv("WINEHUA_D3D_BACKEND", backend, 1);
        assert(decide(full) == LO_DEFAULT);
    }
    setenv("WINEHUA_D3D_BACKEND", "dxvk_legacy", 1);
    setenv("WINEHUA_VULKAN_BACKEND", "venus", 1);
    assert(decide(full) == LO_DEFAULT);
    unsetenv("WINEHUA_VULKAN_BACKEND");
    assert(decide(full) == LO_DEFAULT);
    setenv("WINEHUA_VULKAN_BACKEND", "direct", 1);
    unsetenv("WINEHUA_D3D_BACKEND");
    assert(decide(full) == LO_DEFAULT);
}
'''
    (work / "test.cpp").write_text(unit)
    for ohos, arm64 in ((0, 0), (0, 1), (1, 0), (1, 1)):
        subprocess.run(["c++", "-std=c++17", "-Wall", "-Werror", f"-DTEST_OHOS={ohos}",
                        f"-DTEST_ARM64={arm64}", "test.cpp", "-o", "check"], cwd=work, check=True)
        subprocess.run([work / "check"], check=True)
    print("PASS Wine default and explicit Steam overlay load orders across platforms and backends")
