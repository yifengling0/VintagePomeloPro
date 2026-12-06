# 特殊设备 1/4 屏幕异常与外接鼠标失灵回归 —— 根因分析与修复方案评审稿

- **日期**：2026-12-06
- **代码基线**：`VintagePomeloPro` 分支 `main` HEAD `63736409`（含鼠标/光标改动提交 `49cf8f73` 与 2.2.0 全屏光标裁切提交 `56dc337f`）
- **排查范围**：ArkTS 窗口与显示策略、输入路由与焦点状态机、C++ Wayland/EGL/DirectDesktop/DirectVulkan/Gamescope 合成链路、X11 显示路线、Wine 补丁（`0057`/`0098`/`0101`/`0103`）
- **文档目的**：完整梳理近期反馈的两类问题及折叠屏（Folds）/平板（桌面与多窗口融合）的关联隐患，供专家评审确认根因与关键策略取舍后再实施修改。

---

## 0. 问题总览（按优先级）

| 编号 | 类别 | 严重度 | 影响设备/场景 | 一句话根因 |
| :--- | :--- | :--- | :--- | :--- |
| **B1** | 外接鼠标 | **P0 主因** | **全平台（PC / 平板 / 折叠屏）所有 3D/FPS/DirectInput/锁光标游戏** | `49cf8f73` 将默认光标模式改为 `'show'`，使 `setHostCursorForcedVisible(true)` 永久禁用 `OH_WindowManager_LockCursor`，并叠加 `skipEnter` 未校验真实锁定态 |
| **B2** | 外接鼠标 | **P0 必现** | **平板多窗口 / 融合模式（`FusionWindowManager`）全部应用与游戏** | `startFusionSubWindow()` 未调用 `noteAbilityForeground()`，导致 `WineWindow.ets:387` 焦点守卫丢弃 **100%** 的 `MouseAction.Move` |
| **B3** | 外接鼠标 | **P0 高发** | 独立窗口切后台切回、平板/折叠屏分屏或弹窗失焦 | `WineWindowAbility.onBackground()` 写入 `inactivePointerWindows` 但 `onForeground()` 未清理；`DesktopAbility`/`EntryAbility`/`DesktopLayer` 失焦后 `Move` 被拦截且按键缓存未复位 |
| **B4** | 外接鼠标 | **P1 高发** | 冷启动直启游戏 / Steam 游戏 / 较慢设备 | `MarkDesktopShellProcesses()` 将桌面根首帧到达时所有运行中进程标为 `desktopShell=true`，导致 `pointer_extras.cpp:112` 永久拒发游戏的 `zwp_locked_pointer_v1.locked` |
| **B5** | 外接鼠标 | **P2 边缘** | 平板/折叠屏蓝牙或 OTG 外接鼠标 + 触控混用 | `InputEventGate` 在触屏后 320ms 内过滤 `UNKNOWN` 来源鼠标；`DesktopAbility` 失焦隐藏 `InputOverlay` 引起鼠标分发链路切换 |
| **A1-1** | 1/4 屏幕 | **P0 主因** | 高 DPI 平板/折叠屏/2in1 上走 SHM/GL-readback 的 DPI-unaware 游戏 | `BlitSubsurface` 全屏路径调用 `DisplaySizeAfterViewportClamped`（`min(vpDst, bufW)`）把 2× 放大强行截断回 1/2×1/2；非全屏及独立窗口 `BlitWindowSubsurface` 同样缺少放大 |
| **A1-2** | 1/4 屏幕 | **P0 主因** | EGL `DirectDesktopCompositor`（平板/PC 多窗口融合、Direct Vulkan 关闭或回落机型） | `GetDirectDesktopLayout()` 三处 `ComputeDirectViewport` 漏掉了 Direct Vulkan 路径已有的 `client->directWidth/directHeight` 回退，原生 Vulkan 逻辑尺寸 swapchain 缩在左上角 1/4（多窗口回退分支还会直接拒帧黑屏） |
| **A1-3** | 1/4 屏幕 | **P1 中高** | 无边框伪全屏 DPI-unaware 游戏、Direct Vulkan / ZeroCopy protocol-only 层 | 未覆盖物理屏导致未标 `fullscreen`；`mainCanvas` 门控 `image.w >= state->Width()` 漏记尺寸；`ZcBridge` protocol-only 退回 `fallbackWidth` |
| **A1-4** | 1/4 屏幕 | **P1 中高** | 普通模式平板（默认嵌入浮窗桌面 `FLOATING`） | `FLOATING` 下 `compactDesktop=false` 不限制 DPI 上限（直奔 192~288+），放大触发 A1 1/4 屏路径，与 `FULLSCREEN` 策略分裂 |
| **A1-5** | 1/4 屏幕 | **P2 已知** | X11 显示路线虚拟桌面 | `0098` 注释明确遗留 X11 虚拟桌面呈现层 2× viewport 未闭环（非 CDS 窗口不放大） |
| **A2-1** | 折叠屏/平板 | **P0 主因** | **折叠屏（Mate X5/X6/XT、Pura X 等展开态）** | 折叠屏 `deviceType === 'phone'`，展开内屏自然宽高 `width < height`（如 `2240×2496`），被 `syncOutputSize` 当竖屏过渡态拒收、被 `prepareOutputForOrientation` 强行对调宽高、`waitForRequestedOrientation` 超时 1.6s |
| **A2-2** | 折叠屏/平板 | **P0 高发** | 折叠屏折/展切换、平板旋转/分屏/浮窗扩全屏 | 全仓无 `foldStatusChange`/`foldDisplayModeChange` 监听；`display.on('change')` 对非托管模式空转；`FLOATING` 模式 `DesktopLayer` 跳过 `syncOutputSize`，平板扩全屏也不更新输出尺寸 |
| **A2-3** | 折叠屏/特殊屏 | **P1 边界** | Vulkan 桌面驱动返回 `UINT32_MAX` 或 `ROTATE_90/270`、浮窗缩略框启动 | `DirectVulkanContext::InitializeOutput` 遇 `UINT32_MAX` 硬编码回落 `320×240` 且 `Recreate()` 未传入 `expectedW/H`；强制 `IDENTITY` `preTransform`；`Index.ets` 以 `248/320vp` 缩略框首建 XComponent |

---

