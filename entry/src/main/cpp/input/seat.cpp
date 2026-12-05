#include "seat.h"
#include "keymap_xkb.h"
#include "input_manager.h"
#include "pointer_extras.h"
#include "compositor/wayland_server.h"
#include "compositor/frame/surface_data.h"
#include <algorithm>
#include <cstdio>
#include <cstring>
#include <unistd.h>
#include <fcntl.h>
#include <sys/mman.h>
#include <sys/stat.h>

#undef LOG_TAG
#undef LOG_DOMAIN
#define LOG_DOMAIN 0x0000
#define LOG_TAG "WL_Seat"
#include <hilog/log.h>

// -- wl_seat 接口实现表 --
static const struct wl_seat_interface kSeatImpl = {
    .get_pointer  = Seat::seat_get_pointer,
    .get_keyboard = Seat::seat_get_keyboard,
    .get_touch    = Seat::seat_get_touch,
    .release      = Seat::seat_release,
};

// -- wl_pointer 接口实现表 --
static void ptr_release(wl_client*, wl_resource* r) { wl_resource_destroy(r); }

static const struct wl_pointer_interface kPointerImpl = {
    .set_cursor = Seat::pointer_set_cursor,
    .release    = ptr_release,
};

// -- wl_keyboard 接口实现表 --
static void kbd_release(wl_client*, wl_resource* r) { wl_resource_destroy(r); }

static const struct wl_keyboard_interface kKeyboardImpl = {
    .release = kbd_release,
};

// -- wl_touch 接口实现表 --
static void tch_release(wl_client*, wl_resource* r) { wl_resource_destroy(r); }

static const struct wl_touch_interface kTouchImpl = {
    .release = tch_release,
};

// -- 单例 --
Seat* Seat::GetInstance() {
    static Seat s;
    return &s;
}

void Seat::SetCursorVisibilityCallback(CursorVisibilityCallback callback) {
    cursorVisibilityCallback_.store(callback);
}

void Seat::SetCursorPresentationCallback(CursorVisibilityCallback callback) {
    cursorPresentationCallback_.store(callback);
}

void Seat::SetCursorActivityCallback(CursorActivityCallback callback) {
    cursorActivityCallback_.store(callback);
}

void Seat::SetCursorImage(wl_resource* pointer, wl_resource* surface, int x, int y) {
    cursorImagePointer_ = surface ? pointer : nullptr;
    cursorImageSurface_ = surface;
    bool notifyActivity = false;
    {
        std::lock_guard<std::mutex> lock(cursorMutex_);
        const auto* data = surface ? static_cast<SurfaceData*>(wl_resource_get_user_data(surface)) : nullptr;
        const CursorImage image = data ? data->cursorImage : CursorImage{};
        const uint32_t owner = surface ? cursorFocusToplevel_ : 0;
        if (cursor_.image.pixels == image.pixels && cursor_.owner == owner &&
            cursor_.hotspotX == x && cursor_.hotspotY == y) return;
        cursor_.image = image;
        cursor_.owner = owner;
        cursor_.hotspotX = x;
        cursor_.hotspotY = y;
        ++cursor_.revision;
        notifyActivity = true;
        if (!cursor_ && cursorPresentedOwner_) {
            if (auto callback = cursorPresentationCallback_.load()) callback(false, cursorPresentedOwner_);
            cursorPresentedOwner_ = 0;
        }
    }
    if (notifyActivity) {
        if (auto callback = cursorActivityCallback_.load(std::memory_order_relaxed)) callback();
    }
}

void Seat::CommitCursorImage(wl_resource* surface, CursorImage image) {
    auto* data = static_cast<SurfaceData*>(wl_resource_get_user_data(surface));
    if (data) data->cursorImage = std::move(image);
    if (cursorImageSurface_ == surface)
        SetCursorImage(cursorImagePointer_, surface, cursor_.hotspotX, cursor_.hotspotY);
}

void Seat::ForgetCursorSurface(wl_resource* surface) {
    if (cursorImageSurface_ == surface) SetCursorImage(nullptr, nullptr, 0, 0);
    ClearCursorFocus(surface);
}

void Seat::SetCursorPosition(uint32_t owner, uint32_t output, int x, int y) {
    bool notifyActivity = false;
    {
        std::lock_guard<std::mutex> lock(cursorMutex_);
        if (cursorPositionOwner_ == owner && cursorOutput_ == output &&
            cursor_.x == x && cursor_.y == y) return;
        cursorPositionOwner_ = owner;
        cursorOutput_ = output;
        cursor_.x = x;
        cursor_.y = y;
        notifyActivity = cursorOverlayEnabled_ && cursor_.image.pixels && cursor_.owner == owner;
    }
    if (notifyActivity) {
        if (auto callback = cursorActivityCallback_.load(std::memory_order_relaxed)) callback();
    }
}

