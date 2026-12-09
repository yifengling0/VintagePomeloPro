# Makefile — Wine for HarmonyOS 构建编排
#
# 用法:
#   make                                          # 默认: x86_64 全量构建
#   make NATIVE_ARCH=x86_64
#   make NATIVE_ARCH=arm64-v8a
#
#   单个模块: make deps | wine | fex | box64 | box64-wow64 | native | assemble | hap
#   清理:     make clean

ROOT := $(realpath $(dir $(lastword $(MAKEFILE_LIST))))
.DEFAULT_GOAL := all

# Gamescope is an opt-in OHOS port. These targets do not change the product
# runtime or claim device support before the native compositor is qualified.
.PHONY: gamescope-source gamescope-ohos-probe gamescope-ohos-deps gamescope-ohos test-gamescope-shm
gamescope-source:
	python3 $(ROOT)/scripts/gamescope_source.py $(if $(GAMESCOPE_SOURCE_CACHE),--cache $(GAMESCOPE_SOURCE_CACHE),) $(if $(filter 1,$(GAMESCOPE_REFRESH_RECIPE)),--refresh-reviewed,)

gamescope-ohos-probe: gamescope-source
	python3 $(ROOT)/scripts/gamescope_ohos_probe.py --sdk $(GAMESCOPE_OHOS_SDK) --host-prefix $(GAMESCOPE_HOST_PREFIX)

gamescope-ohos-deps:
	python3 $(ROOT)/scripts/build_gamescope_ohos_deps.py --sdk $(GAMESCOPE_OHOS_SDK) --host-prefix $(GAMESCOPE_HOST_PREFIX)

gamescope-ohos: gamescope-source gamescope-ohos-deps
	python3 $(ROOT)/scripts/build_gamescope_ohos.py --sdk $(GAMESCOPE_OHOS_SDK) --host-prefix $(GAMESCOPE_HOST_PREFIX)

.PHONY: gamescope-loader-runtime
gamescope-loader-runtime:
	python3 $(ROOT)/scripts/stage_gamescope_runtime.py --sdk $(GAMESCOPE_OHOS_SDK) --host-prefix $(GAMESCOPE_HOST_PREFIX)

.PHONY: gamescope-app-native
GAMESCOPE_APP_CMAKE ?= $(ROOT)/entry/.cxx/proRelease/default/release/arm64-v8a
gamescope-app-native:
	cmake --build $(GAMESCOPE_APP_CMAKE) --target gamescope_child entry -j4

.PHONY: test-game-presentation test-game-mode-models
test-game-presentation:
	mkdir -p $(ROOT)/build/host-tests
	g++ -std=c++17 -Wall -Wextra -Werror -I$(ROOT)/entry/src/main/cpp \
	  $(ROOT)/host_tests/game_presentation_test.cpp $(ROOT)/entry/src/main/cpp/compositor/frame/geometry.cpp \
	  -o $(ROOT)/build/host-tests/game_presentation_test
	$(ROOT)/build/host-tests/game_presentation_test
	g++ -std=c++17 -O2 -ffast-math -Wall -Wextra -Werror -I$(ROOT)/native/gamescope/ohos \
	  $(ROOT)/host_tests/gamescope_embedded_contract_test.cpp -o $(ROOT)/build/host-tests/gamescope_embedded_contract_test
	$(ROOT)/build/host-tests/gamescope_embedded_contract_test

test-game-mode-models:
	MODEL_TEST_SCOPE=game bash $(ROOT)/scripts/run_model_unit_tests.sh

.PHONY: test-app-review
test-app-review:
	$(TOOL_HOME)/tool/node/bin/node $(ROOT)/scripts/run_app_review_tests.cjs \
	  $(TOOL_HOME)/sdk/default/openharmony/ets/build-tools/ets-loader/node_modules/typescript/lib/typescript.js

.PHONY: gamescope-debug-hap gamescope-unsigned-hap
gamescope-debug-hap:
	python3 $(ROOT)/scripts/package_gamescope_debug.py --sdk /apps/harmony \
	  --signing-config "$(GAMESCOPE_SIGNING_CONFIG)" --signing-material "$(GAMESCOPE_SIGNING_MATERIAL)" \
	  --output $(ROOT)/workspace_temp/gamescope-port

# Reuse the locked payload without staging the development pixel probe or signing.
gamescope-unsigned-hap:
	python3 $(ROOT)/scripts/package_gamescope_debug.py --sdk /apps/harmony --unsigned \
	  --output $(ROOT)/workspace_temp/gamescope-port

.PHONY: test-gamescope-workers test-gamescope-platform
test-gamescope-platform: gamescope-source
	python3 $(ROOT)/host_tests/gamescope_mangoapp_policy_test.py $(ROOT)/build/gamescope/arm64-v8a/source/src/mangoapp.cpp

test-gamescope-workers:
	@mkdir -p $(ROOT)/build/host-tests
	g++ -std=c++20 -Wall -Wextra -Werror -pthread -o $(ROOT)/build/host-tests/gamescope_workers_test $(ROOT)/host_tests/gamescope_workers_test.cpp
	$(ROOT)/build/host-tests/gamescope_workers_test

.PHONY: test-gamescope-transport test-gamescope-recipe
.PHONY: test-harmony-frame-generation-probe
test-harmony-frame-generation-probe:
	python3 $(ROOT)/host_tests/harmony_frame_generation_probe_test.py

.PHONY: test-winfg-gpu test-frame-generation-schedule
test-winfg-gpu:
	python3 $(ROOT)/host_tests/winfg_gpu_test.py --vulkan-headers $(GAMESCOPE_VULKAN_HEADERS)

test-frame-generation-schedule:
	mkdir -p $(ROOT)/build/host-tests
	g++ -std=c++17 -Wall -Wextra -Werror -I$(ROOT)/native/gamescope/ohos -I$(ROOT)/entry/src/main/cpp \
	  $(ROOT)/host_tests/frame_generation_schedule_test.cpp -o $(ROOT)/build/host-tests/frame_generation_schedule_test
	$(ROOT)/build/host-tests/frame_generation_schedule_test

test-gamescope-transport:
	@mkdir -p $(ROOT)/build/host-tests
	g++ -std=c++20 -Wall -Wextra -Werror -pthread -o $(ROOT)/build/host-tests/gamescope_transport_test $(ROOT)/host_tests/gamescope_transport_test.cpp
	$(ROOT)/build/host-tests/gamescope_transport_test

test-gamescope-recipe:
	python3 $(ROOT)/host_tests/gamescope_recipe_test.py

.PHONY: test-gamescope-color-gpu
# Uses the actual shader emitted by gamescope-ohos; explicitly host-only.
test-gamescope-color-gpu:
	python3 $(ROOT)/host_tests/gamescope_color_gpu_test.py --vulkan-headers $(GAMESCOPE_VULKAN_HEADERS)

.PHONY: test-gamescope-output
test-gamescope-output:
	python3 $(ROOT)/host_tests/gamescope_output_test.py --vulkan-headers $(GAMESCOPE_VULKAN_HEADERS)

.PHONY: test-gamescope-session
test-gamescope-session:
	mkdir -p $(ROOT)/build/gamescope/host-tests
	g++ -std=c++20 -Wall -Wextra -Werror -pthread -I$(ROOT)/native/gamescope/ohos \
	  -I$(ROOT)/host_tests/gamescope_stubs \
	  $(ROOT)/host_tests/gamescope_session_test.cpp $(ROOT)/entry/src/main/cpp/gamescope/runtime_session.cpp \
	  -o $(ROOT)/build/gamescope/host-tests/session
	$(ROOT)/build/gamescope/host-tests/session

.PHONY: test-gamescope-process-backend
test-gamescope-process-backend:
	@mkdir -p $(ROOT)/build/host-tests
	g++ -std=c++20 -Wall -Wextra -Werror -I$(ROOT)/host_tests/gamescope_stubs -I$(ROOT)/entry/src/main/cpp \
	  $(ROOT)/host_tests/gamescope_process_backend_test.cpp $(ROOT)/entry/src/main/cpp/gamescope/process_backend.cpp \
	  -o $(ROOT)/build/host-tests/gamescope_process_backend_test
	$(ROOT)/build/host-tests/gamescope_process_backend_test

GAMESCOPE_OHOS_SDK ?= /apps/harmony/sdk/default/openharmony/native
GAMESCOPE_HOST_PREFIX ?= $(ROOT)/build/host-ext/arm64-v8a/usr

test-gamescope-shm:
	@mkdir -p $(ROOT)/build/host-tests
	g++ -std=c++20 -Wall -Wextra -Werror -I$(GAMESCOPE_VULKAN_HEADERS) \
	    -o $(ROOT)/build/host-tests/gamescope_shm_upload_test $(ROOT)/host_tests/gamescope_shm_upload_test.cpp
	$(ROOT)/build/host-tests/gamescope_shm_upload_test

GAMESCOPE_VULKAN_HEADERS ?= $(ROOT)/thirdparty/dxvk/include

# ── 配置 ──
NATIVE_ARCH ?= x86_64
# guest 栈架构与 Wine 对齐: arm64 原生 wine → aarch64 venus/virgl guest (同架构 dlopen);
# x86_64 → x86_64 guest。(NATIVE_ARCH=all 已移除, 见下方 ARCHES 注释)
GUEST_ARCH ?= $(WINE_ARCH)
# guest gfx/vulkan 按架构构建 (mesa venus/virgl 交叉编译 aarch64|x86_64-linux-ohos);
# 需要 dlopen 的关键 guest 库由 assemble 复制到 entry/libs/<NATIVE_ARCH> (el1 bundle)
BUILD_GUEST_GFX ?= 1
BUILD_GUEST_VULKAN ?= 1
BUILD_WINE_MONO ?= 0
TARGET_SDK_VERSION ?= 6.1.0(23)
COMPATIBLE_SDK_VERSION ?= 6.1.0(23)
export NATIVE_ARCH
export GUEST_ARCH
export BUILD_GUEST_GFX
export BUILD_GUEST_VULKAN
export BUILD_WINE_MONO
export TARGET_SDK_VERSION
export COMPATIBLE_SDK_VERSION

# Wine 模拟层架构 (arm64 真机 → aarch64 原生 wine + FEX; x86_64 → x86_64 同目标)
WINE_ARCH ?= $(if $(filter arm64-v8a,$(NATIVE_ARCH)),aarch64,x86_64)
export WINE_ARCH
VP_NETTLE_ASM ?= auto
export VP_NETTLE_ASM
FEX_EXACTSTORE_DIAGNOSTICS ?= 0
export FEX_EXACTSTORE_DIAGNOSTICS

CONFIG    := $(NATIVE_ARCH)
BUILD_DIR := $(ROOT)/build
WINE_BUILD_ROOT ?= $(BUILD_DIR)
export WINE_BUILD_ROOT
WINE_STAMPS := $(WINE_BUILD_ROOT)/.stamps
STAMPS    := $(BUILD_DIR)/.stamps
SCRIPTS   := $(ROOT)/scripts
# Keep the Wine source selector visible to make as well as the shell scripts.
# The Proton/Valve migration uses WINE_SRC=thirdparty/wine-valve; dependency
# checks must follow that selector or an old stamp can silently reuse the
# previous wine-proton build after the selected source changes.
WINE_SRC ?= $(ROOT)/thirdparty/wine-valve
export WINE_SRC
# 方案③ (aarch64): x86 meson + ARM64X 双图 (FEX native view)。meson x64 不打包,
# assemble 把 arm64x 镜像进 wine-data 的 x64/ 目录名。方案①/② 仍要 meson x64+x86。
ifeq ($(WINE_ARCH),aarch64)
DXVK_ARTIFACTS := \
	$(BUILD_DIR)/dxvk/legacy/x86/bin/d3d11.dll \
	$(BUILD_DIR)/dxvk/legacy/x86/bin/dxgi.dll \
	$(BUILD_DIR)/dxvk/legacy/arm64x/bin/d3d11.dll \
	$(BUILD_DIR)/dxvk/legacy/arm64x/bin/dxgi.dll
else
DXVK_ARTIFACTS := \
	$(BUILD_DIR)/dxvk/legacy/x64/bin/d3d11.dll \
	$(BUILD_DIR)/dxvk/legacy/x64/bin/dxgi.dll \
	$(BUILD_DIR)/dxvk/legacy/x86/bin/d3d11.dll \
	$(BUILD_DIR)/dxvk/legacy/x86/bin/dxgi.dll
endif
DXVK_STAMP := $(STAMPS)/dxvk-legacy-$(WINE_ARCH)
GPU_BC_BUILD_MODE := $(if $(filter 1,$(WINEHUA_BUILD_GPU_BC_UPLOAD)),gpu,default)
DXVK_BC_PATCH := $(if $(filter gpu,$(GPU_BC_BUILD_MODE)),$(ROOT)/patches/experimental/gpu-bc-upload/dxvk-legacy.patch)
DXVK_SOURCE_INPUTS := $(shell find $(ROOT)/thirdparty/dxvk/src -type f 2>/dev/null; find $(ROOT)/thirdparty/dxvk -maxdepth 1 -type f 2>/dev/null)
# dxvk-modern 产物按 WINE_ARCH 分支:
#   方案③ (arm64 原生 wine + FEX): x86 (32 位 i386 应用必需, arm64x 只能顶替
#     x64 不能顶替 x86) + ARM64X 双图 (x64 overlay → arm64x, FEX native view);
#   方案①/②: 经典 x64/x86 转译版本 (meson cross)。
#   stamp 按 WINE_ARCH 隔离, 避免两方案互相吞 stamp。
ifeq ($(WINE_ARCH),aarch64)
DXVK_MODERN_ARTIFACTS := \
	$(BUILD_DIR)/dxvk/modern-2.6/x86/bin/d3d11.dll \
	$(BUILD_DIR)/dxvk/modern-2.6/x86/bin/dxgi.dll \
	$(BUILD_DIR)/dxvk/modern-2.6/arm64x/bin/d3d11.dll \
	$(BUILD_DIR)/dxvk/modern-2.6/arm64x/bin/dxgi.dll