## 一、特殊设备（折叠屏 / 平板 / 高 DPI）1/4 屏幕与分辨率异常

### 背景机理：高 DPI 虚拟化在 Wine 与合成器间的契约

在 `patches/wine/0098-wine-desktop-display-dpi.patch`（`#L152-L185`）中：
- 宿主按设备密度下发 `WINEHUA_LOGPIXELS`（高分平板/折叠屏常为 `192`、`240` 或 `288` DPI），同时 `winewayland.drv` 强制 **`conf->scale = 1.0`**，即 Wayland surface 坐标统一使用**物理像素**。
- 对于 **DPI-unaware 老游戏**，Win32 API 返回 96 DPI 逻辑尺寸，游戏创建的 swapchain / GL readback / SHM 缓冲区宽高仅为物理桌面的 **1/2 × 1/2（面积恰好 1/4）**（3× 屏下为 1/9）。
- Wine 预期合成器根据 `wp_viewport.set_destination(physW, physH)` 或 `winehua_toplevel.set_direct_drawable(..., directW, directH)` 将逻辑缓冲区拉伸铺满物理客户区。

只要渲染链路中任意一环**未执行该放大或反向截断回 buffer 尺寸**，画面就会稳定落在**左上角 1/4 区域**。

---

### A1-1. SHM / GL-readback 子表面合成被 `Clamped` 强行截断回 1/2 × 1/2

- **代码证据**：
  - `entry/src/main/cpp/compositor/frame/geometry.h:82-89`
    ```cpp
    inline int DisplaySizeAfterViewport(int32_t vpDst, int fallback) {
        return vpDst > 0 ? vpDst : fallback;
    }
    inline int DisplaySizeAfterViewportClamped(int32_t vpDst, int fallback) {
        return vpDst > 0 ? std::min(vpDst, fallback) : fallback;
    }
    ```
  - `entry/src/main/cpp/compositor/frame/frame_pipeline.cpp:921-936`（全屏分支）及 `:591-600`（damage 计算）：
    ```cpp
    if (plan.hasFullscreen && layer.toplevelId == plan.fullscreenId) {
        const int layerDispW = DisplaySizeAfterViewportClamped(bs.vpDstW, bs.w);
        const int layerDispH = DisplaySizeAfterViewportClamped(bs.vpDstH, bs.h);
        FitMapLayerRect(plan.transform, layerX - plan.fullscreenX, layerY - plan.fullscreenY,
                        layerDispW, layerDispH, layerDstX, layerDstY, layerDstW, layerDstH);
        BlitScaled(composited.data(), plan.rootW, plan.rootH,
                   bs.pixels->data(), bs.w, layerDispW, layerDispH,
                   layerDstX, layerDstY, layerDstW, layerDstH, ...);
    }
    ```
  - `entry/src/main/cpp/compositor/frame/frame_pipeline.cpp:407-413`（DirectPass 捷径拒绝 `vpDstW != sl.w`）
  - `entry/src/main/cpp/compositor/frame/frame_pipeline.cpp:937-961`（非全屏分支仅支持 `bs.vpDstW < copyW` 裁剪，不支持放大）
  - `entry/src/main/cpp/compositor/frame/frame_pipeline.cpp:964-992`（`BlitWindowSubsurface` 多窗口独立渲染，完全未读取 `sl.vpDstW / sl.vpDstH`）

- **根因机理**：
  1. 当 DPI-unaware 游戏以 96 DPI 提交 `1280×800` SHM/GL-readback 缓冲，Wine 通过 `wp_viewport` 声明目标 `2560×1600` 时：
     - DirectPass 捷径因 `sl.vpDstW != sl.w` 放弃直传；
     - 进入 `BlitSubsurface` 全屏分支后，`DisplaySizeAfterViewportClamped(2560, 1280)` 被 `std::min` **强行夹回 `1280`**；
     - `plan.transform` 按物理全屏窗口 `2560×1600` 算出 `scale = 1.0`，最终把 `1280×800` 画到 `(0, 0, 1280, 800)` —— **严格左上角 1/4 屏**。
  2. 非全屏虚拟桌面窗口与多窗口模式（`BlitWindowSubsurface`）均按 buffer 1:1 逐行拷贝，同样不放大，直接缩在窗口左上角 1/4。

- **拟定修复方向**：
  - `BlitSubsurface` 全屏分支与 `ComputeDamageRectLocked`：区分**源裁剪尺寸**（不超过 `bs.w × bs.h`）与**目标显示尺寸**（使用 `DisplaySizeAfterViewport(bs.vpDstW, bs.w)`），让 `BlitScaled` 以 `(srcW=bs.w, srcH=bs.h)` 拉伸到 `FitMapLayerRect` 映射后的目标物理矩形。
  - 非全屏 `BlitSubsurface` 与 `BlitWindowSubsurface`：当 `vpDstW > bs.w` 或 `vpDstH > bs.h` 时走 `BlitScaled` 放大到 `(vpDstW, vpDstH)`，同时核对 `SubsurfaceLayer` 的 `vpSrc` / 裁剪边界。
  - 注意检查 `input_resolver.cpp` 全屏命中与 `DisplaySizeAfterViewportClamped` 的对称性，避免画面放大后点击坐标未同步对齐。

---

### A1-2. EGL `DirectDesktopCompositor` 的 `GetDirectDesktopLayout()` 缺失 `directWidth/directHeight` 兜底

- **代码证据**：
  - **Direct Vulkan 路径（已有修复）** —— `entry/src/main/cpp/compositor/toplevel/desktop_compositor.cpp:530-539`：
    ```cpp
    auto viewport = client->directViewport;
    // A native Vulkan swapchain may use Win32 logical pixels under DPI
    // virtualization. Its declared Wayland client bounds are in desktop pixels.
    if (viewport.destinationW == -1 && viewport.destinationH == -1 &&
        client->directWidth > 0 && client->directHeight > 0) {
        viewport.destinationW = client->directWidth;
        viewport.destinationH = client->directHeight;
    }
    if (!ComputeDirectViewport(viewport, source.width, source.height,
                               image.w, image.h, image.sampling)) continue;
    ```
  - **EGL `DirectDesktopCompositor` 路径（漏改）** —— `entry/src/main/cpp/compositor/toplevel/desktop_compositor.cpp:801-868`：
    - 第 802 行（多窗口 `ownChild`）：`ComputeDirectViewport(client->directViewport, imageW, imageH, out.w, out.h, sampling)`
    - 第 821 行（多窗口 `drawable`）：`ComputeDirectViewport(drawable->directViewport, imageW, imageH, out.w, out.h, sampling)`
    - 第 867 行（桌面模式 `scope == 0`）：`ComputeDirectViewport(client->directViewport, imageW, imageH, out.w, out.h, sampling)`
    - **三处均未回退到 `directWidth / directHeight`！**
  - 此外第 830 行（多窗口整窗无独立 client 时）：
    ```cpp
    if (imageW != state->Width() || imageH != state->Height())
        return reject("managed_client_pending");
    ```
    当 `imageW/imageH` 为逻辑尺寸（1/2）而 `state->Width()/Height()` 为物理尺寸时，直接拒绝绘制导致黑屏。