void Seat::ClearCursorPosition(uint32_t output) {
    bool notifyActivity = false;
    {
        std::lock_guard<std::mutex> lock(cursorMutex_);
        if (output != cursorOutput_) return;
        cursorPositionOwner_ = cursorOutput_ = 0;
        notifyActivity = true;
        if (cursorPresentedOwner_) {
            if (auto callback = cursorPresentationCallback_.load()) callback(false, cursorPresentedOwner_);
            cursorPresentedOwner_ = 0;
        }
    }
    if (notifyActivity) {
        if (auto callback = cursorActivityCallback_.load(std::memory_order_relaxed)) callback();
    }
}

CursorOverlay Seat::GetCursorOverlay(uint32_t output) {
    std::lock_guard<std::mutex> lock(cursorMutex_);
    return cursorOverlayEnabled_ && output && output == cursorOutput_ &&
        cursorPositionOwner_ == cursor_.owner ? cursor_ : CursorOverlay{};
}

void Seat::SetCursorOverlayEnabled(bool enabled) {
    bool notifyActivity = false;
    {
        std::lock_guard<std::mutex> lock(cursorMutex_);
        if (cursorOverlayEnabled_ == enabled) return;
        cursorOverlayEnabled_ = enabled;
        notifyActivity = true;
    }
    if (notifyActivity) {
        if (auto callback = cursorActivityCallback_.load(std::memory_order_relaxed)) callback();
    }
}

void Seat::ReportCursorPresented(uint32_t output, const CursorOverlay& cursor) {
    std::lock_guard<std::mutex> lock(cursorMutex_);
    if (output != cursorOutput_ || (cursor && (!cursorOverlayEnabled_ ||
        cursor.revision != cursor_.revision || cursor.owner != cursorPositionOwner_))) return;
    const uint32_t owner = cursor ? cursor.owner : 0;
    if (owner == cursorPresentedOwner_) return;
    if (auto callback = cursorPresentationCallback_.load()) {
        if (cursorPresentedOwner_) callback(false, cursorPresentedOwner_);
        if (owner) callback(true, owner);
    }
    cursorPresentedOwner_ = owner;
}

void Seat::UpdateCursorVisibility(wl_resource* hiddenBy) {
    const bool changed = (cursorHiddenBy_ == nullptr) != (hiddenBy == nullptr);
    cursorHiddenBy_ = hiddenBy;
    if (changed) {
        if (auto callback = cursorVisibilityCallback_.load()) {
            callback(hiddenBy != nullptr, cursorFocusToplevel_);
        }
    }
}

void Seat::SetCursorFocus(uint32_t toplevel, wl_resource* surface, uint32_t serial) {
    const bool changed = cursorFocusSurface_ != surface || cursorFocusToplevel_ != toplevel;
    if (changed) {
        SetCursorImage(nullptr, nullptr, 0, 0);
        UpdateCursorVisibility(nullptr);
    }
    cursorFocusSurface_ = surface;
    cursorFocusToplevel_ = toplevel;
    cursorEnterSerial_ = serial;
    if (changed) PointerExtras::GetInstance()->RefreshHostCursorLock();
}

void Seat::ClearCursorFocus(wl_resource* surface) {
    if (surface && surface != cursorFocusSurface_) return;
    const bool hadFocus = cursorFocusSurface_ != nullptr;
    SetCursorImage(nullptr, nullptr, 0, 0);
    UpdateCursorVisibility(nullptr);
    cursorFocusSurface_ = nullptr;
    cursorFocusToplevel_ = 0;
    cursorEnterSerial_ = 0;
    if (hadFocus) PointerExtras::GetInstance()->RefreshHostCursorLock();
}

void Seat::pointer_set_cursor(wl_client* client, wl_resource* pointer, uint32_t serial,
                              wl_resource* cursorSurface, int32_t hotspotX, int32_t hotspotY) {
    auto* self = static_cast<Seat*>(wl_resource_get_user_data(pointer));
    if (!self->cursorFocusSurface_ || serial != self->cursorEnterSerial_ ||
        client != wl_resource_get_client(self->cursorFocusSurface_)) return;
    self->SetCursorImage(pointer, cursorSurface, hotspotX, hotspotY);
    self->UpdateCursorVisibility(cursorSurface ? nullptr : pointer);
}

