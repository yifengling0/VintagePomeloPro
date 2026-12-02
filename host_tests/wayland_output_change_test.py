"""Exercise production wl_output methods over a libwayland client/server socket pair."""
from pathlib import Path
import subprocess
import tempfile

root = Path(__file__).resolve().parents[1] / 'entry/src/main/cpp'
server = (root / 'compositor/wayland_server.h').read_text()
core = (root / 'compositor/wl_core.cpp').read_text()
methods = server[server.index('    void SetOutputSize('):server.index('    int32_t GetWorkAreaHeight')]
protocol = core[core.index('static void SendOutputMode'):core.index('// -- surface 实现')]
source = r'''
#include <wayland-server.h>
#include <wayland-client.h>
#include <sys/socket.h>
#include <unistd.h>
#include <atomic>
#include <cassert>
#include <cstring>
#include <mutex>
#include <unordered_set>
#include "compositor/frame/compositor_constants.h"

struct WaylandServer {
    struct { int outputW=1280, outputH=720; } session_;
    struct { std::mutex m; auto Lock() { return std::unique_lock<std::mutex>(m); } } toplevelMgr_;
    std::atomic<uint64_t> requestedOutput_{};
    std::unordered_set<wl_resource*> outputResources_;
    void ApplyPendingOutputSize();
    static void output_bind(wl_client*,void*,uint32_t,uint32_t);
    METHODS
};
static const struct wl_output_interface kOutputImpl = {
    [](wl_client*,wl_resource* res){wl_resource_destroy(res);}
};
PROTOCOL
struct Observed {int w=0,h=0,modes=0,done=0,names=0,scales=0;};
static const wl_output_listener listener = {
    [](void*,wl_output*,int32_t,int32_t,int32_t,int32_t,int32_t,const char*,const char*,int32_t){},
    [](void* p,wl_output*,uint32_t flags,int32_t w,int32_t h,int32_t){
        assert(flags & WL_OUTPUT_MODE_CURRENT);
        auto& s=*static_cast<Observed*>(p);s.w=w;s.h=h;++s.modes;
    },
    [](void* p,wl_output*){++static_cast<Observed*>(p)->done;},
    [](void* p,wl_output*,int32_t s){assert(s==1);++static_cast<Observed*>(p)->scales;},
    [](void* p,wl_output*,const char*){++static_cast<Observed*>(p)->names;},
    [](void*,wl_output*,const char*){}
};
int main(){
    alarm(8);
    int fd[2];assert(!socketpair(AF_UNIX,SOCK_STREAM,0,fd));
    WaylandServer ws;ws.SetOutputSize(1600,1200);
    auto server=wl_display_create();
    assert(wl_global_create(server,&wl_output_interface,4,&ws,ws.output_bind));
    assert(wl_client_create(server,fd[0]));
    auto client=wl_display_connect_to_fd(fd[1]);assert(client);
    auto loop=wl_display_get_event_loop(server);
    auto roundtrip=[&](){
        auto cb=wl_display_sync(client);wl_callback_destroy(cb);
        assert(wl_display_flush(client)>=0);
        assert(wl_event_loop_dispatch(loop,0)>=0);
        ws.ApplyPendingOutputSize();wl_display_flush_clients(server);
        assert(wl_display_dispatch(client)>=0);
    };
    uint32_t global=0;
    auto registry=wl_display_get_registry(client);
    const wl_registry_listener globals={
        [](void* p,wl_registry*,uint32_t id,const char* name,uint32_t){
            if(!strcmp(name,"wl_output"))*static_cast<uint32_t*>(p)=id;
        },[](void*,wl_registry*,uint32_t){}
    };
    wl_registry_add_listener(registry,&globals,&global);roundtrip();assert(global);
    auto bind=[&](uint32_t version,Observed& s){
        auto out=static_cast<wl_output*>(wl_registry_bind(registry,global,&wl_output_interface,version));
        wl_output_add_listener(out,&listener,&s);return out;
    };
    Observed old,v1,late;auto a=bind(2,old);auto b=bind(1,v1);roundtrip();
    assert(old.w==1600 && old.h==1200 && old.done==1);
    ws.SetOutputSize(2000,1500);ws.SetOutputSize(3200,2400);roundtrip();
    assert(old.w==3200 && old.h==2400 && old.modes==2 && old.done==2);
    assert(v1.w==3200 && v1.modes==2 && !v1.done && !v1.scales);
    auto c=bind(4,late);roundtrip();
    assert(late.w==3200 && late.modes==1 && late.done==1 && late.names==1 && late.scales==1);
    ws.SetOutputSize(3200,2400);ws.SetOutputSize(0,0);roundtrip();
    assert(old.modes==2 && late.modes==1);
    wl_output_release(c);roundtrip();assert(ws.outputResources_.size()==2);
    ws.SetOutputSize(1600,1200);roundtrip();
    assert(old.w==1600 && old.h==1200 && old.modes==3 && old.scales==1);
    wl_output_destroy(a);wl_output_destroy(b);wl_registry_destroy(registry);
    wl_display_disconnect(client);wl_event_loop_dispatch(loop,0);
    assert(ws.outputResources_.empty());wl_display_destroy(server);
}
'''.replace('METHODS', methods).replace('PROTOCOL', protocol)

with tempfile.TemporaryDirectory() as tmp:
    path = Path(tmp) / 'output.cpp'
    path.write_text(source)
    binary = path.with_suffix('')
    subprocess.run(['c++', '-std=c++17', '-I', str(root), str(path), '-lwayland-client',
                    '-lwayland-server', '-o', str(binary)], check=True)
    subprocess.run([binary], check=True, timeout=10)
print('Wayland output PASS: existing v1/v2 clients, late v4 bind, coalescing, release and disconnect')