- **根因机理**：
  - 任何走 EGL `DirectDesktopCompositor` 的场景——包括**所有平板/PC 多窗口融合模式**（独立 `EglRenderer` 始终使用 `DirectDesktopCompositor`）、未启用 Direct Vulkan 桌面合成的设备、以及 Gamescope 失败回落 EGL——只要原生 Vulkan/DXVK 游戏为 DPI-unaware 且 `directViewport.destinationW == -1`，`out.w/out.h` 就退回为 swapchain 逻辑宽高（1/2 × 1/2）。
  - 在 `DirectDesktopCompositor::Draw()`（`entry/src/main/cpp/direct/direct_desktop_compositor.cpp:344-355`）中，非全屏及所有多窗口模式不走 `layout.fullscreen` fit，直接按 `out.w × out.h` 画在**左上角 1/4**。

- **拟定修复方向**：
  - 抽取统一 helper（例如 `ResolveDirectClientViewport(const SurfaceData& client)`）在 `SnapshotGpuDesktopScene` 与 `GetDirectDesktopLayout` 三处共用，统一补齐 `destinationW == -1 && destinationH == -1` 时回退 `directWidth / directHeight` 的逻辑。
  - 核查多窗口 `ownToplevel` fallback（第 830 行）在 DPI 虚拟化整窗 swapchain 下的合法判定（避免误拒）。

---

### A1-3. 无边框伪全屏 DPI-unaware 游戏、`mainCanvas` 门控与 ZeroCopy protocol-only 缺口

- **代码证据**：
  - `entry/src/main/cpp/compositor/toplevel/desktop_compositor.cpp:546-553`：
    ```cpp
    const bool mainCanvas = image.x == 0 && image.y == 0 &&
        (!state || !state->HasFrame() ||
         (image.w >= state->Width() && image.h >= state->Height()));
    ```
  - `entry/src/main/cpp/compositor/toplevel/desktop_compositor.cpp:1009-1073`（`ComputeFullscreenFitLocked` / `GetGameClientRectLocked`）
  - `entry/src/main/cpp/compositor/frame/zc_bridge.cpp:328-336`（protocol-only ZC 子表面 `if (info.width <= 0) info.width = fallbackWidth;`）

- **根因机理**：
  1. 部分 DPI-unaware 游戏以**无边框窗口（Borderless）**覆盖它以为的“全屏”（实为 96 DPI 逻辑尺寸 `1280×800`）。如果 Wine 未将该窗口扩展为物理尺寸或未发 `xdg_toplevel.set_fullscreen`，合成器仅按窗口声明几何在物理桌面（`2560×1600`）左上角画出 1/4。
  2. 若游戏存在物理尺寸的父 SHM 帧（`state->HasFrame()` 为 `2560×1600`），而 Direct/ZC 客户端层因未设置物理 `directWidth`/`vpDst` 仍为逻辑 `1280×800`，`mainCanvas` 判定为 `false`，`directDesktopContentSizes_` 不会被写入；即使窗口标了 `fullscreen`，`ComputeFullscreenFitLocked` 退回用 `state->Width()` 计算 `scale = 1.0`，画面仍缩在左上角 1/4。
  3. ZeroCopy protocol-only 路径在无 SHM 提交、无 `vpDst` 时退回生产者缓冲尺寸 `fallbackWidth/Height`（逻辑 1/2），若父窗是物理尺寸也会只占 1/4。

- **拟定修复方向**：
  - 核查 Wine 侧 `0057-wayland-direct-drawable-identity.patch`（`wayland_surface.c:1413-1420`）中 `set_direct_drawable` 上报的 `client_rect` 在 DPI-unaware 窗口下是否恒为物理坐标（`MDT_RAW_DPI`）；若存在未覆盖情况（如无边框/子 HWND），确保 `directWidth/directHeight` 与父客户区物理口径一致。
  - 在 `ZcBridge` protocol-only 路径检查是否可优先使用 `parent->committed.contentRect` 或已声明的客户区物理尺寸兜底。

---

### A1-4. 平板 `FLOATING`（嵌入桌面）与 `FULLSCREEN` 的 DPI 策略分裂

- **代码证据**：
  - `entry/src/main/ets/service/WineWindowManager.ets:360-363`：
    ```ts
    const floating = this.isDesktopMode && settings.getGlobalSettings().desktopWindowMode === DesktopWindowMode.FLOATING;
    const compactDesktop = !settings.usesManagedWineWindows() && !floating;
    dpi = resolveWineDpi(current.densityPixels, geometry, compactDesktop);
    ```
  - `entry/src/main/ets/model/DisplayScalePolicy.ets:20-33`：
    `compactDesktop === true` 时会将 DPI 上限压到 `floor(96 * min(longEdge/1280, shortEdge/800))`；而 `compactDesktop === false` 时上限为 `480`。

- **根因机理**：
  - 普通平板（非 PC 模式）在默认 `FLOATING`（嵌入页内悬浮桌面）时 `compactDesktop = false`，高密度平板（`densityPixels = 2.0 ~ 3.25`）会直接拿到 `192 ~ 312` DPI，远高于 `FULLSCREEN` 模式；不仅导致桌面元素缩放与全屏模式不一致，还把平板上的所有 DPI-unaware 游戏直接推入 2×/3× 虚拟化，高概率命中 A1-1 / A1-2 / A1-3。

- **拟定修复方向**：
  - 评估平板/折叠屏在 `FLOATING` 与 `FULLSCREEN` 下是否应共用一致的 `compactDesktop` DPI 计算策略（仅 PC/2in1 托管模式免于 compact 限顶）。