// -- 资源访问 --
wl_resource* Seat::GetKeyboardResource() {
    std::lock_guard<std::mutex> lk(kbdResMutex_);
    return keyboardResources_.empty() ? nullptr : keyboardResources_.back();
}

std::vector<wl_resource*> Seat::GetAllPointerResources() {
    std::lock_guard<std::mutex> lk(ptrResMutex_);
    return pointerResources_;  // copy
}

std::vector<wl_resource*> Seat::GetAllKeyboardResources() {
    std::lock_guard<std::mutex> lk(kbdResMutex_);
    return keyboardResources_;  // copy
}

// ========================================================================
//  生命周期 (wyland_server Start/Stop 调用)
// ========================================================================

void Seat::Register(wl_display* display) {
    if (global_) {
        OH_LOG_WARN(LOG_APP, "[Seat] already registered");
        return;
    }
    display_ = display;
    global_ = wl_global_create(display, &wl_seat_interface, 5, this, seat_bind);
    OH_LOG_INFO(LOG_APP, "[Seat] wl_seat global registered OK");
}

void Seat::Unregister() {
    ClearCursorFocus();
    if (global_) {
        wl_global_destroy(global_);
        global_ = nullptr;
    }
    {
        std::lock_guard<std::mutex> lk(ptrResMutex_);
        pointerResources_.clear();
        ptrCount_.store(0);
    }
    {
        std::lock_guard<std::mutex> lk(kbdResMutex_);
        keyboardResources_.clear();
        kbdCount_.store(0);
    }
    seatResource_ = nullptr;
    display_ = nullptr;
    OH_LOG_INFO(LOG_APP, "[Seat] unregistered OK");
}

// ========================================================================
//  wl_seat 协议方法
// ========================================================================

void Seat::seat_bind(wl_client* client, void* data, uint32_t version, uint32_t id) {
    auto* self = static_cast<Seat*>(data);
    uint32_t v = std::min(version, 5u);

    wl_resource* res = wl_resource_create(client, &wl_seat_interface, v, id);
    wl_resource_set_implementation(res, &kSeatImpl, self, nullptr);

    uint32_t caps = WL_SEAT_CAPABILITY_POINTER | WL_SEAT_CAPABILITY_KEYBOARD;
    wl_seat_send_capabilities(res, caps);

    if (v >= WL_SEAT_NAME_SINCE_VERSION) {
        wl_seat_send_name(res, "Wine-Virtual-Seat");
    }

    self->seatResource_ = res;
    OH_LOG_INFO(LOG_APP, "[Seat] client bound v=%{public}u caps=0x%{public}x OK", v, caps);
}

void Seat::seat_get_pointer(wl_client* client, wl_resource* seatRes, uint32_t id) {
    auto* self = static_cast<Seat*>(wl_resource_get_user_data(seatRes));
    uint32_t version = wl_resource_get_version(seatRes);

    wl_resource* ptr = wl_resource_create(client, &wl_pointer_interface, version, id);
    wl_resource_set_implementation(ptr, &kPointerImpl, self, Seat::pointer_destroy);
    {
        std::lock_guard<std::mutex> lk(self->ptrResMutex_);
        self->pointerResources_.push_back(ptr);
        self->ptrCount_.store((int)self->pointerResources_.size());
    }
    OH_LOG_INFO(LOG_APP, "[Seat] wl_pointer created OK (total=%{public}d)", self->ptrCount_.load());
}

