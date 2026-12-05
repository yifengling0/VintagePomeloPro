#pragma once
#include <wayland-server-core.h>
#include <wayland-server-protocol.h>
#include <cstdint>
#include <atomic>
#include <mutex>
#include <vector>
#include "cursor_image.h"

// Seat: wl_seat 协议实现
//
// 职责:
//   - wl_seat global 注册/注销
//   - wl_pointer / wl_keyboard 资源生命周期管理
//   - XKB_V1 keymap 发送
//   - 对外提供 GetKeyboardResource/GetAllPointerResources 等资源查询
//     (InputInjector 注入时使用 — 重构第 4C2 步 wl_*_send_* 注入层)
//
// 事件注入和状态追踪已移至 InputManager 编排层 (InputInjector 注入 /
// InputStateTracker 焦点状态 — 重构第 4C2 步)。
// 使用 vector 管理资源, 支持 Wine 多窗口反复 bind/destroy 场景。

class Seat {
public:
    static Seat* GetInstance();

    // -- 生命周期 --
    void Register(wl_display* display);
    void Unregister();

    // -- 资源查询 (线程安全, InputManager 调用) --
    wl_resource* GetKeyboardResource();
    std::vector<wl_resource*> GetAllPointerResources();
    std::vector<wl_resource*> GetAllKeyboardResources();
    bool HasPointerResource() const { return ptrCount_.load() > 0; }
    bool HasKeyboardResource() const { return kbdCount_.load() > 0; }

    // Cursor requests belong to the surface that received wl_pointer.enter.
    using CursorVisibilityCallback = void (*)(bool hidden, uint32_t toplevelId);
    using CursorActivityCallback = void (*)();
    void SetCursorVisibilityCallback(CursorVisibilityCallback callback);
    void SetCursorActivityCallback(CursorActivityCallback callback);
    void SetCursorFocus(uint32_t toplevel, wl_resource* surface, uint32_t serial);
    void ClearCursorFocus(wl_resource* surface = nullptr);
    wl_resource* CursorFocusSurface() const { return cursorFocusSurface_; }
    void CommitCursorImage(wl_resource* surface, CursorImage image);
    void ForgetCursorSurface(wl_resource* surface);
    void SetCursorPosition(uint32_t owner, uint32_t output, int x, int y);
    void ClearCursorPosition(uint32_t output);
    void SetCursorOverlayEnabled(bool enabled);
    CursorOverlay GetCursorOverlay(uint32_t output);
    void ReportCursorPresented(uint32_t output, const CursorOverlay& cursor);
    void SetCursorPresentationCallback(CursorVisibilityCallback callback);

    // -- wl_seat bind 回调 --
    static void seat_bind(wl_client* client, void* data, uint32_t version, uint32_t id);

    // -- wl_seat_interface 方法 --
    static void seat_get_pointer(wl_client*, wl_resource*, uint32_t id);
    static void seat_get_keyboard(wl_client*, wl_resource*, uint32_t id);
    static void seat_get_touch(wl_client*, wl_resource*, uint32_t id);
    static void seat_release(wl_client*, wl_resource*);
    static void pointer_set_cursor(wl_client*, wl_resource*, uint32_t serial,
                                   wl_resource* cursorSurface, int32_t, int32_t);

private:
    Seat() = default;

    // resource destructors
    static void pointer_destroy(wl_resource*);
    static void keyboard_destroy(wl_resource*);

    wl_global* global_ = nullptr;
    wl_display* display_ = nullptr;
    wl_resource* seatResource_ = nullptr;

    // Used on the Wayland dispatch thread, or after the server has stopped.
    wl_resource* cursorFocusSurface_ = nullptr;
    wl_resource* cursorHiddenBy_ = nullptr;
    wl_resource* cursorImageSurface_ = nullptr;
    wl_resource* cursorImagePointer_ = nullptr;
    uint32_t cursorFocusToplevel_ = 0;
    uint32_t cursorEnterSerial_ = 0;
    std::atomic<CursorVisibilityCallback> cursorVisibilityCallback_{nullptr};
    void UpdateCursorVisibility(wl_resource* hiddenBy);
    void SetCursorImage(wl_resource* pointer, wl_resource* surface, int x, int y);
    std::mutex cursorMutex_;
    CursorOverlay cursor_;
    uint32_t cursorPositionOwner_ = 0, cursorOutput_ = 0, cursorPresentedOwner_ = 0;
    bool cursorOverlayEnabled_ = true;
    std::atomic<CursorVisibilityCallback> cursorPresentationCallback_{nullptr};
    std::atomic<CursorActivityCallback> cursorActivityCallback_{nullptr};

    // pointer 资源池 (vector, mutex 保护)
    std::mutex ptrResMutex_;
    std::vector<wl_resource*> pointerResources_;
    std::atomic<int> ptrCount_{0};

    // keyboard 资源池 (vector, mutex 保护)
    std::mutex kbdResMutex_;
    std::vector<wl_resource*> keyboardResources_;
    std::atomic<int> kbdCount_{0};
};