---

### A1-5. X11 路线遗留 2× viewport 呈现问题

- **代码证据**：
  - `patches/wine/0098-wine-desktop-display-dpi.patch:53-54` 注释明确指出：`x11 虚拟桌面的 viewport 2× 是呈现层问题, 与这里的坐标域无关, 仍按 D 项单独收口。`
  - `entry/src/main/cpp/display/ohos_egl_import.c:1102-1121`、`entry/src/main/cpp/display/ohos_output.c:1899-1957` 仅按 `g_desktop_client` 矩形做全屏 fit 或按 X 客户区尺寸 `dest_size` 绘制。

- **说明**：如用户侧开启了 X11 显示路线 + 高 DPI，也会遇到类似 1/4 屏表现；评审时需明确本轮是否仅修 Wayland 主路线，还是同步评估 X11 路线。

---

### A2-1. 折叠屏展开内屏被误判为“竖屏过渡态”，尺寸被拒收并强行对调宽高

- **代码证据**：
  - `entry/src/main/ets/common/DeviceCapabilityPolicy.ets:83-85`：
    `isPhoneDevice()` 仅判断 `deviceInfo.deviceType === 'phone'` —— **鸿蒙大折叠/三折叠/阔折叠（Mate X5/X6/XT、Pura X 等）均返回 `'phone'`**。
  - `entry/src/main/ets/service/WineWindowManager.ets:433-443`（`syncOutputSize`）：
    ```ts
    if (DeviceCapabilityPolicy.isPhoneDevice() &&
      this.presentationMode === WinePresentationMode.DESKTOP) {
      const orientation = AppSettingsStore.getInstance().getGlobalSettings().desktopOrientation
        ?? ScreenOrientationSetting.SENSOR_LANDSCAPE;
      const wantsLandscape = orientation !== ScreenOrientationSetting.PORTRAIT;
      if (wantsLandscape ? widthPx < heightPx : heightPx < widthPx) {
        hilog.info(DOMAIN, TAG, '[MW] skip transient output ...');
        return false;
      }
    }
    ```
  - `entry/src/main/ets/service/WineWindowManager.ets:493-511`（`prepareOutputForOrientation`）：
    ```ts
    const isLandscape = width >= height;
    const wantsLandscape = setting !== ScreenOrientationSetting.PORTRAIT;
    if (wantsLandscape && !isLandscape) {
      const swapped = width; width = height; height = swapped;
    }
    ```
  - `entry/src/main/ets/common/DeviceCapabilityPolicy.ets:150-173`（`waitForRequestedOrientation`）：
    死等 `rect.width >= rect.height` 16 次（1.6s）直至超时。

- **根因机理**：
  - 主流大折叠展开内屏自然形态是**接近正方形且略偏高**（如 Mate X5/X6 `2224×2496` 或 `2240×2496`，**`width < height`**），在系统不做强旋的情况下窗口本身就是 `width < height`。
  - 默认 `desktopOrientation = SENSOR_LANDSCAPE`（`wantsLandscape = true`）：
    1. `syncOutputSize` 直接把真实展开内屏当成“手机还没转成横屏的瞬态”**`return false` 丢弃**；
    2. `prepareOutputForOrientation` 则把 `2240×2496` 强行翻转成 `2496×2240`（或者合盖启动时把 `1080×2400` 翻成 `2400×1080`），导致 Wine 输出分辨率与实际物理画布宽高比错配，游戏要么上下巨大黑边/严重缩小，要么分辨率枚举异常；
    3. 每次进桌面/扩全屏还要卡 `waitForRequestedOrientation` 1.6 秒超时。

- **拟定修复方向**：
  - 引入可折叠态判定（`display.isFoldable()` / `display.getFoldStatus()` 或近正方形比例判定，例如展开态短边/长边比 >= 0.75 或 `FOLD_STATUS_EXPANDED`）：
    - 展开方屏上不再把 `width < height` 视作非法竖屏过渡态拒收，也不盲目对调宽高；
    - `waitForRequestedOrientation` 在方屏/系统锁定自然方向时及时退出，不空等 1.6 秒。

---

### A2-2. 缺失折叠态切换监听，`display.on('change')` 与 `FLOATING` 模式均不同步新尺寸

- **代码证据**：
  - 全仓检索 `foldStatusChange` / `foldDisplayModeChange`：**0 处监听**。
  - `entry/src/main/ets/service/WineWindowManager.ets:374-395`：
    ```ts
    private displayChanged = (): void => this.refreshManagedDisplay();
    ...
    refreshManagedDisplay(): void {
      if (AppSettingsStore.getInstance().usesManagedWineWindows()) this.setOutputScalePercent(this.outputScalePercent);
    }
    ```
    对所有手机、折叠屏、普通模式平板（`usesManagedWineWindows() === false`），`display.on('change')` **完全是空操作**。
  - `entry/src/main/ets/components/DesktopLayer.ets:56-59`：
    ```ts
    if (AppSettingsStore.getInstance().getGlobalSettings().desktopWindowMode === DesktopWindowMode.FLOATING) {
      hilog.info(DOMAIN, 'LIFE', '[XComp] floating: skip root resize, letterbox full desktop');
      return;
    }
    ```
  - `entry/src/main/ets/pages/Index.ets:558-564`：
    `prepareFloatingFullscreen()` 仅在 `DeviceCapabilityPolicy.isPhoneDevice()` 时调用 `prepareOutputForOrientation()`，**平板进入嵌入全屏时完全不重算输出尺寸**。

- **根因机理**：
  - **折叠屏折/展切换**：用户在合盖外屏（如 `1080×2400`）或分屏启动引擎后展开内屏（`2240×2496`），或展开态合盖，Wayland `outputW/outputH` 和 `explorer` 桌面尺寸完全不更新，画面和游戏分辨率被锁死在旧屏尺寸上。
  - **平板旋转/分屏/浮窗**：平板以默认 `FLOATING` 模式运行，切屏/分屏/旋转后 `DesktopLayer` 跳过 `syncOutputSize`，且扩全屏不触发 `prepareOutputForOrientation`，同样造成桌面与游戏分辨率失配。