void Seat::seat_get_keyboard(wl_client* client, wl_resource* seatRes, uint32_t id) {
    auto* self = static_cast<Seat*>(wl_resource_get_user_data(seatRes));
    uint32_t version = wl_resource_get_version(seatRes);

    wl_resource* kbd = wl_resource_create(client, &wl_keyboard_interface, version, id);
    wl_resource_set_implementation(kbd, &kKeyboardImpl, self, Seat::keyboard_destroy);
    {
        std::lock_guard<std::mutex> lk(self->kbdResMutex_);
        self->keyboardResources_.push_back(kbd);
        self->kbdCount_.store((int)self->keyboardResources_.size());
    }

    // XKB_V1 keymap: 通过匿名 fd 传递 xkb keymap 给 Wine
    // memfd_create 创建匿名共享内存, 无全局命名空间, 多客户端天然隔离
    // wl_keyboard.keymap requires a NUL-terminated string, including the NUL
    // in its advertised size. The embedded xxd blob ends with a newline.
    const uint32_t keymapSize = _tmp_keymap_xkb_len + 1;
    int fd = memfd_create("winehua_keymap", MFD_CLOEXEC);
    if (fd >= 0) {
        if (ftruncate(fd, keymapSize) == 0) {
            void* map = mmap(nullptr, keymapSize, PROT_WRITE, MAP_SHARED, fd, 0);
            if (map != MAP_FAILED) {
                memcpy(map, _tmp_keymap_xkb, _tmp_keymap_xkb_len);
                static_cast<char*>(map)[_tmp_keymap_xkb_len] = '\0';
                munmap(map, keymapSize);
                wl_keyboard_send_keymap(kbd, WL_KEYBOARD_KEYMAP_FORMAT_XKB_V1, fd, keymapSize);
                close(fd);
                OH_LOG_INFO(LOG_APP, "[Seat] wl_keyboard OK (keymap=XKB_V1 len=%{public}u, total=%{public}d)",
                            keymapSize, self->kbdCount_.load());
            } else {
                OH_LOG_ERROR(LOG_APP, "[Seat] wl_keyboard mmap failed, fallback to NO_KEYMAP");
                close(fd);
                wl_keyboard_send_keymap(kbd, WL_KEYBOARD_KEYMAP_FORMAT_NO_KEYMAP, 0, 0);
            }
        } else {
            OH_LOG_ERROR(LOG_APP, "[Seat] wl_keyboard ftruncate failed, fallback to NO_KEYMAP");
            close(fd);
            wl_keyboard_send_keymap(kbd, WL_KEYBOARD_KEYMAP_FORMAT_NO_KEYMAP, 0, 0);
        }
    } else {
        OH_LOG_ERROR(LOG_APP, "[Seat] wl_keyboard memfd_create failed (errno=%{public}d), fallback to NO_KEYMAP", errno);
        wl_keyboard_send_keymap(kbd, WL_KEYBOARD_KEYMAP_FORMAT_NO_KEYMAP, 0, 0);
    }
    wl_keyboard_send_repeat_info(kbd, 40, 400);
}

void Seat::seat_get_touch(wl_client* client, wl_resource* seatRes, uint32_t id) {
    uint32_t version = wl_resource_get_version(seatRes);
    wl_resource* tch = wl_resource_create(client, &wl_touch_interface, version, id);
    wl_resource_set_implementation(tch, &kTouchImpl, nullptr, nullptr);
    OH_LOG_INFO(LOG_APP, "[Seat] wl_touch created (unsupported, use pointer)");
}

void Seat::seat_release(wl_client*, wl_resource* r) {
    wl_resource_destroy(r);
}

// -- resource destructors --
void Seat::pointer_destroy(wl_resource* r) {
    auto* self = static_cast<Seat*>(wl_resource_get_user_data(r));
    if (self->cursorImagePointer_ == r) self->SetCursorImage(nullptr, nullptr, 0, 0);
    if (self->cursorHiddenBy_ == r) self->UpdateCursorVisibility(nullptr);
    {
        std::lock_guard<std::mutex> lk(self->ptrResMutex_);
        auto& v = self->pointerResources_;
        v.erase(std::remove(v.begin(), v.end(), r), v.end());
        self->ptrCount_.store((int)v.size());
    }
    // 通知 InputManager: pointer resource 销毁, 重置 focus 状态
    if (self->ptrCount_.load() == 0) {
        InputManager::GetInstance()->ResetPointerEnter();
    }
    OH_LOG_INFO(LOG_APP, "[Seat] wl_pointer destroyed (remaining=%{public}d)", self->ptrCount_.load());
}

void Seat::keyboard_destroy(wl_resource* r) {
    auto* self = static_cast<Seat*>(wl_resource_get_user_data(r));
    {
        std::lock_guard<std::mutex> lk(self->kbdResMutex_);
        auto& v = self->keyboardResources_;
        v.erase(std::remove(v.begin(), v.end(), r), v.end());
        self->kbdCount_.store((int)v.size());
    }
    // 通知 InputManager: keyboard resource 销毁, 重置 enter 状态
    // 下次按键时会重新发送 enter (因为 keyboardEntered_ = false)
    if (self->kbdCount_.load() == 0) {
        InputManager::GetInstance()->ResetKeyboardEnter();
    }
    OH_LOG_INFO(LOG_APP, "[Seat] wl_keyboard destroyed (remaining=%{public}d)", self->kbdCount_.load());
}
