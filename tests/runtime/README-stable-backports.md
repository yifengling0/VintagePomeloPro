# 稳定版回移的回归测试

从仓库根目录运行。宿主测试需要一份按 `scripts/build_wine.sh` 完整重放补丁的 Wine 源树。`wine_stable_backports_test.py` 提取其中的 WinMM、GDI 和 WineGStreamer 函数，用模拟设备和字体测试逻辑。手柄实体重连、游戏内缺字及视频播放仍需要分别验证。

```sh
python3 host_tests/wine_stable_backports_test.py --wine-src "$WINE_SRC"
python3 host_tests/wine_font_compat_test.py --wine-src "$WINE_SRC"
python3 host_tests/fex_overlay_replay_test.py --source "$FEX_SRC"
FEX_SRC="$FEX_SRC" python3 host_tests/fex_wow64_synthetic_return_test.py
```

WoW64 返回值测试在 x86-64 Linux 上从 FEX 仓库的锁定提交提取调用处理函数，分别编译应用返回值补丁前后的代码。UnixCall 和系统调用各对照六种 NTSTATUS 位模式，检查高 32 位、返回地址、栈指针和锁配对。可设置 `FEX_TEST_SANITIZERS=undefined UBSAN_OPTIONS=halt_on_error=1` 复测。该测试不执行真机 JIT。

## 真机探针

以下命令需要 llvm-mingw 和带 libx264 的 FFmpeg。`OUT` 指向独立的测试目录。视频为无声黑帧，只测读取及退出。

```sh
set -eu
: "${OUT:?set OUT to the probe directory}"
mkdir -p "$OUT"
for bits in 32 64; do
    if [ "$bits" = 32 ]; then cc=i686-w64-mingw32-clang; else cc=x86_64-w64-mingw32-clang; fi
    "$cc" -O2 tests/runtime/stable_runtime_probe.c -lgdi32 -lwinmm -lbcrypt -o "$OUT/stable$bits.exe"
    "$cc" -O2 tests/runtime/amstream_flush_probe.c -lole32 -lamstrmid -lstrmiids -luuid -o "$OUT/flush$bits.exe"
    "$cc" -O2 tests/runtime/mf_source_lifecycle_probe.c -lmfplat -lmf -lmfreadwrite -lmfuuid -lole32 -luuid -o "$OUT/mf$bits.exe"
done
i686-w64-mingw32-clang -O2 -Wl,--large-address-aware tests/runtime/stable_runtime_probe.c -lgdi32 -lwinmm -lbcrypt -o "$OUT/laa32.exe"
ffmpeg -nostdin -n -f lavfi -i color=black:s=64x64:r=4:d=1 -map 0:v -map 0:v -c:v libx264 -g 2 -an -movflags +faststart "$OUT/sample.mp4"
ffmpeg -nostdin -n -f lavfi -i color=black:s=64x64:r=4:d=1 -c:v libx264 -g 1 -an "$OUT/sample.avi"
```

在旧柚 Pro 中通过独立测试卡运行，工作目录为探针所在目录。以同一设备、同一配置分别运行对照包和候选包，记录各进程退出码、原始输出和加载模块哈希。

- `stable32.exe`、`laa32.exe`、`stable64.exe` 分别记录 CPU 拓扑、尝试高地址分配、8 个线程共 1024 次系统调用、模块 SHA-256、绘制和两个手柄槽位。退出码只反映线程和绘制基本检查。按包成员核对哈希，按实际设备解释槽位、高地址和 CPU 结果。
- `stable32.exe sample.mp4`、`stable64.exe sample.mp4` 各有 12 次成功创建和重复关闭、8 次跳转、4 次截断。候选包检查进程退出码为零，并核对截断时每次返回 `c0000001`。出现 `c0000005` 判为失败，即使进程继续执行。
- `mf32.exe`、`mf64.exe` 只接受由 mfsrcsnk 提供并加载 winedmo 的源。各完成三次读取四帧到结尾、三次读取一帧后清空。检查媒体源生命周期，不测解码或声音。
- `flush32.exe`、`flush64.exe` 在 DirectDraw 流上等待两个取样线程阻塞。三轮 BeginFlush 均应在 Decommit 之前唤醒两个线程，返回 `VFW_E_NOT_COMMITTED`。超时后通过 Decommit 释放旧实现的等待线程。
- `fex_checkcall_bounds.S` 用于允许本机 ELF 执行的 AArch64 环境。按文件开头的说明附加目标源码中的 CheckCall 函数。修复前预期退出值 196，修复后预期为 0。无法执行的设备须单独记录。