- **拟定修复方向**：
  - 监听 `display.on('foldStatusChange')` / `display.on('foldDisplayModeChange')`（容错 `try/catch` 兼容无此 API 机型），并在 `display.on('change')` 对非托管移动设备（折叠屏/平板）在屏幕尺寸/密度发生真实物理变化时同步更新 `outputW/H`。
  - 在 `Index.ets` 的 `FLOATING` 扩全屏完成态（而非动画中/缩略态）及平板窗口 `windowSizeChange` 时，按实际可见全屏画布同步 `syncOutputSize`（仅跳过缩略态与动画态，避免误把 `320vp` 缩略框当桌面分辨率）。

---

### A2-3. Direct Vulkan `UINT32_MAX → 320×240` 回落、`preTransform = IDENTITY` 与缩略框首建隐患

- **代码证据**：
  - `entry/src/main/cpp/direct/direct_vulkan_context.cpp:255-261`：
    ```cpp
    outputExtent_ = caps.currentExtent;
    if (outputExtent_.width == UINT32_MAX) {
        outputExtent_.width = std::clamp(320u, caps.minImageExtent.width, caps.maxImageExtent.width);
        outputExtent_.height = std::clamp(240u, caps.minImageExtent.height, caps.maxImageExtent.height);
    }
    ```
  - `entry/src/main/cpp/direct/direct_vulkan_desktop_compositor.cpp:323-328` 与 `:825-835`：
    `Render()` 检测到 `capabilities.currentExtent` 为 `UINT32_MAX` 时用 `{expectedW, expectedH}` 判不等并调 `Recreate()`，但 `Recreate()` 调用 `g.RecreateOutput()` **没有传入 `expectedW/expectedH`**，重新落入 `320×240`！
  - `entry/src/main/cpp/direct/direct_vulkan_context.cpp:284-286`：
    当 `config_.identityOutput == true` 时强制 `swapInfo.preTransform = VK_SURFACE_TRANSFORM_IDENTITY_BIT_KHR`（忽略 `caps.currentTransform`）。在部分折叠屏/旋屏驱动报告 `ROTATE_90/270` 时，`caps.currentExtent` 与渲染目标方向可能不匹配或持续触发 `VK_SUBOPTIMAL_KHR` 重建。
  - `entry/src/main/ets/pages/Index.ets:160-161`：嵌入悬浮桌面初始渲染在 `248vp`/`320vp` 缩略框中创建 XComponent，展开至全屏依赖 `onSurfaceChanged` + swapchain 重建收敛；若驱动层对 `expectW_/expectH_` 响应滞后，容易出现小画面残留。

- **拟定修复方向**：
  - 给 `DirectVulkanContext::InitializeOutput(uint32_t expectedW, uint32_t expectedH)` / `RecreateOutput(uint32_t expectedW, uint32_t expectedH)` 传入宿主期望尺寸，消除 `UINT32_MAX` 退回 `320×240` 的死循环风险。
  - 在 `Recreate()` 和首次日志中打印 `caps.currentTransform` 与 `caps.currentExtent` 对比 `expectedW×expectedH`，确认真机折叠屏驱动行为，必要时适配旋转变换或仅在 `currentExtent` 与 `expected` 不一致时校准。

---

## 二、近期鼠标改动导致部分游戏外接鼠标不能操作

逐行核查 `49cf8f73` 的全部输入改动及相邻路径，定位到以下 5 处明确根因：

### B1. 系统光标默认改为 `'show'` 意外彻底禁用了 `OH_WindowManager_LockCursor`（核心主因）

- **引入来源**：commit `49cf8f73`
- **代码证据**：
  - `entry/src/main/ets/model/AppModels.ets:1330` & `entry/src/main/ets/service/WineWindowManager.ets:95`：将 `hostCursorMode` 默认值从 `'auto'` 改为 `'show'`。
  - `entry/src/main/ets/service/WineWindowManager.ets:2118-2123`：
    ```ts
    const forceHostCursor = this.hostCursorMode === 'show' || this.hostCursorMenuOpen ||
      this.gamePointerPanelOpen || !activeHost;
    if (forceHostCursor !== this.nativeHostCursorForcedVisible) {
      this.nativeHostCursorForcedVisible = forceHostCursor;
      try { testNapi.setHostCursorForcedVisible(forceHostCursor); } catch (_) {}
    }
    ```
  - `entry/src/main/cpp/input/pointer_extras.cpp:390-397` & `:445-446`：
    ```cpp
    void PointerExtras::SetHostCursorForcedVisible(bool visible) {
        std::lock_guard<std::mutex> lk(mutex_);
        if (hostCursorForcedVisible_ == visible) return;
        hostCursorForcedVisible_ = visible;
        if (visible) physicalPointerToplevelId_ = 0;
        ++cursorLockGeneration_;
        StartCursorLockWorkerLocked();
    }
    ...
    capture = requested && !hostCursorForcedVisible_ &&
        !cursorLockIsShell_ && physicalPointerToplevelId_ == tl;
    ```
  - **二次恶化点** —— `entry/src/main/cpp/input/input_manager.cpp:488-510`：
    ```cpp
    const bool skipEnter = fromMouse
        && (!policy_->CompositorRoutesInput() || tl != *desktopRootToplevelId_)
        && PointerExtras::GetInstance()->HasRelativePointerForSurface(pressTargetSurf)
        && pressTargetSurf != nullptr
        && tracker_.PointerFocusedSurfaceIs(pressTargetSurf);
    ```

- **根因机理**：
  1. `hostCursorMode` 默认 `'show'` 后，`forceHostCursor` 恒为 `true` → `hostCursorForcedVisible_` 恒为 `true` → `capture` 恒为 `false`，**彻底关闭了 `OH_WindowManager_LockCursor(id, false)`**，且把 `physicalPointerToplevelId_` 清零！
  2. 所有依赖指针锁定 + 相对位移的游戏（FPS/TPS 转向、3D 镜头控制、DirectInput/RawInput 锁光标游戏、部分 RTS），硬件光标不再被冻结：光标撞到窗口/屏幕边缘后增量中断，或者点击直接点出窗口落到鸿蒙桌面/任务栏失焦，外接鼠标在游戏里“不能转/失灵/点不到”。
  3. 同时 `input_manager.cpp:488` 的 `skipEnter` 注释前提是“LockCursor 已冻结系统光标，所以点击时不要拿冻结点坐标重写光标位置”，但它只判断了 `HasRelativePointerForSurface` 而不是“宿主是否真的锁定了光标”。在 B1 导致未锁光标时，点击同样跳过 `enter/motion` 重定位，导致部分挂了 `relative_pointer` 的游戏点击落点错误或无响应。