else
DXVK_MODERN_ARTIFACTS := \
	$(BUILD_DIR)/dxvk/modern-2.6/x64/bin/d3d11.dll \
	$(BUILD_DIR)/dxvk/modern-2.6/x64/bin/dxgi.dll \
	$(BUILD_DIR)/dxvk/modern-2.6/x86/bin/d3d11.dll \
	$(BUILD_DIR)/dxvk/modern-2.6/x86/bin/dxgi.dll
endif
DXVK_MODERN_STAMP := $(STAMPS)/dxvk-modern-2.6-$(WINE_ARCH)
DXVK_MODERN_SOURCE_INPUTS := $(shell find $(ROOT)/thirdparty/dxvk-modern/src -type f 2>/dev/null; find $(ROOT)/thirdparty/dxvk-modern -maxdepth 1 -type f 2>/dev/null)
VKD3D_PROTON_ARTIFACTS := \
	$(BUILD_DIR)/vkd3d-proton/limited-500k/x64/d3d12.dll \
	$(BUILD_DIR)/vkd3d-proton/limited-500k/x64/winehua-d3d12-smoke.exe \
	$(BUILD_DIR)/vkd3d-proton/limited-500k/x64/triangle.exe \
	$(BUILD_DIR)/vkd3d-proton/limited-500k/x64/gears.exe \
	$(BUILD_DIR)/vkd3d-proton/limited-500k/manifest.json
# 方案③ (aarch64): d3d12 固定 x64 单图 + FEX 转译执行 (与 09-01 可跑基线同机制)。
# vkd3d arm64x 已放弃 (2026-09-05 最终决策): 手搓 -marm64x 被 clang 静默忽略
# → 产物是 "空 ARM64X (仅 AA64 单子图)" 假双图, 加载后数据回读全 0; 改用真
# ARM64EC (-target=arm64ec-w64-mingw32, meson cross 已验证可产出) 后在
# libarm64ecfex 桥上 D3D12CreateDevice 阶段崩溃。见 scripts/assemble.sh 注释。
VKD3D_PROTON_STAMP := $(STAMPS)/vkd3d-proton-limited-500k-$(WINE_ARCH)
VKD3D_PROTON_SOURCE_INPUTS := $(shell find $(ROOT)/patches/vkd3d-proton -type f 2>/dev/null; \
	find $(ROOT)/thirdparty/vkd3d-proton -maxdepth 2 -type f 2>/dev/null)

# 架构列表 (NATIVE_ARCH=all 已移除: 单一 WINE_ARCH 无法同时满足 arm64 原生与
# box64+wine 两个 arm64 assemble, 双架构请分别 make NATIVE_ARCH=x86_64 / arm64-v8a)
ARCHES := $(NATIVE_ARCH)

