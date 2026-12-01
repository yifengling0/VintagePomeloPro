"""Exercise the Wayland cursor image and presentation lifecycle without a display."""
from pathlib import Path
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[1] / 'entry/src/main/cpp'
source = (ROOT / 'input/seat.cpp').read_text(encoding='utf-8')
methods = source[source.index('Seat* Seat::GetInstance()'):source.index('std::vector<wl_resource*> Seat::GetAllPointerResources()')]
methods = methods[:methods.rindex('wl_resource* Seat::GetKeyboardResource()')]

fixture = r'''
#include "input/cursor_image.h"
#include <cassert>
#include <atomic>
#include <mutex>
#include <utility>

class Seat;
struct wl_client { int id; };
struct wl_resource { wl_client* client; void* data; };
struct SurfaceData { CursorImage cursorImage; };
void* wl_resource_get_user_data(wl_resource* resource) { return resource->data; }
wl_client* wl_resource_get_client(wl_resource* resource) { return resource->client; }
void wl_client_get_credentials(wl_client*, pid_t*, void*, void*) {}
struct WineProcessEntry { bool desktopShell = false; };
bool QueryProcessSnapshot(pid_t, WineProcessEntry*) { return false; }
struct PointerExtras {
    static PointerExtras* GetInstance() { static PointerExtras value; return &value; }
    void RefreshHostCursorLock() {}
};

#include "input/seat.h"
'''

checks = r'''
int main() {
    auto* seat = Seat::GetInstance();
    wl_client client{1}, foreign{2};
    SurfaceData surfaceData;
    wl_resource focused{&client, nullptr}, otherFocus{&foreign, nullptr};
    wl_resource pointer{&client, seat}, otherPointer{&foreign, seat};
    wl_resource imageSurface{&client, &surfaceData};
    static std::vector<std::pair<bool, uint32_t>> visibility;
    seat->SetCursorPresentationCallback([](bool present, uint32_t owner) {
        visibility.emplace_back(present, owner);
    });

    CursorImage image;
    image.width = 32;
    image.height = 32;
    image.surfaceWidth = 16;
    image.surfaceHeight = 16;
    image.pixels = std::make_shared<const std::vector<uint8_t>>(32 * 32 * 4, 255);
    seat->CommitCursorImage(&imageSurface, image);
    seat->SetCursorFocus(2, &focused, 100);
    seat->SetCursorPosition(2, 1, 410, 310);
    Seat::pointer_set_cursor(&client, &pointer, 99, &imageSurface, 3, 7);
    Seat::pointer_set_cursor(&foreign, &otherPointer, 100, &imageSurface, 3, 7);
    assert(!seat->GetCursorOverlay(1));

    Seat::pointer_set_cursor(&client, &pointer, 100, &imageSurface, 3, 7);
    auto overlay = seat->GetCursorOverlay(1);
    assert(overlay && overlay.owner == 2 && overlay.image.pixels == image.pixels);
    assert(overlay.x == 410 && overlay.y == 310 && overlay.hotspotX == 3 && overlay.hotspotY == 7);
    assert(!seat->GetCursorOverlay(2));
    assert(visibility.empty());
    seat->ReportCursorPresented(1, overlay);
    seat->ReportCursorPresented(1, overlay);
    assert(visibility.size() == 1 && visibility.back() == std::make_pair(true, 2u));

    seat->SetCursorPosition(2, 1, 500, 400);
    auto moved = seat->GetCursorOverlay(1);
    assert(moved.x == 500 && moved.y == 400 && moved.revision == overlay.revision);
    seat->ClearCursorPosition(2);
    assert(seat->GetCursorOverlay(1));
    seat->ClearCursorPosition(1);
    seat->ReportCursorPresented(1, overlay);
    assert(!seat->GetCursorOverlay(1));
    assert(visibility.size() == 2 && visibility.back() == std::make_pair(false, 2u));

    seat->SetCursorPosition(2, 2, 200, 180);
    overlay = seat->GetCursorOverlay(2);
    assert(overlay && !seat->GetCursorOverlay(1));
    seat->ReportCursorPresented(2, overlay);
    seat->CommitCursorImage(&imageSurface, {});
    assert(!seat->GetCursorOverlay(2));
    assert(visibility.size() == 4 && visibility.back() == std::make_pair(false, 2u));
    seat->ReportCursorPresented(2, overlay);
    assert(visibility.size() == 4);

    seat->CommitCursorImage(&imageSurface, image);
    seat->ReportCursorPresented(2, seat->GetCursorOverlay(2));
    seat->SetCursorFocus(3, &otherFocus, 101);
    assert(!seat->GetCursorOverlay(2));
    assert(visibility.size() == 6 && visibility.back() == std::make_pair(false, 2u));
    seat->ForgetCursorSurface(&imageSurface);
    return 0;
}
'''

with tempfile.TemporaryDirectory(prefix='vp-guest-cursor-') as name:
    directory = Path(name)
    (directory / 'wayland-server-core.h').write_text(
        '#pragma once\nstruct wl_display; struct wl_global; struct wl_client; struct wl_resource;\n')
    (directory / 'wayland-server-protocol.h').touch()
    fixture_path = directory / 'cursor.cpp'
    fixture_path.write_text(fixture + methods + checks)
    executable = directory / 'cursor'
    subprocess.run(['g++', '-std=c++17', '-Wall', '-Wextra', '-Werror', '-pthread',
                    '-I', str(directory), '-I', str(ROOT), str(fixture_path), '-o', str(executable)], check=True)
    subprocess.run([str(executable)], check=True)
print('Guest cursor image, hotspot, ownership, presentation, leave and unmap PASS')