- **拟定修复方向**：
  - **彻底解耦“UI 视觉光标可见性”与“游戏硬件指针捕获（`LockCursor`）”**：
    - `setHostCursorForcedVisible`（改名为 `setHostCursorCaptureBlocked` 更清晰）仅应在**菜单打开（`hostCursorMenuOpen`）、控制面板打开（`gamePointerPanelOpen`）、宿主失焦（`!activeHost`）**时为 `true`，**不再因为 `hostCursorMode === 'show'` 而禁用 `LockCursor`**！
    - 当游戏真实激活 `lock_pointer + relative_pointer` 并获得 `OH_WindowManager_LockCursor` 时，需明确交互策略（见第四部分决策点 1）。
  - `input_manager.cpp:488` 的 `skipEnter` 改为仅在宿主光标**确实已锁定（`IsHostCursorLocked()`）**时跳过 `enter/motion`，未锁定时正常按真实点击坐标定位。

---

### B2. 平板多窗口/融合子窗口漏调 `noteAbilityForeground`，100% 丢弃外接鼠标移动（必现致命）

- **引入来源**：commit `49cf8f73`
- **代码证据**：
  - `entry/src/main/ets/pages/WineWindow.ets:387-389`：
    ```ts
    if (event.action === MouseAction.Move && !WineWindowManager.getInstance().isPointerWindowFocused(this.toplevelId)) {
      return;
    }
    ```
  - `entry/src/main/ets/service/WineWindowManager.ets:798-807`：
    ```ts
    isPointerWindowFocused(toplevelId: number): boolean {
      if (toplevelId <= 0) return false;
      if (this.desktopOwns(toplevelId)) { ... }
      return this.foregroundAbilities.has(toplevelId) && !this.inactivePointerWindows.has(toplevelId);
    }
    ```
  - `entry/src/main/ets/entryability/WineWindowAbility.ets:208`（独立 Ability 路径调用了 `noteAbilityForeground(this.toplevelId, true)`），
  - **对比** `entry/src/main/ets/service/WineWindowManager.ets:1605-1663`（平板多窗口/融合模式 `startFusionSubWindow()`）：**全程从未调用 `this.noteAbilityForeground(winId, true)`！**（`onWindowEvent` 里只调了 `notePointerWindowFocus`，不修改 `foregroundAbilities`。）

- **根因机理**：
  - 在平板多窗口/融合模式下，每个 Wine 窗口由 `FusionWindowManager` 以 subWindow 承载，不经过 `WineWindowAbility.onForeground()`。
  - 因此 `this.foregroundAbilities.has(winId)` **永远为 `false`** → `isPointerWindowFocused(winId)` **永远为 `false`** → `WineWindow.ets:387` **直接吞掉 100% 的 `MouseAction.Move`**！表现为外接鼠标在平板多窗口游戏里完全不能移动光标/视角。

- **拟定修复方向**：
  - 在 `startFusionSubWindow()` 注册窗口及 `WINDOW_ACTIVE` 时同步维护前台集合（或在 `isPointerWindowFocused` 中对 `this.fusionUsesSubWindow()` / `FusionWindowManager` 承载的子窗口检查 `this.windows.has(toplevelId) && this.entryPointerHostForeground && !this.inactivePointerWindows.has(toplevelId)`），并在子窗口销毁时清理。

---

### B3. 窗口失焦/切后台后焦点状态可能永久卡死，吞掉后续鼠标移动

- **引入来源**：commit `49cf8f73`
- **代码证据**：
  - **独立窗口不对称** —— `entry/src/main/ets/entryability/WineWindowAbility.ets:201-223`：
    - `onBackground()`（第 217 行）新增了 `notePointerWindowFocus(this.toplevelId, false)`（将 `id` 加入 `inactivePointerWindows`）；
    - `onForeground()`（第 201-211 行）只调了 `noteAbilityForeground(this.toplevelId, true)`，**从未清除 `inactivePointerWindows`**！
  - **虚拟桌面路径** —— `entry/src/main/ets/components/DesktopLayer.ets:575-578`、 `entry/src/main/ets/entryability/DesktopAbility.ets:256-269`、`entry/src/main/ets/entryability/EntryAbility.ets:190-197`：
    - 收到 `WINDOW_INACTIVE` 时把 `desktopWindowFocused` / `entryPointerHostFocused` 设为 `false`，且 `DesktopAbility` 会调用 `InputOverlayWindowCoordinator.setVisible(false)` 隐藏覆盖层。
    - `DesktopLayer.ets:575` 与 `WineWindow.ets:387` 在失焦时拦截所有 `MouseAction.Move`，但收到 `MouseAction.Press` 时并未自愈聚焦态。
    - `DesktopLayer.ets:588-639` 本地持有的 `leftBtnTl` / `rightBtnTl` / `midBtnTl` / `mouseLeftActive` 在 `WINDOW_INACTIVE` 时未被重置，失焦丢 `Release` 后后续 `Move` 会持续错发给旧 `tl` 且阻断触摸。

- **根因机理**：
  - 在 HarmonyOS 多窗/分屏/弹窗关闭/输入法切换/系统提示条消失等场景下，窗口返回前台未必严格配对补发 `WINDOW_ACTIVE`（可能只发 `onForeground` + `WINDOW_SHOWN`）。
  - 一旦 `WINDOW_ACTIVE` 漏发，或 `inactivePointerWindows` 未在 `onForeground` 清除，外接鼠标的 `MouseAction.Move` 会被永久静默丢弃，用户感觉“鼠标完全动不了”。

- **拟定修复方向**：
  - `WineWindowAbility.onForeground()` 中同步调用 `notePointerWindowFocus(this.toplevelId, true)`（或由 `noteAbilityForeground(id, true)` 清理旧的 `inactivePointerWindows` 残留，注意仅对正在前台激活的窗口）。
  - 在 `WineWindow.ets` 和 `DesktopLayer.ets` 收到真实外接鼠标 `MouseAction.Press`（用户主动点击本窗口！）时，若聚焦态仍为 `false`，主动自愈聚焦态（补调 `notePointerWindowFocus(id, true)` / `noteDesktopWindowFocus(true)` / `setEntryPointerHostFocused(true)`），彻底杜绝“系统漏发 `WINDOW_ACTIVE` 导致鼠标永久假死”。
  - 在窗口失焦回调中同步重置 `DesktopLayer` 的 `leftBtnTl` / `rightBtnTl` / `midBtnTl` / `mouseLeftActive`。