# ── 关键产物 (用于验证构建是否完成) ──
DEPS_SENTINEL   := $(BUILD_DIR)/sysroot-ext/usr/lib/$(WINE_ARCH)-linux-ohos/libfreetype.so.6
ZLIB_RUNTIME_SENTINEL := $(BUILD_DIR)/zlib-runtime/$(WINE_ARCH)/lib/libz.so
WINE_SENTINEL   := $(WINE_BUILD_ROOT)/wine-native/tools/winegcc/winegcc
GUEST_GFX_SENTINEL := $(BUILD_DIR)/guest_gfx/$(GUEST_ARCH)/winehua-guest-gfx.env
GUEST_GFX_BUILD_IDENTITY := $(SCRIPTS)/guest_gfx_build_identity.py
MESA_OHOS_PATCH_INPUTS := $(SCRIPTS)/apply_mesa_ohos_patches.sh $(wildcard $(ROOT)/patches/mesa/*.patch)
GUEST_VULKAN_SENTINEL := $(BUILD_DIR)/guest_vulkan/$(GUEST_ARCH)/manifest.json
WINE_MONO_SENTINEL := $(BUILD_DIR)/wine-mono/wine-mono-10.4.1-x86.msi
WINE_GECKO_MANIFEST := $(BUILD_DIR)/wine-gecko/manifest.json
WINE_GECKO_INPUTS := $(SCRIPTS)/wine_gecko.py $(SCRIPTS)/wine_gecko.lock.json
HOST_VULKAN_SOURCE := $(ROOT)/smoke/venus_heaven_material_replay.c

# ============================================================
# automation/smoke.py builds the diagnostic payload and the three executables
# that assemble.sh stages for the release catalog.
# ============================================================
SMOKE_PAYLOAD_MANIFEST := $(BUILD_DIR)/smoke-payload/manifest.json
# from_wine 用例的程序清单: exe 由 wine 构建内部产出 (build_wine.sh 不受
# make 感知), 依赖图里必须有显式规则 — 干净 checkout (CI) 上文件不存在又
# 无规则可生成时, make 解析阶段直接 "No rule to make target" 退出 (与
# DXVK_ARTIFACTS 同坑, 修法同: 规则链到 wine stamp + 存在性断言)。
WINE_SMOKE_PROGRAMS := winehua_audio_smoke winehua_vulkan_smoke \
	winehua_d3d11_smoke winehua_graphics_smoke
# 方案③ (WINE_ARCH=aarch64) 用 --enable-archs=arm64ec,aarch64,i386, 不产
# x86_64-windows PE; 64 位槽取 aarch64-windows (原生 ARM64, 与 ARM64X overlay 匹配)。
ifeq ($(WINE_ARCH),aarch64)
SMOKE_PE_DIR_X64 := aarch64-windows
else
SMOKE_PE_DIR_X64 := x86_64-windows
endif
WINE_SMOKE_EXES := $(foreach p,$(WINE_SMOKE_PROGRAMS), \
	$(WINE_BUILD_ROOT)/wine-ohos-$(WINE_ARCH)/programs/$(p)/$(SMOKE_PE_DIR_X64)/$(p).exe \
	$(WINE_BUILD_ROOT)/wine-ohos-$(WINE_ARCH)/programs/$(p)/i386-windows/$(p).exe)
# 源码型用例跟踪 smoke/ 全树; 产物型用例 (from_wine/from_vkd3d) 跟踪
# 代表产物与 stamp, 重编后触发载荷重建, 防止 assemble 拷到陈旧 exe
SMOKE_PAYLOAD_INPUTS := $(ROOT)/Makefile $(ROOT)/automation/smoke.py \
	$(shell find $(ROOT)/smoke -maxdepth 3 -type f 2>/dev/null) \
	$(WINE_SMOKE_EXES) \
	$(VKD3D_PROTON_STAMP)

$(WINE_SMOKE_EXES): $(WINE_STAMPS)/wine-$(CONFIG)-$(WINE_ARCH)
	@test -s "$@" || { echo "ERROR: wine smoke exe missing after wine build: $@" >&2; exit 1; }

$(SMOKE_PAYLOAD_MANIFEST): $(SMOKE_PAYLOAD_INPUTS)
	@echo "=== smoke payload ==="
	@# win32-driver: 窗口标题匹配自动点击驱动 (无人值守过启动对话框), 无套件
	@# 引用但要在设备上随时可用 —— 与 v1 的"全量编译进载荷"行为一致
	python3 $(ROOT)/automation/smoke.py build --case win32-driver,d3d9-cube-amd64
	test -f $@

# Guest runtime build scripts can also be invoked directly while iterating on
# Mesa/Venus. Track their manifests as assemble inputs so a subsequent
# `make hap` cannot silently reuse an older staged wine-data.zip.
ASSEMBLE_GUEST_INPUTS :=
ifeq ($(BUILD_GUEST_GFX),1)
ASSEMBLE_GUEST_INPUTS += $(wildcard $(GUEST_GFX_SENTINEL))
endif

# ============================================================
# dxvk — managed WineHua DXVK Legacy fork (x64 + x86)
# ============================================================
.PHONY: dxvk
dxvk: $(DXVK_STAMP)

# Focused PE32 D3D9 rebuild; deliberately does not satisfy the full DXVK stamp.
.PHONY: dxvk-d3d9
dxvk-d3d9:
	bash $(SCRIPTS)/build_dxvk.sh --d3d9-only

# arm64x 链接引用 wine 构建的 import lib (dlls/vulkan-1/aarch64-windows/libvulkan-1.a):
# 必须显式前置 wine stamp, 否则干净环境 (无残留 build/) 中 dxvk 先于 wine 构建
# → 链接失败 (CI 实测 2026-09-04: "no such file ... libvulkan-1.a")。
$(DXVK_STAMP): $(SCRIPTS)/build_dxvk.sh $(SCRIPTS)/build_dxvk_arm64x.sh $(SCRIPTS)/apply_dxvk_compat_patches.py $(wildcard $(ROOT)/patches/dxvk/*.patch) $(ROOT)/docs/graphics/texture-compat-runtime.lock.json $(DXVK_SOURCE_INPUTS) $(SCRIPTS)/arm64x_build_cache.sh \
	$(DXVK_BC_PATCH) $(WINE_STAMPS)/wine-$(CONFIG)-$(WINE_ARCH) FORCE | $(STAMPS)
	@mode="$(GPU_BC_BUILD_MODE)"; \
	if [ -f "$@" ] && [ "$$(cat "$@")" = "$$mode" ] && [ -z "$(filter-out FORCE,$?)" ]; then \
	    echo "  [dxvk legacy] up to date"; \
	else \
	    echo "=== dxvk legacy ($(WINE_ARCH), $$mode) ==="; \
	    : > "$@" && \
	    bash $(SCRIPTS)/build_dxvk.sh && \
	    { [ "$(WINE_ARCH)" != "aarch64" ] || bash $(SCRIPTS)/build_dxvk_arm64x.sh; } && \
	    printf '%s\n' "$$mode" > "$@"; \
	fi

# DXVK is produced as a four-file side effect of the stamp recipe.  Give each
# packaged DLL an explicit rule so a clean checkout can resolve the assemble
# dependency before the stamp exists (the previous bare sentinel made CI stop
# with "No rule to make target .../d3d11.dll").  The size check also prevents
# packaging a partial or truncated DXVK install.
$(DXVK_ARTIFACTS): $(DXVK_STAMP)
	@test -s "$@" || { echo "ERROR: DXVK artifact missing after build: $@" >&2; exit 1; }

# ============================================================
# dxvk-modern — WineHua DXVK 2.6.2 compatibility profile (x64 + x86)
# ============================================================
.PHONY: dxvk-modern
dxvk-modern: $(DXVK_MODERN_STAMP)

$(DXVK_MODERN_STAMP): $(SCRIPTS)/build_dxvk_modern.sh $(SCRIPTS)/build_dxvk_modern_arm64x.sh $(DXVK_MODERN_SOURCE_INPUTS) $(SCRIPTS)/arm64x_build_cache.sh \
	$(SCRIPTS)/apply_dxvk_compat_patches.py $(wildcard $(ROOT)/patches/dxvk-modern/*.patch) $(ROOT)/docs/graphics/dxvk-runtime.lock.json \
	$(WINE_STAMPS)/wine-$(CONFIG)-$(WINE_ARCH) | $(STAMPS)
	@echo "=== dxvk modern 2.6 ($(WINE_ARCH)) ==="
	bash $(SCRIPTS)/build_dxvk_modern.sh
	@if [ "$(WINE_ARCH)" = "aarch64" ]; then bash $(SCRIPTS)/build_dxvk_modern_arm64x.sh; fi
	touch $@

$(DXVK_MODERN_ARTIFACTS): $(DXVK_MODERN_STAMP)
	@test -s "$@" || { echo "ERROR: DXVK Modern artifact missing after build: $@" >&2; exit 1; }
ifeq ($(BUILD_GUEST_VULKAN),1)
ASSEMBLE_GUEST_INPUTS += $(wildcard $(GUEST_VULKAN_SENTINEL))
endif

# ============================================================
# vkd3d-proton — x64 单图产物 (所有架构一致; arm64x 已放弃, 见上注释);
# explicit, default-off 2.6 limited-500K profile
# ============================================================
.PHONY: vkd3d-proton
vkd3d-proton: $(VKD3D_PROTON_STAMP)

$(VKD3D_PROTON_STAMP): $(SCRIPTS)/build_vkd3d_proton.sh $(VKD3D_PROTON_SOURCE_INPUTS) \
	$(WINE_STAMPS)/wine-$(CONFIG)-$(WINE_ARCH) | $(STAMPS)
	@echo "=== vkd3d-proton 2.6 limited-500K ($(WINE_ARCH)) ==="
	bash $(SCRIPTS)/build_vkd3d_proton.sh
	touch $@

$(VKD3D_PROTON_ARTIFACTS): $(VKD3D_PROTON_STAMP)
	@test -s "$@" || { echo "ERROR: VKD3D-Proton artifact missing after build: $@" >&2; exit 1; }

# ============================================================
# 默认目标
# ============================================================
.PHONY: all
all: hap

# FORCE: 伪目标，永远"过期"，让 make 总是进入 recipe
# recipe 内部的 find -newer 才是真正的增量判断
.PHONY: FORCE
FORCE:

# 确保 stamps 目录存在
$(STAMPS):
	mkdir -p $(STAMPS)

# 确保架构子目录存在
$(STAMPS)/arm64-v8a $(STAMPS)/x86_64:
	mkdir -p $@

# ============================================================
# host-vulkan — native Host Vulkan exact replay diagnostic
# ============================================================
.PHONY: host-vulkan
host-vulkan: $(foreach a,$(ARCHES),$(STAMPS)/$(a)/host-vulkan)

define host_vulkan_rule
.PHONY: host-vulkan-$(1)
host-vulkan-$(1): $$(STAMPS)/$(1)/host-vulkan

$$(STAMPS)/$(1)/host-vulkan: $(SCRIPTS)/build_ohos_host_vulkan.sh $(SCRIPTS)/env.sh \
	$(HOST_VULKAN_SOURCE) FORCE | $$(STAMPS)/$(1)
	@manifest="$(BUILD_DIR)/host_vulkan/$(1)/manifest.json"; \
	module="$(BUILD_DIR)/host_vulkan/$(1)/lib/libwinehua_host_heaven_replay.so"; \
	if [ -f $$@ ] && [ -f "$$$$manifest" ] && [ -f "$$$$module" ] && \
	    ! [ "$(SCRIPTS)/build_ohos_host_vulkan.sh" -nt $$@ ] && \
	    ! [ "$(HOST_VULKAN_SOURCE)" -nt $$@ ]; then \
	    echo "  [host-vulkan/$(1)] up to date"; \
	else \
	    NATIVE_ARCH=$(1) bash $(SCRIPTS)/build_ohos_host_vulkan.sh && touch $$@; \
	fi
endef
$(foreach a,arm64-v8a x86_64,$(eval $(call host_vulkan_rule,$(a))))

# ============================================================
# deps — 交叉编译依赖 → build/sysroot-ext/ (架构无关)
# ============================================================
.PHONY: deps
deps: $(STAMPS)/deps

# Always verify both Gecko directories before accepting dependency caches. The
# manifest mtime changes only when its pinned inputs change.
.PHONY: wine-gecko
wine-gecko: $(WINE_GECKO_MANIFEST)
$(WINE_GECKO_MANIFEST): $(WINE_GECKO_INPUTS) FORCE
	python3 $(SCRIPTS)/wine_gecko.py --cache $(BUILD_DIR)/wine-gecko --wine-source $(WINE_SRC)

$(STAMPS)/deps: $(WINE_GECKO_MANIFEST) $(SCRIPTS)/build_deps.sh $(SCRIPTS)/build_gnutls.sh $(SCRIPTS)/build_gstreamer.sh \
	$(SCRIPTS)/build_zlib_runtime.sh \
	$(MESA_OHOS_PATCH_INPUTS) \
	$(SCRIPTS)/build_ohos_guest_gfx.sh \
	$(SCRIPTS)/build_ohos_guest_vulkan.sh $(ROOT)/smoke/guest_vulkan_smoke.c \
	$(ROOT)/smoke/venus_sampled_image_probe.c \
	$(ROOT)/smoke/venus_depth_cube_probe.inc \
	$(ROOT)/smoke/venus_depth_cube_graphics_replay.inc \
	$(ROOT)/smoke/venus_fullscreen_triangle.vert \
	$(ROOT)/smoke/venus_heaven_material.vert \
	$(ROOT)/smoke/venus_heaven_material_replay.c \
	$(ROOT)/smoke/venus_depth_cube_golden.frag \
	$(ROOT)/smoke/venus_depth_cube_fail.spvasm \
	$(ROOT)/smoke/venus_storage_write.comp \
	$(ROOT)/smoke/venus_storage_read.comp \
	$(ROOT)/smoke/venus_image_fetch.comp \
	$(ROOT)/smoke/venus_combined_sample.comp \
	$(ROOT)/smoke/venus_dxvk_contract_sample.comp \
	$(ROOT)/smoke/venus_dxvk_contract_unknown_sample.comp \
	$(ROOT)/smoke/venus_dxvk_contract_spec_sample.comp \
	$(ROOT)/smoke/venus_dxvk_contract_vector_spec_sample.comp \
	$(ROOT)/smoke/venus_depth_array_compare.comp \
	$(ROOT)/smoke/venus_depth_cube_sample.comp \
	$(ROOT)/smoke/venus_depth_cube_compare.comp \
	$(ROOT)/smoke/venus_depth_cube_separated_compare.comp \
	$(ROOT)/smoke/venus_depth_cube_dxvk_contract_compare.spvasm \
	$(ROOT)/smoke/venus_depth_cube_array_sample.comp \
	$(ROOT)/smoke/venus_depth_cube_array_2d_compare.comp \
	$(ROOT)/smoke/venus_depth_cube_array_compare.comp \
	$(ROOT)/smoke/venus_spirv_replay.c \
	$(wildcard $(ROOT)/replay_spv/CS_*.remapped.spv) \
	$(ROOT)/smoke/venus_separated_sample.comp \
	$(SCRIPTS)/env.sh FORCE | $(STAMPS)
	@guest_gfx_ready=1; \
	if [ "$(BUILD_GUEST_GFX)" = "1" ]; then \
	    if [ ! -f "$(GUEST_GFX_SENTINEL)" ] || ! python3 "$(GUEST_GFX_BUILD_IDENTITY)" verify-bundle \
	        --install-root "$(dir $(GUEST_GFX_SENTINEL))" --arch "$(GUEST_ARCH)"; then \
	        guest_gfx_ready=0; \
	    fi; \
	fi; \
	guest_vulkan_ready=1; \
	if [ "$(BUILD_GUEST_VULKAN)" = "1" ] && [ ! -f "$(GUEST_VULKAN_SENTINEL)" ]; then \
	    guest_vulkan_ready=0; \
	fi; \
	mono_ready=1; \
	if [ "$(BUILD_WINE_MONO)" = "1" ] && [ ! -s "$(WINE_MONO_SENTINEL)" ]; then \
	    mono_ready=0; \
	fi; \
	if [ -f $@ ] && [ -f $(DEPS_SENTINEL) ] && [ -s $(ZLIB_RUNTIME_SENTINEL) ] && [ "$$guest_gfx_ready" = "1" ] && \
	    [ "$$guest_vulkan_ready" = "1" ] && [ "$$mono_ready" = "1" ] && \
	    ! [ "$(SCRIPTS)/build_ohos_guest_gfx.sh" -nt $@ ] && \
	    ! [ "$(SCRIPTS)/apply_mesa_ohos_patches.sh" -nt $@ ] && \
	    ! find $(ROOT)/patches/mesa -type f -name '*.patch' -newer $@ 2>/dev/null | grep -q . && \
	    ! [ "$(SCRIPTS)/build_ohos_guest_vulkan.sh" -nt $@ ] && \
	    ! [ "$(SCRIPTS)/build_gnutls.sh" -nt $@ ] && \
	    BUILD_DIR="$(BUILD_DIR)" bash "$(SCRIPTS)/build_gnutls.sh" --check-identity && \
	    ! [ "$(SCRIPTS)/build_gstreamer.sh" -nt $@ ] && \
	    ! [ "$(SCRIPTS)/build_deps.sh" -nt $@ ] && \
	    ! [ "$(SCRIPTS)/build_zlib_runtime.sh" -nt $@ ] && \
	    ! [ "$(SCRIPTS)/build_libffi.sh" -nt $@ ] && \
	    ! [ "$(SCRIPTS)/build_freetype.sh" -nt $@ ] && \
	    ! [ "$(SCRIPTS)/build_wayland.sh" -nt $@ ] && \
	    ! [ "$(SCRIPTS)/build_xkbcommon.sh" -nt $@ ] && \
	    ! [ "$(SCRIPTS)/build_xkbconfig.sh" -nt $@ ] && \
	    ! [ "$(ROOT)/smoke/guest_vulkan_smoke.c" -nt $@ ] && \
	    ! [ "$(ROOT)/smoke/venus_sampled_image_probe.c" -nt $@ ] && \
	    ! [ "$(ROOT)/smoke/venus_depth_cube_probe.inc" -nt $@ ] && \
	    ! [ "$(ROOT)/smoke/venus_depth_cube_graphics_replay.inc" -nt $@ ] && \
	    ! [ "$(ROOT)/smoke/venus_fullscreen_triangle.vert" -nt $@ ] && \
	    ! [ "$(ROOT)/smoke/venus_heaven_material.vert" -nt $@ ] && \
	    ! [ "$(ROOT)/smoke/venus_heaven_material_replay.c" -nt $@ ] && \
	    ! [ "$(ROOT)/smoke/venus_depth_cube_golden.frag" -nt $@ ] && \
	    ! [ "$(ROOT)/smoke/venus_depth_cube_fail.spvasm" -nt $@ ] && \
	    ! [ "$(ROOT)/smoke/venus_storage_write.comp" -nt $@ ] && \
	    ! [ "$(ROOT)/smoke/venus_storage_read.comp" -nt $@ ] && \
	    ! [ "$(ROOT)/smoke/venus_image_fetch.comp" -nt $@ ] && \
	    ! [ "$(ROOT)/smoke/venus_combined_sample.comp" -nt $@ ] && \
	    ! [ "$(ROOT)/smoke/venus_dxvk_contract_sample.comp" -nt $@ ] && \
	    ! [ "$(ROOT)/smoke/venus_depth_array_compare.comp" -nt $@ ] && \
	    ! [ "$(ROOT)/smoke/venus_depth_cube_sample.comp" -nt $@ ] && \
	    ! [ "$(ROOT)/smoke/venus_depth_cube_compare.comp" -nt $@ ] && \
	    ! [ "$(ROOT)/smoke/venus_depth_cube_separated_compare.comp" -nt $@ ] && \
	    ! [ "$(ROOT)/smoke/venus_depth_cube_dxvk_contract_compare.spvasm" -nt $@ ] && \
	    ! [ "$(ROOT)/smoke/venus_depth_cube_array_sample.comp" -nt $@ ] && \
	    ! [ "$(ROOT)/smoke/venus_depth_cube_array_2d_compare.comp" -nt $@ ] && \
	    ! [ "$(ROOT)/smoke/venus_depth_cube_array_compare.comp" -nt $@ ] && \
	    ! [ "$(ROOT)/smoke/venus_spirv_replay.c" -nt $@ ] && \
	    ! [ "$(ROOT)/smoke/venus_separated_sample.comp" -nt $@ ] && \
	    ! find $(ROOT)/thirdparty/freetype \
	           $(ROOT)/thirdparty/libffi \
	           $(ROOT)/thirdparty/wayland \
	           $(ROOT)/thirdparty/wayland-protocols \
	           $(ROOT)/thirdparty/libxml2 \
	           $(ROOT)/thirdparty/libxkbcommon \
	           $(ROOT)/thirdparty/xkeyboard-config \
	           $(ROOT)/thirdparty/mesa \
	           $(ROOT)/thirdparty/libdrm \
	           $(ROOT)/thirdparty/glib \
	           $(ROOT)/thirdparty/pcre2 \
	           $(ROOT)/thirdparty/gstreamer \
	           -newer $@ -type f \
	           \( -name '*.c' -o -name '*.h' -o -name '*.cpp' -o -name '*.cc' \
	              -o -name 'meson.build' -o -name 'CMakeLists.txt' \
	              -o -name 'configure' -o -name '*.py' -o -name '*.xml' \
	              -o -name '*.ac' -o -name 'Makefile.am' -o -name '*.m4' \) \
	           2>/dev/null | grep -q .; then \
	    echo "  [deps] up to date"; \
	else \
	    echo "=== deps ==="; \
	    bash $(SCRIPTS)/build_deps.sh && touch $@; \
	fi

# ============================================================
# wine — Wine 交叉编译 + wineserver
# ============================================================
.PHONY: wine
# wine stamp 按 WINE_ARCH 区分: 方案② (arm64 设备 + x86_64 wine) 与方案③ (aarch64)
# 的 NATIVE_ARCH 相同 (arm64-v8a), 共用 stamp 会让方案② 误用方案③ 的 stamp 跳过构建
# → assemble 找不到 wine-ohos-x86_64。方案① (NATIVE_ARCH=x86_64) 无冲突但同样带后缀。
wine: $(WINE_STAMPS)/wine-$(CONFIG)-$(WINE_ARCH)

WINE_DIAGNOSTIC_INPUTS := $(SCRIPTS)/wine_runtime_diagnostics.py $(SCRIPTS)/wine_runtime_diagnostics.h $(SCRIPTS)/verify_wine_overlay_stack.py $(SCRIPTS)/verify_x11_wine_config.py

# Focused Unix build uses the same ordered overlays and source identity checks.
.PHONY: wine-ntdll
wine-ntdll: $(WINE_DIAGNOSTIC_INPUTS)
	BUILD_DIR="$(BUILD_DIR)" bash $(SCRIPTS)/build_wine.sh --unix-modules ntdll

$(WINE_STAMPS)/wine-$(CONFIG)-$(WINE_ARCH): $(SCRIPTS)/build_wine.sh $(SCRIPTS)/wine_build_identity.py $(WINE_DIAGNOSTIC_INPUTS) $(SCRIPTS)/env.sh $(STAMPS)/deps FORCE | $(STAMPS)
	@mkdir -p "$(WINE_STAMPS)"
	@if [ -f "$@" ]; then mode=--check-cached-identity; else mode=--check-identity; fi; \
	    BUILD_DIR="$(BUILD_DIR)" bash "$(SCRIPTS)/build_wine.sh" "$$mode"
	@if [ -f $@ ] && [ -f $(WINE_SENTINEL) ] && \
	    ! [ "$(SCRIPTS)/build_wine.sh" -nt $@ ] && \
        ! find "$(WINE_SRC)" \
	           -newer $@ -type f \
	           \( -name '*.c' -o -name '*.h' -o -name '*.cpp' -o -name '*.cc' \
	              -o -name 'meson.build' -o -name 'CMakeLists.txt' \
	              -o -name 'configure' -o -name '*.ac' -o -name 'Makefile.am' \
	              -o -name '*.m4' -o -name '*.in' -o -name '*.rc' -o -name '*.spec' \) \
	           2>/dev/null | grep -q .; then \
	    echo "  [wine] up to date"; \
	else \
	    echo "=== wine ($(CONFIG)) ==="; \
	    bash $(SCRIPTS)/build_wine.sh && touch $@; \
	fi

# ============================================================
# fex — FEX arm64ec 模拟器 (arm64 原生 wine 转译 x86_64 应用, libarm64ecfex.dll)
# ============================================================
.PHONY: fex
# fex stamp 按 WINE_ARCH 隔离 (同 wine): 方案② (WINE_ARCH=x86_64, 不需要 fex)
# 会 skip-touch 该 stamp; 若与方案③ 共享, 方案③ 将复用方案② 的 stamp 永不构建
# fex → assemble 缺 libarm64ecfex.dll。skip-touch 分支同样不落共享 stamp。
fex: $(STAMPS)/fex-$(CONFIG)-$(WINE_ARCH)

FEX_BUILD_INPUTS := $(SCRIPTS)/build_fex.sh $(SCRIPTS)/env.sh $(SCRIPTS)/check_fex_build_identity.sh $(SCRIPTS)/fex_simd_runtime.py $(SCRIPTS)/patches/fex-backports.json $(wildcard $(SCRIPTS)/patches/fex-*.patch)
$(STAMPS)/fex-$(CONFIG)-$(WINE_ARCH): $(FEX_BUILD_INPUTS) FORCE | $(STAMPS)
	@if [ "$(WINE_ARCH)" = "x86_64" ]; then \
	    echo "  [fex] skip (x86_64)"; \
	    mkdir -p $(dir $@) && touch $@; \
	elif [ -f $@ ] && \
	    [ -f $(BUILD_DIR)/fex-ec/Bin/libarm64ecfex.dll ] && \
	    [ -f $(BUILD_DIR)/fex-pe/Bin/libwow64fex.dll ] && \
	    [ -s $(BUILD_DIR)/fex-simd-zero.json ] && \
	    BUILD_DIR="$(BUILD_DIR)" FEX_SRC="$(FEX_SRC)" bash "$(SCRIPTS)/check_fex_build_identity.sh" check "$@" && \
	    ! [ "$(SCRIPTS)/build_fex.sh" -nt $@ ] && \
	    ! [ "$(SCRIPTS)/patches/fex-wow64-synthetic-return.patch" -nt $@ ] && \
	    ! [ "$(SCRIPTS)/patches/fex-windows-jit-symbols.patch" -nt $@ ] && \
	    ! [ "$(SCRIPTS)/patches/fex-windows-crt-file-open.patch" -nt $@ ] && \
	    ! [ "$(SCRIPTS)/patches/fex-windows-jit-cost.patch" -nt $@ ] && \
	    ! [ "$(SCRIPTS)/patches/fex-windows-file-loading.patch" -nt $@ ] && \
	    ! find $(FEX_SRC) \
	           -newer $@ -type f \
	           \( -name '*.c' -o -name '*.cpp' -o -name '*.h' -o -name '*.S' \
	              -o -name 'CMakeLists.txt' -o -name '*.cmake' \) \
	           2>/dev/null | grep -q .; then \
	    echo "  [fex] up to date"; \
	else \
	    echo "=== fex ==="; \
	    BUILD_DIR="$(BUILD_DIR)" FEX_SRC="$(FEX_SRC)" bash $(SCRIPTS)/build_fex.sh && \
	    BUILD_DIR="$(BUILD_DIR)" FEX_SRC="$(FEX_SRC)" bash $(SCRIPTS)/check_fex_build_identity.sh write "$@" && touch $@; \
	fi

# ============================================================
# box64 — Box64 in-process 转译器 box64.so (box64+wine 方案②)
#         (arm64 设备 + x86_64 wine 全转译; NATIVE_ARCH=arm64-v8a + WINE_ARCH=x86_64)
# ============================================================
.PHONY: box64
# stamp 按 WINE_ARCH 隔离: 方案③ (WINE_ARCH=aarch64) skip-touch, 方案② 真构建;
# 共享 stamp 会让方案③ 的 skip-touch 掩盖方案② 的源码变更 (见 fex 注释)。
box64: $(STAMPS)/box64-$(CONFIG)-$(WINE_ARCH)

$(STAMPS)/box64-$(CONFIG)-$(WINE_ARCH): $(SCRIPTS)/build_box64.sh $(SCRIPTS)/env.sh FORCE | $(STAMPS)
	@if [ "$(WINE_ARCH)" = "aarch64" ] || [ "$(NATIVE_ARCH)" = "x86_64" ]; then \
	    echo "  [box64] skip (非 box64+wine 方案, WINE_ARCH=$(WINE_ARCH))"; \
	    mkdir -p $(dir $@) && touch $@; \
	elif [ -f $@ ] && \
	    [ -f $(ROOT)/entry/libs/arm64-v8a/box64.so ] && \
	    ! [ "$(SCRIPTS)/build_box64.sh" -nt $@ ] && \
	    ! find $(ROOT)/thirdparty/box64 \
	           -newer $@ -type f \
	           \( -name '*.c' -o -name '*.h' -o -name '*.S' -o -name '*.py' \
	              -o -name 'CMakeLists.txt' -o -name '*.cmake' \) \
	           2>/dev/null | grep -q .; then \
	    echo "  [box64] up to date"; \
	else \
	    echo "=== box64 (box64+wine) ==="; \
	    bash $(SCRIPTS)/build_box64.sh && touch $@; \
	fi

# ============================================================
# box64-wow64 — Box64 WoW64 DLL (arm64 原生 wine 方案③, wowbox64.dll)
#         (转译 32 位 x86 应用, HODLL 默认引擎; fex 的 libwow64fex.dll 同级备选)
# ============================================================
.PHONY: box64-wow64
# stamp 按 WINE_ARCH 隔离 (同 box64): 方案② skip-touch, 方案③ 真构建。
box64-wow64: $(STAMPS)/box64-wow64-$(CONFIG)-$(WINE_ARCH)

BOX64_WOW64_BUILD_INPUTS := $(SCRIPTS)/build_box64_wow64.sh $(SCRIPTS)/apply_box64_wow64_patches.py $(SCRIPTS)/env.sh $(ROOT)/docs/architecture/box64-wow64.lock.json $(wildcard $(ROOT)/patches/box64/*.patch)
$(STAMPS)/box64-wow64-$(CONFIG)-$(WINE_ARCH): $(BOX64_WOW64_BUILD_INPUTS) FORCE | $(STAMPS)
	@if [ "$(WINE_ARCH)" = "x86_64" ]; then \
	    echo "  [box64-wow64] skip (非 arm64 原生 wine, WINE_ARCH=x86_64)"; \
	    mkdir -p $(dir $@) && touch $@; \
	elif [ -f $@ ] && \
	    [ -f $(BUILD_DIR)/box64-pe/wowbox64-prefix/src/wowbox64-build/wowbox64.dll ] && \
	    ! [ "$(SCRIPTS)/build_box64_wow64.sh" -nt $@ ] && \
	    python3 $(SCRIPTS)/apply_box64_wow64_patches.py --verify-only \
	      --module $(BUILD_DIR)/box64-pe/wowbox64-prefix/src/wowbox64-build/wowbox64.dll >/dev/null 2>&1 && \
	    ! find $(ROOT)/thirdparty/box64 \
	           -newer $@ -type f \
	           \( -name '*.c' -o -name '*.h' -o -name '*.S' -o -name '*.py' \
	              -o -name 'CMakeLists.txt' -o -name '*.cmake' \) \
	           2>/dev/null | grep -q .; then \
	    echo "  [box64-wow64] up to date"; \
	else \
	    echo "=== box64-wow64 (wowbox64.dll) ==="; \
	    bash $(SCRIPTS)/build_box64_wow64.sh && touch $@; \
	fi

# ============================================================
# native — Native compositor 依赖 → entry/libs/ (架构相关)
# ============================================================
.PHONY: native
native: $(foreach a,$(ARCHES),$(STAMPS)/$(a)/native)

NATIVE_SENTINEL_arm64_v8a := $(ROOT)/entry/libs/arm64-v8a/libvirglrenderer.so.1
NATIVE_SENTINEL_x86_64    := $(ROOT)/entry/libs/x86_64/libvirglrenderer.so.1

define native_rule
.PHONY: native-$(1)
native-$(1): $$(STAMPS)/$(1)/native

$$(STAMPS)/$(1)/native: $(SCRIPTS)/build_native.sh $(SCRIPTS)/env.sh FORCE | $$(STAMPS)/$(1)
	@sentinel="$(NATIVE_SENTINEL_$(subst -,_,$(1)))"; \
	libs_dir="$(ROOT)/entry/libs/$(1)"; \
		if [ -f $$@ ] && [ -f "$$$$sentinel" ] && \
		    [ -f "$$$$libs_dir/libfreetype.so.6" ] && \
		    [ -f "$$$$libs_dir/libxkbcommon.so.0" ] && \
		    [ -f "$$$$libs_dir/libxml2.so.2" ] && \
		    [ -f "$$$$libs_dir/libwayland-server.so.0" ] && \
		    [ -f "$$$$libs_dir/libffi.so.8" ] && \
		    [ -f "$$$$libs_dir/libwinehua_vtest_server.so" ] && \
	    ! [ "$(SCRIPTS)/build_native.sh" -nt $$@ ] && \
	    ! [ "$(SCRIPTS)/apply_virglrenderer_ohos_patches.sh" -nt $$@ ] && \
	    ! find $(ROOT)/patches/virglrenderer -newer $$@ -type f -name '*.patch' 2>/dev/null | grep -q . && \
	    ! find $(ROOT)/thirdparty/wayland \
	           $(ROOT)/thirdparty/libffi \
	           $(ROOT)/thirdparty/libepoxy \
	           $(ROOT)/thirdparty/virglrenderer \
	           -newer $$@ -type f \
	           \( -name '*.c' -o -name '*.h' -o -name '*.cpp' -o -name '*.cc' \
	              -o -name 'meson.build' -o -name 'CMakeLists.txt' \
	              -o -name 'configure' -o -name '*.ac' -o -name 'Makefile.am' \) \
	           2>/dev/null | grep -q .; then \
	    echo "  [native/$(1)] up to date"; \
	else \
	    echo "=== native ($(1)) ==="; \
	    NATIVE_ARCH=$(1) bash $(SCRIPTS)/build_native.sh && touch $$@; \
	fi
endef
$(foreach a,arm64-v8a x86_64,$(eval $(call native_rule,$(a))))

# ============================================================
# assemble — 组装布局 (架构 + 设备类型相关)
# ============================================================
.PHONY: assemble
assemble: $(foreach a,$(ARCHES),$(STAMPS)/$(a)/assemble)

.PHONY: test-ci-release
test-ci-release:
	python3 $(ROOT)/host_tests/ci_release_test.py

define assemble_rule
.PHONY: assemble-$(1)

assemble-$(1): $$(STAMPS)/$(1)/assemble

$$(STAMPS)/$(1)/assemble: $(SCRIPTS)/assemble.sh $(SCRIPTS)/env.sh \
	$(WINE_GECKO_INPUTS) $(WINE_GECKO_MANIFEST) \
	$(SCRIPTS)/stamp_wine_builtin_identity.py \
	$(SCRIPTS)/source_build_contract.py $(SCRIPTS)/normalize_runtime_identity.py \
	$(ROOT)/docs/graphics/runtime-core.lock.json $(ROOT)/docs/graphics/texture-compat-runtime.lock.json \
	$(SOURCE_BUILD_MANIFEST) \
	$(DXVK_ARTIFACTS) $(DXVK_MODERN_ARTIFACTS) \
	$(VKD3D_PROTON_ARTIFACTS) $(SMOKE_PAYLOAD_MANIFEST) \
	$$(STAMPS)/deps $$(STAMPS)/wine-$(1)-$(WINE_ARCH) $$(STAMPS)/$(1)/native \
	$$(STAMPS)/$(1)/host-vulkan \
	$$(ASSEMBLE_GUEST_INPUTS) | $$(STAMPS)/$(1)
	@echo "=== assemble ($(1)) ==="
	NATIVE_ARCH=$(1) GUEST_ARCH=$(GUEST_ARCH) BUILD_GUEST_GFX=$(BUILD_GUEST_GFX) bash $(SCRIPTS)/assemble.sh
	@touch $$@
endef
$(foreach a,arm64-v8a x86_64,$(eval $(call assemble_rule,$(a))))

# arm64 assemble 额外依赖: 方案③ fex (libarm64ecfex.dll) + box64-wow64 (wowbox64.dll);
# 方案② box64 (box64.so)。各 target 内部按 WINE_ARCH skip。
# 32-bit PE DLL (i386-windows) 已由 wine 主构建 --enable-archs=i386 提供
$(STAMPS)/arm64-v8a/assemble: $(STAMPS)/fex-$(CONFIG)-$(WINE_ARCH) $(STAMPS)/box64-$(CONFIG)-$(WINE_ARCH) $(STAMPS)/box64-wow64-$(CONFIG)-$(WINE_ARCH)

# ============================================================
# hap — HAP 构建 + 签名 (统一 rawfile zip)
# ============================================================
# Stable output/cache paths: component changes, not app dates, name the ZIPs.
RELEASE_OFFLINE_DIR ?= $(BUILD_DIR)/release-offline
STEAM_ARCHIVE_CACHE ?= $(BUILD_DIR)/cache/steam-official
export RELEASE_OFFLINE_DIR STEAM_ARCHIVE_CACHE
.PHONY: release-offline-packages verify-release-offline-packages
release-offline-packages:
	python3 $(SCRIPTS)/prepare_windows_steam_offline.py --output-dir "$(RELEASE_OFFLINE_DIR)"

# For store App packaging through DevEco/direct Hvigor, run this final gate
# with RELEASE_HAP=/path/to/output.hap RELEASE_APP=/path/to/output.app.
verify-release-offline-packages:
	python3 $(SCRIPTS)/prepare_windows_steam_offline.py --verify-only --output-dir "$(RELEASE_OFFLINE_DIR)" $(if $(RELEASE_HAP),--hap "$(RELEASE_HAP)") $(if $(RELEASE_APP),--app "$(RELEASE_APP)")

.PHONY: app app-unsigned
app: assemble
	bash $(SCRIPTS)/package.sh app

app-unsigned: assemble
	bash $(SCRIPTS)/package.sh app-unsigned

.PHONY: hap
hap: assemble
	@echo "=== hap ($(CONFIG)) ==="
	bash $(SCRIPTS)/package.sh hap
	@echo ""
	@echo "HAP: $(ROOT)/entry/build/default/outputs/default/entry-default-signed.hap"
	@ls -lh $(ROOT)/entry/build/default/outputs/default/entry-default-signed.hap 2>/dev/null || true

# ============================================================
# arm64ec-release-gate — 拒绝 ARM64X/ARM64EC 生产构建静默退回 O0/Debug
# ============================================================
.PHONY: arm64ec-release-gate
arm64ec-release-gate:
	bash $(SCRIPTS)/check_arm64ec_release_gate.sh

# ============================================================
# test: 宿主机单元测试 (纯函数, 不依赖 OHOS SDK, 用宿主 g++ 编译)
# ============================================================
HOST_TEST_DIR := $(BUILD_DIR)/host_tests
FEX_SRC ?= $(ROOT)/thirdparty/fex

.PHONY: test-direct-viewport test-direct-session test-venus-present-retry test-wine-image-policy

test-wine-image-policy:
	@mkdir -p $(HOST_TEST_DIR)
	g++ -std=c++17 -Wall -Wextra -Werror -no-pie -I$(ROOT)/entry/src/main/cpp \
	    -o $(HOST_TEST_DIR)/wine_image_policy_test $(ROOT)/host_tests/wine_image_policy_test.cpp
	$(HOST_TEST_DIR)/wine_image_policy_test

test: test-wine-image-policy
.PHONY: test-wine-broker-argv test-wined3d-legacy-alpha
test: test-wine-broker-argv test-wined3d-legacy-alpha
test-wine-broker-argv:
	python3 $(ROOT)/host_tests/wine_broker_argv_test.py
test-wined3d-legacy-alpha:
	python3 $(ROOT)/host_tests/wined3d_legacy_alpha_test.py
.PHONY: test-venus-low-map
test-venus-low-map:
	python3 $(ROOT)/host_tests/venus_low_map_test.py

.PHONY: test-venus-native-present
test-venus-native-present:
	python3 $(ROOT)/host_tests/venus_native_present_test.py
	@mkdir -p $(HOST_TEST_DIR)
	g++ -std=c++17 -Wall -Wextra -Werror -pthread -I $(ROOT)/entry/src/main/cpp \
	    -o $(HOST_TEST_DIR)/queue_retirement_test $(ROOT)/host_tests/queue_retirement_test.cpp
	$(HOST_TEST_DIR)/queue_retirement_test

test-venus-present-retry:
	python3 $(ROOT)/host_tests/venus_present_retry_test.py

VIRGL_TEST_SOURCE ?= $(ROOT)/thirdparty/virglrenderer

.PHONY: test-hsl-pr78
test-hsl-pr78:
	@mkdir -p $(HOST_TEST_DIR)
	g++ -std=c++17 -Wall -Wextra -Werror $(ROOT)/host_tests/wine_cpu_policy_test.cpp -o $(HOST_TEST_DIR)/wine_cpu_policy_test
	$(HOST_TEST_DIR)/wine_cpu_policy_test
	python3 $(ROOT)/host_tests/dxvk_compat_patches_test.py
	python3 $(ROOT)/host_tests/dxvk9_backbuffer_preservation_test.py
	python3 $(ROOT)/host_tests/hsl_dxvk_publication_test.py
	python3 $(ROOT)/host_tests/venus_present_retry_test.py
	python3 $(ROOT)/host_tests/venus_present_deadline_test.py --source $(ROOT)/thirdparty/mesa --build-dir $(HOST_TEST_DIR)/venus-deadline
	python3 $(ROOT)/host_tests/venus_proxy_notification_test.py --source $(VIRGL_TEST_SOURCE) --build-dir $(HOST_TEST_DIR)/venus-proxy
	WINEHUA_VIRGL_MEMORY_SOURCE=$(VIRGL_TEST_SOURCE)/src/venus/vkr_device_memory.c python3 $(ROOT)/host_tests/virgl_explicit_readback_test.py
	python3 $(ROOT)/host_tests/virgl_present_sync_test.py
	python3 $(ROOT)/host_tests/shared_present_dispatch_test.py
	python3 $(ROOT)/host_tests/virgl_patch_application_test.py --source $(VIRGL_TEST_SOURCE)
	g++ -std=c++17 -Wall -Wextra -Werror -I $(ROOT)/entry/src/main/cpp $(ROOT)/host_tests/surface_queue_recovery_test.cpp -o $(HOST_TEST_DIR)/surface_queue_recovery_test
	$(HOST_TEST_DIR)/surface_queue_recovery_test
	python3 $(ROOT)/host_tests/surface_queue_rebuild_test.py

test-direct-session:
	@mkdir -p $(HOST_TEST_DIR)
	g++ -std=c++17 -Wall -Wextra -Werror -I $(ROOT)/host_tests/stubs -I $(ROOT)/entry/src/main/cpp \
	    -o $(HOST_TEST_DIR)/display_cadence_test $(ROOT)/host_tests/display_cadence_test.cpp
	$(HOST_TEST_DIR)/display_cadence_test
	g++ -std=c++17 -Wall -Wextra -Werror -I $(ROOT)/entry/src/main/cpp \
	    -o $(HOST_TEST_DIR)/direct_frame_stats_test $(ROOT)/host_tests/direct_frame_stats_test.cpp
	$(HOST_TEST_DIR)/direct_frame_stats_test
	g++ -std=c++17 -Wall -Wextra -I $(ROOT)/entry/src/main/cpp \
	    -o $(HOST_TEST_DIR)/graphics_policy_test $(ROOT)/host_tests/graphics_policy_test.cpp \
	    $(ROOT)/entry/src/main/cpp/graphics/graphics_profile.cpp \
	    $(ROOT)/entry/src/main/cpp/graphics/virgl_host_config.cpp
	$(HOST_TEST_DIR)/graphics_policy_test
	g++ -std=c++17 -Wall -Wextra -I $(ROOT)/entry/src/main/cpp -I $(ROOT)/entry/src/main/cpp/wine \
	    -o $(HOST_TEST_DIR)/direct_session_env_test $(ROOT)/host_tests/direct_session_env_test.cpp \
	    $(ROOT)/entry/src/main/cpp/proc/wine_spawn_compatibility.cpp \
	    $(ROOT)/entry/src/main/cpp/wine/env_profiles.cpp \
	    $(ROOT)/entry/src/main/cpp/wine/dll_overrides.cpp \
	    $(ROOT)/entry/src/main/cpp/graphics/graphics_profile.cpp
	$(HOST_TEST_DIR)/direct_session_env_test

test-direct-viewport:
	@mkdir -p $(HOST_TEST_DIR)
	g++ -std=c++17 -Wall -Wextra -Werror -I $(ROOT)/entry/src/main/cpp \
	    -o $(HOST_TEST_DIR)/direct_viewport_test $(ROOT)/host_tests/direct_viewport_test.cpp
	$(HOST_TEST_DIR)/direct_viewport_test

.PHONY: test-benchmark-statistics
test-benchmark-statistics:
	@mkdir -p $(HOST_TEST_DIR)
	g++ -std=c++17 -Wall -Wextra -Werror -o $(HOST_TEST_DIR)/benchmark_statistics_test $(ROOT)/host_tests/benchmark_statistics_test.cpp
	$(HOST_TEST_DIR)/benchmark_statistics_test

.PHONY: test
.PHONY: test-wine-server-build
test-wine-server-build:
	python3 $(ROOT)/host_tests/wine_server_build_test.py

test: test-wine-server-build

.PHONY: test-fex-strict-mul24
test-fex-strict-mul24:
	python3 $(ROOT)/host_tests/fex_strict_mul24_test.py --fex-src $(FEX_SRC)

.PHONY: test-fex-exact-store
test-fex-exact-store:
	python3 $(ROOT)/host_tests/fex_exact_store_test.py --fex-src $(FEX_SRC)
	python3 $(ROOT)/host_tests/fex_exact_store_diagnostics_test.py
	python3 $(ROOT)/host_tests/fex_build_identity_test.py

.PHONY: test-gamepad-bridge
test-gamepad-bridge:
	python3 $(ROOT)/host_tests/gamepad_bridge_test.py
	python3 $(ROOT)/host_tests/multiple_gamepads_test.py
	python3 $(ROOT)/host_tests/wine_multiple_gamepads_test.py

.PHONY: test-gpu-followup
test-gpu-followup:
	@mkdir -p $(HOST_TEST_DIR)
	g++ -std=c++17 -Wall -Wextra -Werror -I $(ROOT)/host_tests/stubs -I $(ROOT)/entry/src/main/cpp \
	    $(ROOT)/host_tests/texture_upload_stats_test.cpp $(ROOT)/entry/src/main/cpp/common/perf_utils.cpp \
	    -o $(HOST_TEST_DIR)/texture_upload_stats_test
	$(HOST_TEST_DIR)/texture_upload_stats_test
	python3 $(ROOT)/host_tests/gpu_owner_contract_test.py
	python3 $(ROOT)/host_tests/gpu_scene_input_test.py
	python3 $(ROOT)/host_tests/wine_build_identity_test.py
	python3 $(ROOT)/host_tests/wine_graphics_capabilities_test.py
	python3 $(ROOT)/host_tests/wine_make_identity_test.py

.PHONY: test-steam-gpu-contracts
test-steam-gpu-contracts:
	python3 $(ROOT)/host_tests/steam_gpu_contract_test.py

.PHONY: test-zc-binding-lifecycle
test-zc-binding-lifecycle:
	python3 $(ROOT)/host_tests/zc_binding_lifecycle_test.py

.PHONY: test-egl-multi-consumer
test-egl-multi-consumer:
	python3 $(ROOT)/host_tests/egl_multi_consumer_test.py

.PHONY: test-frame-loop-diagnostics test-cef-render-switches
test-frame-loop-diagnostics:
	@mkdir -p $(HOST_TEST_DIR)
	g++ -std=c++17 -Wall -Wextra -Werror -I $(ROOT)/entry/src/main/cpp \
	    -o $(HOST_TEST_DIR)/frame_loop_diagnostics_test $(ROOT)/host_tests/frame_loop_diagnostics_test.cpp
	$(HOST_TEST_DIR)/frame_loop_diagnostics_test

test-cef-render-switches:
	@mkdir -p $(HOST_TEST_DIR)
	g++ -std=c++17 -Wall -Wextra -Werror -I $(ROOT)/entry/src/main/cpp \
	    -o $(HOST_TEST_DIR)/cef_render_switches_test $(ROOT)/host_tests/cef_render_switches_test.cpp
	$(HOST_TEST_DIR)/cef_render_switches_test

.PHONY: test-wine-surface-region-lock
test-wine-surface-region-lock:
	python3 $(ROOT)/host_tests/wine_surface_region_lock_test.py

.PHONY: test-wine-patch-detection
test-wine-patch-detection:
	python3 $(ROOT)/host_tests/wine_patch_detection_test.py

.PHONY: test-wine-large-address-aware
test-wine-large-address-aware:
	python3 $(ROOT)/host_tests/wine_large_address_aware_test.py --wine-src $(WINE_SRC)

.PHONY: test-proton-stability
test-proton-stability:
	python3 $(ROOT)/host_tests/wine_proton_stability_test.py --wine-src $(WINE_SRC)
	python3 $(ROOT)/host_tests/spawn_log_metadata_test.py

.PHONY: test-broker-startup
test-broker-startup:
	python3 $(ROOT)/host_tests/broker_startup_contract_test.py --wine-src $(WINE_SRC)

.PHONY: test-wine-shm-state-cache
test-wine-shm-state-cache:
	python3 $(ROOT)/host_tests/wine_shm_state_cache_test.py --wine-src $(WINE_SRC)
	python3 $(ROOT)/host_tests/wayland_minimize_restore_test.py --wine-src $(WINE_SRC)
	python3 $(ROOT)/host_tests/wayland_client_remap_test.py --wine-src $(WINE_SRC)
	python3 $(ROOT)/host_tests/opengl_fshack_capability_test.py --wine-src $(WINE_SRC)
	python3 $(ROOT)/host_tests/opengl_reserved_texture_test.py --wine-src $(WINE_SRC)
	python3 $(ROOT)/host_tests/wine_activation_return_test.py --wine-src $(WINE_SRC)

.PHONY: test-prefix-registry
test-prefix-registry:
	@mkdir -p $(HOST_TEST_DIR)
	g++ -std=c++17 -Wall -Wextra -Werror -I $(ROOT)/entry/src/main/cpp \
	    -o $(HOST_TEST_DIR)/prefix_registry_test $(ROOT)/host_tests/prefix_registry_test.cpp
	$(HOST_TEST_DIR)/prefix_registry_test

.PHONY: test-relative-pointer
test-relative-pointer:
	python3 $(ROOT)/host_tests/relative_pointer_regression_test.py
	python3 $(ROOT)/host_tests/host_cursor_lock_test.py
	@mkdir -p $(HOST_TEST_DIR)
	g++ -std=c++17 -Wall -Wextra -Werror -Wno-unused-parameter -pthread \
	    -I $(ROOT)/host_tests/stubs -I $(ROOT)/entry/src/main/cpp \
	    $(ROOT)/host_tests/mouse_motion_queue_test.cpp \
	    $(ROOT)/entry/src/main/cpp/compositor/input/input_queue.cpp \
	    -o $(HOST_TEST_DIR)/mouse_motion_queue_test
	$(HOST_TEST_DIR)/mouse_motion_queue_test

.PHONY: test-text-input-focus
test-text-input-focus:
	bash $(SCRIPTS)/run_text_input_focus_tests.sh

test: test-relative-pointer test-text-input-focus

.PHONY: test-steam-client-args
test-steam-client-args:
	@mkdir -p $(HOST_TEST_DIR)
	g++ -std=c++17 -Wall -Wextra -Werror -I $(ROOT)/entry/src/main/cpp \
	    -o $(HOST_TEST_DIR)/steam_client_args_test $(ROOT)/host_tests/steam_client_args_test.cpp
	$(HOST_TEST_DIR)/steam_client_args_test

.PHONY: test-shm-upload-rows
test-shm-upload-rows:
	@mkdir -p $(HOST_TEST_DIR)
	g++ -std=c++17 -Wall -Wextra -Werror -I $(ROOT)/entry/src/main/cpp \
	    -o $(HOST_TEST_DIR)/shm_upload_rows_test $(ROOT)/host_tests/shm_upload_rows_test.cpp
	$(HOST_TEST_DIR)/shm_upload_rows_test

test: test-shm-upload-rows test-dll-overrides test-font-import test-wine-font-compat test-gpu-followup test-direct-viewport test-benchmark-statistics test-wine-surface-region-lock test-wine-patch-detection test-wine-large-address-aware test-proton-stability test-broker-startup test-wine-shm-state-cache test-prefix-registry test-steam-client-args test-shared-present-dispatch test-displayed-fps test-gamepad-bridge test-zc-binding-lifecycle test-egl-multi-consumer test-steam-gpu-contracts test-frame-loop-diagnostics test-cef-render-switches

	@mkdir -p $(HOST_TEST_DIR)
	g++ -std=c++17 -Wall -Wextra -I $(ROOT)/entry/src/main/cpp -I $(ROOT)/entry/src/main/cpp/wine \
	    -o $(HOST_TEST_DIR)/geometry_test \
	    $(ROOT)/host_tests/geometry_test.cpp \
	    $(ROOT)/entry/src/main/cpp/compositor/frame/geometry.cpp
	$(HOST_TEST_DIR)/geometry_test
	g++ -std=c++17 -Wall -Wextra -I $(ROOT)/entry/src/main/cpp -I $(ROOT)/entry/src/main/cpp/wine \
	    -o $(HOST_TEST_DIR)/blit_scaled_test \
	    $(ROOT)/host_tests/blit_scaled_test.cpp \
	    $(ROOT)/entry/src/main/cpp/compositor/frame/compositor_blit.cpp
	$(HOST_TEST_DIR)/blit_scaled_test
	g++ -std=c++17 -Wall -Wextra -I $(ROOT)/entry/src/main/cpp -I $(ROOT)/entry/src/main/cpp/wine \
	    -o $(HOST_TEST_DIR)/blit_clip_test \
	    $(ROOT)/host_tests/blit_clip_test.cpp \
	    $(ROOT)/entry/src/main/cpp/compositor/frame/compositor_blit.cpp
	$(HOST_TEST_DIR)/blit_clip_test
	g++ -std=c++17 -Wall -Wextra -I $(ROOT)/entry/src/main/cpp -I $(ROOT)/entry/src/main/cpp/wine \
	    -o $(HOST_TEST_DIR)/shm_frame_source_test \
	    $(ROOT)/host_tests/shm_frame_source_test.cpp \
	    $(ROOT)/entry/src/main/cpp/compositor/frame/shm_frame_source.cpp
	$(HOST_TEST_DIR)/shm_frame_source_test
	g++ -std=c++17 -Wall -Wextra -I $(ROOT)/entry/src/main/cpp -I $(ROOT)/entry/src/main/cpp/wine \
	    -o $(HOST_TEST_DIR)/zorder_test \
	    $(ROOT)/host_tests/zorder_test.cpp
	$(HOST_TEST_DIR)/zorder_test
	g++ -std=c++17 -Wall -Wextra -I $(ROOT)/entry/src/main/cpp -I $(ROOT)/entry/src/main/cpp/wine \
	    -o $(HOST_TEST_DIR)/env_spec_test \
	    $(ROOT)/host_tests/env_spec_test.cpp \
	    $(ROOT)/entry/src/main/cpp/wine/env_spec.cpp
	$(HOST_TEST_DIR)/env_spec_test
	g++ -std=c++17 -Wall -Wextra -I $(ROOT)/entry/src/main/cpp -I $(ROOT)/entry/src/main/cpp/wine \
	    -o $(HOST_TEST_DIR)/env_baseline_test \
	    $(ROOT)/host_tests/env_baseline_test.cpp
	$(HOST_TEST_DIR)/env_baseline_test
	g++ -std=c++17 -Wall -Wextra -I $(ROOT)/entry/src/main/cpp -I $(ROOT)/entry/src/main/cpp/wine \
	    -o $(HOST_TEST_DIR)/input_state_test \
	    $(ROOT)/host_tests/input_state_test.cpp \
	    $(ROOT)/entry/src/main/cpp/compositor/input/input_state_tracker.cpp
	$(HOST_TEST_DIR)/input_state_test
	g++ -std=c++17 -Wall -Wextra -I $(ROOT)/entry/src/main/cpp -I $(ROOT)/entry/src/main/cpp/wine \
	    -o $(HOST_TEST_DIR)/toplevel_event_test \
	    $(ROOT)/host_tests/toplevel_event_test.cpp
	$(HOST_TEST_DIR)/toplevel_event_test
	g++ -std=c++17 -Wall -Wextra -I $(ROOT)/entry/src/main/cpp -I $(ROOT)/entry/src/main/cpp/wine \
	    -o $(HOST_TEST_DIR)/presenter_common_test \
	    $(ROOT)/host_tests/presenter_common_test.cpp
	$(HOST_TEST_DIR)/presenter_common_test
	g++ -std=c++17 -Wall -Wextra -I $(ROOT)/entry/src/main/cpp -I $(ROOT)/entry/src/main/cpp/wine \
	    -o $(HOST_TEST_DIR)/controller_merge_test \
	    $(ROOT)/host_tests/controller_merge_test.cpp \
	    $(ROOT)/entry/src/main/cpp/input/controller/controller_hub.cpp
	$(HOST_TEST_DIR)/controller_merge_test
	g++ -std=c++17 -Wall -Wextra -I $(ROOT)/entry/src/main/cpp -I $(ROOT)/entry/src/main/cpp/wine \
	    -o $(HOST_TEST_DIR)/display_policy_test \
	    $(ROOT)/host_tests/display_policy_test.cpp
	$(HOST_TEST_DIR)/display_policy_test


# ============================================================
# clean
# ============================================================
.PHONY: clean
clean:
	@echo "=== clean ==="
	rm -rf $(BUILD_DIR)
	rm -f $(ROOT)/entry/libs/arm64-v8a/*.so*
	rm -f $(ROOT)/entry/libs/arm64-v8a/virgl_test_server
	rm -f $(ROOT)/entry/libs/x86_64/*.so*
	rm -f $(ROOT)/entry/libs/x86_64/virgl_test_server
	rm -rf $(ROOT)/entry/build
	rm -f $(ROOT)/entry/src/main/resources/rawfile/wine-data.zip
	@echo "  已清理所有中间产物"

# ============================================================
# 帮助
# ============================================================
.PHONY: help
help:
	@echo "用法: make [target] [NATIVE_ARCH=x86_64|arm64-v8a]"
	@echo ""
	@echo "默认: NATIVE_ARCH=x86_64"
	@echo "SDK: target=$(TARGET_SDK_VERSION), compatible=$(COMPATIBLE_SDK_VERSION)"
	@echo ""
	@echo "全部构建:"
	@echo "  make                                          # 默认配置全量 → HAP"
	@echo "  make NATIVE_ARCH=arm64-v8a                    # ARM64 (方案② box64+wine: 加 WINE_ARCH=x86_64)"
	@echo "  make NATIVE_ARCH=x86_64                       # x86_64 (方案①)"
	@echo ""
	@echo "单模块:"
	@echo "  make deps      # 交叉编译依赖 → sysroot-ext"
	@echo "  make wine      # Wine + wineserver"
	@echo "  make fex       # FEX 模拟器 DLL (arm64 转译 x64/x86 应用)"
	@echo "  make box64     # Box64 in-process 转译器 box64.so (box64+wine 方案②)"
	@echo "  make box64-wow64 # Box64 WoW64 DLL wowbox64.dll (arm64 原生方案③, HODLL)"
	@echo "  make native    # Native compositor 依赖"
	@echo "  make host-vulkan # Host Vulkan exact replay"
	@echo "  make assemble  # 组装布局"
	@echo "  make hap       # HAP 打包 + 签名"
	@echo "  make arm64ec-release-gate # 检查 ARM64X/ARM64EC 构建不是 O0/Debug"
	@echo ""
	@echo "每个架构:"
	@echo "  make native-x86_64  make native-arm64-v8a"
	@echo ""
	@echo "清理:"
	@echo "  make clean     # 删除所有中间产物"
	@echo ""
	@echo "产物统一在 build/ 下"

# ============================================================
# hap-unsigned — VPP CI/本地无签名通道 (proton 测试分支保留)
# Public CI has no device signing material. Never disguise unsigned output.
# ============================================================
.PHONY: hap-unsigned
hap-unsigned: assemble
	@echo "=== hap-unsigned ($(CONFIG)) ==="
	bash $(SCRIPTS)/package.sh hap-unsigned
	@echo ""
	@echo "HAP(unsigned): $(ROOT)/entry/build/default/outputs/default/entry-default-unsigned.hap"
	@ls -lh $(ROOT)/entry/build/default/outputs/default/entry-default-unsigned.hap 2>/dev/null || true

.PHONY: test-shared-present-dispatch test-displayed-fps
test-shared-present-dispatch:
	python3 $(ROOT)/host_tests/shared_present_dispatch_test.py

test-displayed-fps:
	@mkdir -p $(HOST_TEST_DIR)
	g++ -std=c++17 -Wall -Wextra -Werror -pthread -I $(ROOT)/entry/src/main/cpp \
	    -o $(HOST_TEST_DIR)/displayed_fps_test $(ROOT)/host_tests/displayed_fps_test.cpp
	$(HOST_TEST_DIR)/displayed_fps_test

.PHONY: test-dll-overrides test-font-import test-arm64ec-seh
test-arm64ec-seh:
	python3 $(ROOT)/host_tests/seh_exit_thunk_test.py --wine-src $(WINE_SRC) \
	    --toolchain $(if $(LLVM_MINGW),$(LLVM_MINGW),$(ROOT)/.temp/llvm-mingw-20260826-ucrt-ubuntu-22.04-x86_64)/bin

test-dll-overrides:
	@mkdir -p $(HOST_TEST_DIR)
	g++ -std=c++17 -Wall -Wextra -I $(ROOT)/entry/src/main/cpp -I $(ROOT)/entry/src/main/cpp/wine \
	    -o $(HOST_TEST_DIR)/dll_overrides_test $(ROOT)/host_tests/dll_overrides_test.cpp \
	    $(ROOT)/entry/src/main/cpp/wine/dll_overrides.cpp \
	    $(ROOT)/entry/src/main/cpp/wine/env_profiles.cpp \
	    $(ROOT)/entry/src/main/cpp/graphics/graphics_profile.cpp
	$(HOST_TEST_DIR)/dll_overrides_test

test-font-import:
	python3 $(ROOT)/host_tests/font_zip_test.py
	python3 $(ROOT)/host_tests/font_import_transaction_test.py
	python3 $(ROOT)/host_tests/runtime_library_guard_test.py
	python3 $(ROOT)/host_tests/wine_audio_contract_test.py

.PHONY: test-wine-process-font-aa
test: test-wine-process-font-aa
test-wine-process-font-aa:
	python3 $(ROOT)/host_tests/wine_process_font_aa_test.py

.PHONY: test-wine-language-launch
test: test-wine-language-launch
test-wine-language-launch:
	python3 $(ROOT)/host_tests/wine_language_launch_test.py

.PHONY: test-opengl-wow64-buffer-flush
test: test-opengl-wow64-buffer-flush

.PHONY: test-opengl-present-storage test-virgl-gl31-contracts
test: test-opengl-present-storage test-virgl-gl31-contracts
test-opengl-present-storage:
	python3 $(ROOT)/host_tests/virgl_explicit_present_test.py
	python3 $(ROOT)/host_tests/pbuffer_front_storage_test.py
test-virgl-gl31-contracts:
	python3 $(ROOT)/host_tests/virgl_ubo_sysval_test.py
	python3 $(ROOT)/host_tests/virgl_conditional_render_test.py
	python3 $(ROOT)/host_tests/virgl_socket_transaction_test.py
test-opengl-wow64-buffer-flush:
	python3 $(ROOT)/host_tests/opengl_wow64_buffer_flush_test.py --wine-src $(WINE_SRC)

.PHONY: test-wine-font-compat
test-wine-font-compat:
	python3 $(ROOT)/host_tests/wine_font_compat_test.py --wine-src $(WINE_SRC)

.PHONY: test-wined3d-pixel-format test-winehua-perf test-wine-performance-summary
test-wined3d-pixel-format:
	python3 $(ROOT)/host_tests/wined3d_pixel_format_test.py --wine-src $(WINE_SRC)

test-winehua-perf: test-wine-performance-summary

test-wine-performance-summary:
	python3 $(ROOT)/host_tests/winehua_perf_test.py --wine-src $(WINE_SRC)
	python3 $(ROOT)/host_tests/winehua_perf_boundary_test.py --wine-src $(WINE_SRC)
	python3 $(ROOT)/host_tests/winehua_upload_perf_test.py --wine-src $(WINE_SRC)

.PHONY: test-wined3d-discard-map
test: test-wined3d-discard-map
test-wined3d-discard-map:
	python3 $(ROOT)/host_tests/wined3d_discard_map_test.py --wine-src $(WINE_SRC)

.PHONY: test-wined3d-dynamic-sysmem
test: test-wined3d-dynamic-sysmem
test-wined3d-dynamic-sysmem:
	python3 $(ROOT)/host_tests/wined3d_dynamic_sysmem_test.py --wine-src $(WINE_SRC)

.PHONY: test-virgl-shared-low-map
test: test-virgl-shared-low-map
test-virgl-shared-low-map:
	python3 $(ROOT)/host_tests/virgl_shared_low_map_test.py --wine-src $(WINE_SRC)

.PHONY: test-fex-wow64-synthetic-return
test-fex-wow64-synthetic-return:
	python3 $(ROOT)/host_tests/fex_wow64_synthetic_return_test.py

.PHONY: test-fex-jit-symbols
test-fex-jit-symbols:
	python3 $(ROOT)/host_tests/fex_jit_symbols_test.py

.PHONY: test-fex-crt-file-open
test-fex-crt-file-open:
	python3 $(ROOT)/host_tests/fex_crt_file_open_test.py

.PHONY: test-winebus-ohos-poll
test: test-winebus-ohos-poll
test-winebus-ohos-poll:
	python3 $(ROOT)/host_tests/winebus_ohos_poll_test.py --wine-src $(WINE_SRC)

.PHONY: test-winehua-wgl-lock-wait
test: test-winehua-wgl-lock-wait
test-winehua-wgl-lock-wait:
	python3 $(ROOT)/host_tests/winehua_wgl_lock_wait_test.py --wine-src $(WINE_SRC)

.PHONY: test-controller-canonical
test: test-controller-canonical
test-controller-canonical:
	@mkdir -p $(HOST_TEST_DIR)
	g++ -std=c++17 -Wall -Wextra -Werror -I $(ROOT)/entry/src/main/cpp \
	    $(ROOT)/host_tests/controller_merge_test.cpp $(ROOT)/entry/src/main/cpp/input/controller/controller_hub.cpp \
	    -o $(HOST_TEST_DIR)/controller_merge_test
	$(HOST_TEST_DIR)/controller_merge_test
	python3 $(ROOT)/host_tests/controller_protocol_test.py --wine-src $(WINE_SRC)

.PHONY: test-fex-jit-cost
test-fex-jit-cost:
	python3 $(ROOT)/host_tests/fex_jit_cost_test.py

.PHONY: test-fex-windows-file-loading
test-fex-windows-file-loading:
	python3 $(ROOT)/host_tests/fex_windows_file_loading_test.py

.PHONY: test-fex-fault-boundaries
test: test-fex-fault-boundaries
test-fex-fault-boundaries:
	python3 $(ROOT)/host_tests/fex_fault_boundary_test.py


# Real phone fork/SIGCHLD plus production registry and sandbox liveness.
.PHONY: test-process-lifecycle
test: test-process-lifecycle
test-process-lifecycle:
	@mkdir -p $(HOST_TEST_DIR)
	g++ -std=c++17 -Wall -Wextra -Werror -pthread -I $(ROOT)/host_tests/process_stubs -I $(ROOT)/entry/src/main/cpp \
	    $(ROOT)/host_tests/process_lifecycle_test.cpp $(ROOT)/entry/src/main/cpp/proc/wine_process.cpp \
	    -Wl,--wrap=fopen -o $(HOST_TEST_DIR)/process_lifecycle_test
	$(HOST_TEST_DIR)/process_lifecycle_test

.PHONY: test-wine-layered-child
test: test-wine-layered-child
test-wine-layered-child:
	python3 $(ROOT)/host_tests/wine_layered_child_test.py --wine-src $(WINE_SRC)

.PHONY: test-wine-direct-early-wsi
test: test-wine-direct-early-wsi
test-wine-direct-early-wsi:
	python3 $(ROOT)/host_tests/wine_direct_early_wsi_test.py --wine-src $(WINE_SRC)

.PHONY: test-direct-drawable-ipc
test: test-direct-drawable-ipc
test-direct-drawable-ipc:
	python3 $(ROOT)/host_tests/direct_drawable_ipc_test.py

.PHONY: test-fex-vm-contract
test: test-fex-vm-contract
test-fex-vm-contract:
	python3 $(ROOT)/host_tests/fex_vm_contract_test.py

.PHONY: test-wine-vm-diagnostics
test: test-wine-vm-diagnostics
test-wine-vm-diagnostics:
	python3 $(ROOT)/host_tests/wine_vm_diagnostics_test.py

.PHONY: test-wine-network-contract
test: test-wine-network-contract
test-wine-network-contract:
	python3 $(ROOT)/host_tests/wine_network_contract_test.py


.PHONY: native-entry-check
.PHONY: test-stderr-forwarding
test: test-stderr-forwarding
test-stderr-forwarding:
	python3 $(ROOT)/host_tests/stderr_forwarding_test.py

NATIVE_CHECK_PRODUCT ?= default
NATIVE_CHECK_MODE ?= debug
native-entry-check:
	$(TOOL_HOME)/sdk/default/openharmony/native/build-tools/cmake/bin/cmake --build \
	    $(ROOT)/entry/.cxx/$(NATIVE_CHECK_PRODUCT)/default/$(NATIVE_CHECK_MODE)/$(NATIVE_ARCH) \
	    --target entry virgl_child wine_child -j4

.PHONY: test-compositor-migration test-text-input-lifecycle
test: test-compositor-migration test-text-input-lifecycle
test-compositor-migration:
	python3 $(ROOT)/host_tests/compositor_migration_test.py
test-text-input-lifecycle:
	bash $(ROOT)/scripts/run_text_input_unit_tests.sh

.PHONY: graphics-contract-check graphics-migration-check
graphics-contract-check:
	bash $(ROOT)/scripts/verify_graphics_contract.sh
graphics-migration-check: graphics-contract-check test-compositor-migration test-process-lifecycle test-text-input-lifecycle
	@test -n "$(GFX_EFFECTIVE_WINE)" -a -n "$(GFX_EFFECTIVE_VIRGL)" || (echo 'Set GFX_EFFECTIVE_WINE and GFX_EFFECTIVE_VIRGL to clean pinned sources plus registered overlays'; exit 1)
	bash $(ROOT)/scripts/verify_graphics_contract.sh --wine-source "$(GFX_EFFECTIVE_WINE)" --virgl-source "$(GFX_EFFECTIVE_VIRGL)" --behavior

.PHONY: test-gl-present-failure test-virgl-present-sync test-mf-nonshared
test-gl-present-failure:
	python3 $(ROOT)/host_tests/gl_present_failure_test.py
test-virgl-present-sync:
	python3 $(ROOT)/host_tests/virgl_present_sync_test.py
test-mf-nonshared:
	python3 $(ROOT)/host_tests/mf_nonshared_retry_test.py --source "$(GFX_EFFECTIVE_WINE)"
graphics-migration-check: test-gl-present-failure test-virgl-present-sync test-renderer-lifecycle

.PHONY: test-virgl-present-context
test-virgl-present-context:
	@test -n "$(GFX_EFFECTIVE_VIRGL)" || (echo 'Set GFX_EFFECTIVE_VIRGL to the pinned VirGL source plus managed patches'; exit 1)
	python3 $(ROOT)/host_tests/virgl_present_context_test.py --source "$(GFX_EFFECTIVE_VIRGL)"
graphics-migration-check: test-virgl-present-context

.PHONY: test-zink-shadow-buffer test-zink-shadow-image test-zink-shadow-transfers
GFX_MESA_GIT ?= $(ROOT)/thirdparty/mesa
test-zink-shadow-buffer:
	python3 $(ROOT)/host_tests/zink_shadow_buffer_test.py --mesa-git "$(GFX_MESA_GIT)"
test-zink-shadow-image:
	python3 $(ROOT)/host_tests/zink_shadow_image_test.py --mesa-git "$(GFX_MESA_GIT)"
test-zink-shadow-transfers: test-zink-shadow-buffer test-zink-shadow-image
graphics-migration-check: test-zink-shadow-transfers

.PHONY: test-renderer-scopes
test-renderer-scopes:
	python3 $(ROOT)/host_tests/renderer_scope_test.py

.PHONY: test-renderer-lifecycle
test-renderer-lifecycle:
	python3 $(ROOT)/host_tests/renderer_lifecycle_test.py

.PHONY: migration-virgl-build migration-mf-build
migration-virgl-build:
	@test -n "$(GFX_VIRGL_BUILD)" || (echo 'Set GFX_VIRGL_BUILD to the configured isolated ARM64 build'; exit 1)
	ninja -C "$(GFX_VIRGL_BUILD)" -j4
migration-mf-build:
	@test -n "$(GFX_MF_BUILD)" -a -n "$(GFX_LLVM_MINGW)" || (echo 'Set GFX_MF_BUILD and GFX_LLVM_MINGW'; exit 1)
	PATH="$(GFX_LLVM_MINGW)/bin:$$PATH" $(MAKE) -C "$(GFX_MF_BUILD)" -j4 dlls/mfplat/all

# Focused unsigned release candidate from an already staged native Wine/FEX
# runtime. Full builds continue through hap/assemble; this avoids restaging an
# old payload over locally validated module replacements during migration QA.
.PHONY: migration-hap-check
migration-hap-check: graphics-contract-check
	python3 $(ROOT)/host_tests/runtime_normalize_test.py
	python3 $(ROOT)/scripts/normalize_runtime_identity.py --libs $(ROOT)/entry/libs --rawfile $(ROOT)/entry/src/main/resources/rawfile --strip $(TOOL_HOME)/sdk/default/openharmony/native/llvm/bin/llvm-strip
	python3 $(ROOT)/scripts/runtime_library_guard.py $(ROOT)/entry/libs/$(NATIVE_ARCH) $(ROOT)/entry/src/main/resources/rawfile/wine-data.zip
	python3 $(ROOT)/scripts/check_runtime_components.py --payload $(ROOT)/entry/src/main/resources/rawfile/wine-data.zip
	bash $(TOOL_HOME)/bin/hvigorw --mode module -p module=entry@default -p product=proRelease -p buildMode=release assembleHap --no-daemon
	python3 $(ROOT)/scripts/runtime_library_guard.py $(ROOT)/entry/build/proRelease/outputs/default/entry-default-unsigned.hap
	python3 $(ROOT)/scripts/check_runtime_components.py --hap $(ROOT)/entry/build/proRelease/outputs/default/entry-default-unsigned.hap
	bash $(ROOT)/scripts/verify_graphics_contract.sh --hap $(ROOT)/entry/build/proRelease/outputs/default/entry-default-unsigned.hap --native-output-dir $(ROOT)/entry/build/proRelease/intermediates/stripped_native_libs/default/$(NATIVE_ARCH)
	python3 $(ROOT)/host_tests/graphics_package_identity_test.py --hap $(ROOT)/entry/build/proRelease/outputs/default/entry-default-unsigned.hap

.PHONY: test-xdg-resource-lifecycle
test-xdg-resource-lifecycle:
	python3 $(ROOT)/host_tests/xdg_resource_lifecycle_test.py
	python3 $(ROOT)/host_tests/xdg_popup_test.py
	python3 $(ROOT)/host_tests/subsurface_resource_test.py
graphics-migration-check: test-xdg-resource-lifecycle

.PHONY: test-program-compat
test: test-program-compat
test-program-compat:
	mkdir -p $(ROOT)/build/host_tests
	$(CXX) -std=c++17 -Wall -Wextra -Werror -I$(ROOT)/entry/src/main/cpp $(ROOT)/host_tests/program_compat_test.cpp $(ROOT)/entry/src/main/cpp/wine/dll_overrides.cpp -o $(ROOT)/build/host_tests/program_compat_test
	$(ROOT)/build/host_tests/program_compat_test

# Self-contained ICU is part of the ARM64 Wine payload, including upgrades.
# A new build resolves a fixed source commit; offline callers may provide its
# verified archive or a repository containing that commit.
ICU_COMPAT_OUTPUT ?= $(BUILD_DIR)/icu-compat/output
export ICU_COMPAT_OUTPUT
ICU_COMPAT_INPUTS := $(SCRIPTS)/build_icu_compat.sh $(SCRIPTS)/icu_compat_runtime.py $(SCRIPTS)/fex_simd_runtime.py $(SCRIPTS)/env.sh
.PHONY: icu-compat
icu-compat: $(STAMPS)/icu-compat-$(CONFIG)-$(WINE_ARCH)
$(STAMPS)/icu-compat-$(CONFIG)-$(WINE_ARCH): $(ICU_COMPAT_INPUTS) FORCE | $(STAMPS)
	@if [ "$(WINE_ARCH)" != aarch64 ]; then \
	    mkdir -p $(dir $@); test -f $@ || touch $@; \
	elif [ -f $@ ] && \
	    ! [ "$(SCRIPTS)/build_icu_compat.sh" -nt $@ ] && \
	    ! [ "$(SCRIPTS)/icu_compat_runtime.py" -nt $@ ] && \
	    ! [ "$(SCRIPTS)/fex_simd_runtime.py" -nt $@ ] && \
	    ! [ "$(SCRIPTS)/env.sh" -nt $@ ] && \
	    python3 $(SCRIPTS)/icu_compat_runtime.py check --output "$(ICU_COMPAT_OUTPUT)"; then \
	    echo '  [icu-compat] up to date'; \
	else \
	    bash $(SCRIPTS)/build_icu_compat.sh && touch $@; \
	fi
ifeq ($(WINE_ARCH),aarch64)
$(STAMPS)/arm64-v8a/assemble: $(STAMPS)/icu-compat-$(CONFIG)-$(WINE_ARCH) $(ICU_COMPAT_INPUTS) $(SCRIPTS)/fex_simd_runtime.py
endif

.PHONY: simd-zero-probes
simd-zero-probes:
	bash $(SCRIPTS)/build_simd_probes.sh

.PHONY: test-wine-runtime-diagnostics
test: test-wine-runtime-diagnostics
test-wine-runtime-diagnostics:
	python3 $(ROOT)/host_tests/wine_runtime_diagnostics_test.py

.PHONY: test-gstreamer-native
test: test-gstreamer-native
test-gstreamer-native:
	python3 $(ROOT)/host_tests/gstreamer_native_plugins_test.py
.PHONY: test-winhttp-wininet-connect test-dnsapi-musl-transport test-nettle-arm64-dispatch
test-wine-network-contract: test-winhttp-wininet-connect test-dnsapi-musl-transport test-nettle-arm64-dispatch

test-winhttp-wininet-connect:
	python3 $(ROOT)/host_tests/winhttp_wininet_connect_test.py --wine-src $(WINE_SRC)

test-dnsapi-musl-transport:
	python3 $(ROOT)/host_tests/dnsapi_musl_transport_test.py --wine-src $(WINE_SRC)

test-nettle-arm64-dispatch:
	python3 $(ROOT)/host_tests/nettle_arm64_dispatch_test.py

# Targeted TLS dependency validation without rebuilding unrelated deps.
.PHONY: gnutls
gnutls:
	BUILD_DIR="$(BUILD_DIR)" bash "$(SCRIPTS)/build_gnutls.sh"

# ============================================================
# display-libs — 显示路线 host 侧基础库 (wlroots/Xwayland 消费)
#   架构相关 → build/host-ext/<NATIVE_ARCH> (侧别纪律见 .claude/rules/build-and-log.md)
# ============================================================
.PHONY: display-libs
display-libs: $(foreach a,$(ARCHES),$(STAMPS)/$(a)/display-libs)

define display_libs_rule
.PHONY: display-libs-$(1)
display-libs-$(1): $$(STAMPS)/$(1)/display-libs

$$(STAMPS)/$(1)/display-libs: $(SCRIPTS)/build_display_libs.sh $(SCRIPTS)/env.sh FORCE | $$(STAMPS)/$(1)
	@NATIVE_ARCH=$(1) bash $(SCRIPTS)/build_display_libs.sh && touch $$@
endef
$(foreach a,arm64-v8a x86_64,$(eval $(call display_libs_rule,$(a))))

# ============================================================
# display-route — M0 显示路线构建链 (全部 host 侧, 依赖顺序执行)
#   xcb 栈 → libX11/libXext → native (wayland .so + host pc + 头) → wlroots
#   → Xwayland (libxwayland_ohos.so, NCP 形态)
#   各脚本自带就绪守卫。曾经的 FORCE (每次重跑做增量校验) 与 assemble 前置
#   组合后 = assemble 永不跳过 → 每轮 make hap 重打包 wine-data.zip, sha 随
#   strip/smoke 载荷时间戳漂移, 设备端升级卡每次重装必弹 (任务 #164,
#   2026-10-17 拔除)。改脚本/stamp 触发; xcb/xserver 源码级变更需显式
#   `make display-route` (脚本内部哨兵随后接管增量)。
#   (M1 时在此追加 SIDE=guest 变体, 供 winex11.drv 消费)
# ============================================================
.PHONY: display-route
display-route: $(foreach a,$(ARCHES),$(STAMPS)/$(a)/display-route)

define display_route_rule
.PHONY: display-route-$(1)
display-route-$(1): $$(STAMPS)/$(1)/display-route

$$(STAMPS)/$(1)/display-route: $$(STAMPS)/$(1)/display-libs $(SCRIPTS)/build_xcb_stack.sh $(SCRIPTS)/build_x11_client.sh $(SCRIPTS)/build_native.sh $(SCRIPTS)/build_wlroots.sh $(SCRIPTS)/build_xwayland.sh $(SCRIPTS)/apply_managed_display_overlays.py $(wildcard $(SCRIPTS)/patches/wlroots*.patch $(SCRIPTS)/patches/xserver*.patch $(SCRIPTS)/patches/xtrans*.patch) $(SCRIPTS)/env.sh | $$(STAMPS)/$(1)
	@NATIVE_ARCH=$(1) bash $(SCRIPTS)/build_xcb_stack.sh && \
	NATIVE_ARCH=$(1) bash $(SCRIPTS)/build_x11_client.sh && \
	NATIVE_ARCH=$(1) bash $(SCRIPTS)/build_native.sh && \
	NATIVE_ARCH=$(1) bash $(SCRIPTS)/build_wlroots.sh && \
	NATIVE_ARCH=$(1) bash $(SCRIPTS)/build_xwayland.sh && touch $$@
endef
$(foreach a,arm64-v8a x86_64,$(eval $(call display_route_rule,$(a))))


# Native HAP links the OHOS display stack; GNU guest builders remain independent.
$(STAMPS)/arm64-v8a/assemble: $(STAMPS)/arm64-v8a/display-route
$(STAMPS)/x86_64/assemble: $(STAMPS)/x86_64/display-route

.PHONY: test-x11-integration
test-x11-integration:
	python3 $(ROOT)/host_tests/x11_visible_region_test.py
	python3 $(ROOT)/host_tests/x11_desktop_input_test.py
	python3 $(ROOT)/host_tests/x11_child_geometry_test.py
	python3 $(ROOT)/host_tests/x11_surface_lifecycle_test.py
	python3 $(ROOT)/host_tests/xim_transport_test.py
	python3 $(ROOT)/host_tests/xim_activation_test.py
	python3 $(ROOT)/host_tests/x11_egl_visual_test.py
	python3 $(ROOT)/host_tests/x11_client_decorations_test.py
	python3 $(ROOT)/host_tests/x11_multi_client_area_test.py
	python3 $(ROOT)/host_tests/x11_window_controls_test.py
	python3 $(ROOT)/host_tests/wine_ability_restore_test.py
	python3 $(ROOT)/host_tests/x11_consumer_fence_test.py
	python3 $(ROOT)/host_tests/x11_canvas_sync_test.py
	python3 $(ROOT)/host_tests/x11_caption_transaction_test.py
	python3 $(ROOT)/host_tests/x11_caption_text_repaint_test.py
	python3 $(ROOT)/host_tests/ohos_buffer_lifecycle_test.py
	python3 $(ROOT)/host_tests/display_spawn_fds_test.py
	python3 $(ROOT)/host_tests/display_child_log_test.py
	python3 $(ROOT)/host_tests/x11_runtime_contract_test.py
	python3 $(ROOT)/host_tests/display_overlay_stack_test.py
	python3 $(ROOT)/host_tests/x11_external_host_test.py
	python3 $(ROOT)/host_tests/wine_overlay_proof_test.py

.PHONY: test-wine-audio-downmix
test: test-wine-audio-downmix
test-wine-audio-downmix:
	python3 $(ROOT)/host_tests/wine_audio_downmix_test.py

# Keep the complete runtime regression list identical locally and in Actions.
.PHONY: test-windows-steam test-game-runtime
test-windows-steam:
	bash $(ROOT)/scripts/test_windows_steam.sh

test-game-runtime:
	bash $(ROOT)/scripts/test_game_runtime.sh

.PHONY: test-ncp-dispatch
test: test-ncp-dispatch
test-ncp-dispatch:
	python3 host_tests/ncp_dispatch_linkage_test.py

.PHONY: test-venus-vtest-submit
test-venus-vtest-submit:
	python3 $(ROOT)/host_tests/venus_vtest_submit_test.py --source $(ROOT)/thirdparty/mesa --build-dir $(HOST_TEST_DIR)/venus-vtest-submit

.PHONY: test-virgl-vtest-write
test-virgl-vtest-write:
	python3 $(ROOT)/host_tests/virgl_vtest_write_test.py --source $(ROOT)/thirdparty/mesa --build-dir $(HOST_TEST_DIR)/virgl-vtest-write

.PHONY: test-virgl-busy-timing
test-virgl-busy-timing:
	python3 $(ROOT)/host_tests/virgl_busy_timing_test.py --source $(VIRGL_TEST_SOURCE)

.PHONY: test-virgl-command-timing
test-virgl-command-timing:
	python3 $(ROOT)/host_tests/virgl_command_timing_test.py --source $(VIRGL_TEST_SOURCE)

.PHONY: test-virgl-poll-context
test-virgl-poll-context:
	python3 $(ROOT)/host_tests/virgl_poll_context_test.py --source $(VIRGL_TEST_SOURCE)

.PHONY: test-virgl-opcode-timing
test-virgl-opcode-timing:
	python3 $(ROOT)/host_tests/virgl_opcode_timing_test.py --source $(VIRGL_TEST_SOURCE)

.PHONY: test-virgl-fbo-status
test-virgl-fbo-status:
	python3 $(ROOT)/host_tests/virgl_fbo_status_test.py --source $(VIRGL_TEST_SOURCE)

# Host protocol fixtures use real Wayland resources/pipes; no graphics device.
.PHONY: test-x11-upstream-sync
test-x11-upstream-sync:
	@mkdir -p $(HOST_TEST_DIR)
	python3 $(ROOT)/host_tests/wine_wayland_clipboard_window_test.py
	g++ -std=c++17 -Wall -Wextra -Werror -I $(ROOT)/entry/src/main/cpp $(ROOT)/host_tests/open_protocol_test.cpp -pthread -o $(HOST_TEST_DIR)/open_protocol_test
	$(HOST_TEST_DIR)/open_protocol_test
	g++ -std=c++17 -Wall -Wextra -Werror -fsanitize=address,undefined -I $(ROOT)/entry/src/main/cpp $(ROOT)/host_tests/wayland_clipboard_lifecycle_test.cpp -lwayland-server -pthread -o $(HOST_TEST_DIR)/wayland_clipboard_lifecycle_test
	$(HOST_TEST_DIR)/wayland_clipboard_lifecycle_test
	$(TOOL_HOME)/tool/node/bin/node $(ROOT)/scripts/run_x11_clipboard_tests.cjs $(TOOL_HOME)/sdk/default/openharmony/ets/build-tools/ets-loader/node_modules/typescript/lib/typescript.js
	$(TOOL_HOME)/tool/node/bin/node $(ROOT)/scripts/run_x11_upstream_sync_tests.cjs $(TOOL_HOME)/sdk/default/openharmony/ets/build-tools/ets-loader/node_modules/typescript/lib/typescript.js
