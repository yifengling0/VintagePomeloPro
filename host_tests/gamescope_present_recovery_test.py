"""Exercise the production render loop and its static-scene swapchain retry."""
import os
from pathlib import Path
import subprocess
import tempfile

from source_function import function

ROOT = Path(__file__).resolve().parents[1]
CPP = ROOT / 'entry/src/main/cpp'

with tempfile.TemporaryDirectory(prefix='vp-present-') as directory:
    out = Path(directory)
    egl = (CPP / 'graphics/egl_renderer.cpp').read_text(encoding='utf-8')
    direct = (CPP / 'direct/direct_vulkan_desktop_compositor.cpp').read_text(encoding='utf-8')
    (out / 'render_loop.inc').write_text(function(egl, 'void EglRenderer::VulkanRenderLoop()'))
    (out / 'skip_idle.inc').write_text(function(direct, 'if (!fresh && !repaint'))
    (out / 'retry.inc').write_text(function(direct, 'if (result == -EAGAIN)'))
    binary = out / ('recovery.exe' if os.name == 'nt' else 'recovery')
    subprocess.run([os.environ.get('CXX', 'g++'), '-std=c++17', '-pthread', '-Wall',
                    '-Wextra', '-Werror', '-I', str(CPP), '-I', str(ROOT / 'native/gamescope/ohos'),
                    '-I', str(out), str(Path(__file__).with_suffix('.cpp')),
                    str(CPP / 'compositor/frame/geometry.cpp'), '-o', str(binary)], check=True)
    subprocess.run([binary], check=True, timeout=10)