---

### B4. `MarkDesktopShellProcesses` 冷启动竞态误伤游戏，永久拒发 `zwp_locked_pointer_v1.locked`

- **引入来源**：commit `49cf8f73`（将已有的 `process.desktopShell` 复用到了 `constr_lock_pointer` 拒绝逻辑）
- **代码证据**：
  - `entry/src/main/cpp/compositor/wayland_server.cpp:358-363`：首次收到 `DesktopRoot` 事件时调用 `MarkDesktopShellProcesses()`。
  - `entry/src/main/cpp/proc/wine_process.cpp:225-239`：
    ```cpp
    void MarkDesktopShellProcesses() {
        bool expected = false;
        if (!gDesktopShellMarked.compare_exchange_strong(expected, true)) return;
        std::lock_guard<std::mutex> lock(gProcMutex);
        for (auto& entry : gProcRegistry) {
            if (entry.running) {
                entry.desktopShell = true;
                count++;
            }
        }
    }
    ```
  - `entry/src/main/cpp/input/pointer_extras.cpp:109-119`：
    ```cpp
    const bool isDesktopShell = (QueryProcessSnapshot(pid, &process) && process.desktopShell) ||
        (self->tmgr_ && self->desktopRootToplevelId_ && *self->desktopRootToplevelId_ != 0 &&
         self->tmgr_->FindToplevelBySurface(surface) == *self->desktopRootToplevelId_);
    if (isDesktopShell) {
        OH_LOG_INFO(LOG_APP, "[PtrExt] LOCK declined on desktopShell surf=%{public}p pid=%{public}d", ...);
        return;
    }
    ```

- **根因机理**：
  - `MarkDesktopShellProcesses()` 原意只是在任务管理器里隐藏 `explorer.exe` 等基础进程的“结束”按钮，其粗暴实现是“把 `DesktopRoot` 首次出现那一刻**所有运行中的进程全部标成 `desktopShell = true`**”。
  - 当用户冷启动直启游戏（或 Steam 客户端/游戏进程比 `explorer.exe` 提交首个桌面根帧更早完成 `AddProcess` —— 在手机/折叠屏/平板慢速初始化或大游戏启动时很常见），**游戏进程自己会被永久标为 `desktopShell = true`**！
  - 游戏随后调用 `zwp_pointer_constraints_v1.lock_pointer` 时，合成器直接 `return`：**既不加入 `constraints_`，也不发 `zwp_locked_pointer_v1_send_locked`**。依赖 Wayland `locked` 回调激活鼠标捕获的 Wine 游戏外接鼠标直接失效，且宿主锁光标永不触发。
  - 此外，如果某些极老的独占/DDraw 游戏将约束直接挂在桌面根 surface 上，按 `FindToplevelBySurface(surface) == *desktopRootToplevelId_` 同样会被拒。

- **拟定修复方向**：
  - `constr_lock_pointer` **不要依赖 `MarkDesktopShellProcesses()` 的全量快照位 `process.desktopShell`**，改为精确判断：
    - 仅拒绝明确的桌面壳进程（如进程名匹配 `explorer.exe` 且目标 surface 属于 `desktopRootToplevelId_`）；或将 `desktopShell` 标记与“是否允许指针锁定”的判定解耦（单独按 `explorer.exe` 精确识别）。

---

### B5. 折叠屏/平板外接鼠标边缘路径隐患

- **代码证据**：
  - `entry/src/main/ets/service/InputEventGate.ets:50-54`：
    ```ts
    shouldHandleMouse(source: number, sourceTool: number, now: number = Date.now()): boolean {
      if (source === SOURCE_TOUCHSCREEN || sourceTool === TOOL_FINGER || sourceTool === TOOL_PEN) return false;
      if (source === SOURCE_MOUSE || sourceTool === TOOL_MOUSE || sourceTool === TOOL_TOUCHPAD) return true;
      return now - this.lastTouchAt > this.syntheticMouseGuardMs; // 320ms
    }
    ```
  - `entry/src/main/ets/pages/InputOverlay.ets:826-870`（`handleDirectMouse`）与 `DesktopAbility.ets:266-268`（失焦隐藏 `InputOverlay`）。

- **说明**：
  - 部分外接蓝牙/OTG 鼠标或键鼠扩展坞在 HarmonyOS 手机/折叠屏/平板上偶发 `source === 0 && sourceTool === 0`（`UNKNOWN`），与触屏混用时 320ms 内会被误丢；
  - `InputOverlay` 隐藏后外接鼠标退回 `DesktopLayer.onMouse`，两套路径的焦点守卫与按钮捕获状态不共享，放大了 B3 失焦后的恢复难度。

---

## 三、跨设备影响矩阵

| 设备形态与运行模式 | 1/4 屏 / 分辨率异常 | 外接鼠标失灵 |
| :--- | :--- | :--- |
| **折叠屏（Mate X5/X6/XT、Pura X）展开内屏 / 折展切换** | **极高**：A1-1/A1-2/A1-3（高 DPI 2× 漏放大） + **A2-1**（展开方屏 `width < height` 被拒收/强行反转宽高） + **A2-2**（无折展监听） + A2-3 | **高**：**B1**（默认 `'show'` 禁锁光标） + B3（分屏/浮窗失焦） + B4（慢启动竞态） + B5 |
| **平板 — 虚拟桌面（嵌入浮窗 `FLOATING` / 全屏）** | **高**：**A1-1/A1-2**（EGL/SHM DPI 2× 1/4 屏） + **A1-4**（`FLOATING` 不压 DPI） + **A2-2**（`FLOATING` 跳过 `syncOutputSize`） | **高**：**B1** + B3（`DesktopAbility`/`EntryAbility` 失焦） + B4 + B5 |
| **平板 — 多窗口 / 融合模式（`FusionWindowManager`）** | **高**：**A1-2**（`GetDirectDesktopLayout` 漏兜底/黑屏） + **A1-1**（`BlitWindowSubsurface` 不放大） | **必现致命**：**B2**（漏 `noteAbilityForeground` 丢弃 100% `Move`） + **B1** |
| **PC / 2in1（虚拟桌面 / 独立窗口）** | **中**：仅 DPI-unaware 游戏走 SHM / EGL Direct / 无边框 / X11 路径时触发 A1 | **高**：**B1**（默认 `'show'` 废掉锁光标游戏） + **B3**（`WineWindowAbility` 切后台未清 `inactivePointerWindows`） + B4 |

---

## 四、请专家重点把关的 5 个决策点

为了保证修复既彻底又不引入体验回退，建议专家确认以下 5 项设计取舍：

1. **【核心】默认光标 `'show'` 与游戏 `OH_WindowManager_LockCursor` 的关系（对应 B1）**
   - **现状冲突**：为了解决新用户进桌面找不到鼠标的问题，将默认 `hostCursorMode` 改为 `'show'`；但 `'show'` 直接把 `LockCursor` 禁用了。
   - **方案 A（推荐）**：将“视觉可见”与“硬件捕获”解耦。默认仍保持 `'show'`（平时在桌面和普通软件里系统光标始终可见），但**当游戏真实请求 `lock_pointer + relative_pointer` 时允许调用 `OH_WindowManager_LockCursor`**（锁定期间由系统/自动策略临时隐藏固定死箭，游戏释放锁指针或切窗/开菜单瞬间立刻恢复显示系统光标）；仅在用户主动打开菜单/面板或窗口失焦时阻断 `LockCursor`。
   - **方案 B**：将默认 `hostCursorMode` 改回 `'auto'`，但缩小 `'auto'` 的自动隐藏条件（桌面壳/普通窗口不因 `cursorDrawnToplevel` 隐藏，只在游戏 `pointerLockToplevel` 或显式隐藏时藏系统光标）。
   - *请专家确认优先选 A 还是 B（或 A+B 组合：`'show'` 允许游戏捕获但锁定时隐藏固定死箭，还是 `'show'` 下锁定也保持可见）？*

2. **折叠屏展开内屏的默认虚拟桌面几何策略（对应 A2-1）**
   - **选项 1（推荐）**：识别折叠屏展开态（`display.isFoldable()` + 展开态 / 近方屏比例），允许以展开屏真实物理方向（如 `2240×2496` 或扣除安全区）作为 Wayland 输出，不再拒收 `width < height` 也不强行互换宽高；游戏内若以 16:9 全屏运行，由全屏 `ComputeFitRect` 自然居中 letterbox。
   - **选项 2**：展开方屏强制按 16:9 或 3:2 居中横屏区域作为虚拟桌面（上下留黑边给虚拟按键）。
   - *请专家确认展开态采用自然全屏（选项 1）还是固定横屏比例（选项 2）？*

3. **平板 `FLOATING` 嵌入桌面的 DPI 策略（对应 A1-4）**
   - 是否将非 PC 模式平板在 `FLOATING` 下的 `compactDesktop` 与 `FULLSCREEN` 统一（避免同一台平板切浮窗/全屏导致 DPI 在 144 和 240+ 之间跳变，也能显著降低高分平板触发 2×/3× DPI 虚拟化的边界问题）？

4. **`MarkDesktopShellProcesses` 与 `constr_lock_pointer` 的判定边界（对应 B4）**
   - `constr_lock_pointer` 改为**仅按进程名匹配 `explorer.exe`（且锁在桌面根 surface）**拒锁，彻底脱离 `process.desktopShell` 快照位，是否还存在其他需要禁锁指针的系统壳进程（如 `winecfg` / `taskmgr` 不会请求 `lock_pointer`）？

5. **SHM / EGL Direct DPI 2× 放大与 X11 路线的分批范围（对应 A1-1 / A1-2 / A1-5）**
   - **建议分批**：
     - **P0 紧急修复批**：B1（解耦 `LockCursor` + `skipEnter` 校验真实锁态）、B2（平板 Fusion 焦点）、B3（`WineWindowAbility`/`DesktopLayer` 失焦清理与点击自愈）、B4（精确判定桌面壳拒锁）、A1-1（`BlitSubsurface`/`BlitWindowSubsurface` 2× 放大）、A1-2（`GetDirectDesktopLayout` 补齐 `directWidth/directHeight`）、A2-1 & A2-2（折叠屏展开态支持 + 折展与平板尺寸同步）、A2-3（`DirectVulkanContext` `RecreateOutput` 传入 `expectedW/H`）。
     - **P1 后续优化批**：A1-3（无边框伪全屏 DPI-unaware 游戏自动识别与 `ZcBridge` 兜底深化）、A1-4（平板 DPI 统一调优）、A1-5（X11 路线 2× viewport 呈现收口）、B5（蓝牙鼠标 `UNKNOWN` 事件与 `InputOverlay`/`DesktopLayer` 融合）。

---

## 五、拟定验证矩阵（修复后执行）

1. **PC / 2in1（如 MateBook Pro S）**：
   - 默认 `'show'` 光标下，验证 3D/FPS/DirectInput 锁光标游戏外接鼠标 360° 转向正常、切窗/唤菜单秒解锁、关菜单重获锁；
   - 验证独立窗口（`WineWindowAbility`）切后台再切回后鼠标移动正常；
   - 验证冷启动直启游戏（含 Steam 游戏）日志无 `LOCK declined on desktopShell` 误杀。
2. **平板（普通模式 + PC 模式 + 多窗口融合模式）**：
   - **多窗口融合模式**：外接鼠标在游戏/应用窗内移动、点击、拖动、锁光标全正常（验证 B2）；
   - **虚拟桌面模式（浮窗/全屏切换、横竖屏/分屏）**：DPI-unaware 游戏（走 SHM、EGL Direct、Direct Vulkan）满屏等比显示，无左上角 1/4 屏，点击坐标与画面完全重合。
3. **折叠屏（Mate X5/X6 等展开态与折展切换）**：
   - 展开内屏直接启动桌面与游戏：无 1.6s 方向超时、宽高不对调、画面满幅无 1/4 缩角；
   - 合盖启动 → 展开进游戏 / 展开进游戏 → 合盖恢复：分辨率与触摸/外接鼠标映射同步收敛。
