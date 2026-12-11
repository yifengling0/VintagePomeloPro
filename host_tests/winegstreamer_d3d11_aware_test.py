"""Verify winegstreamer MF_SA_D3D11_AWARE policy directly from effective Wine source."""
from pathlib import Path
import argparse
import subprocess
import tempfile


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--source", type=Path, required=True)
    args = parser.parse_args()

    header = (args.source / "dlls/winegstreamer/gst_private.h").read_text()
    decoder = (args.source / "dlls/winegstreamer/video_decoder.c").read_text()
    processor = (args.source / "dlls/winegstreamer/video_processor.c").read_text()

    assert "IMFAttributes_SetUINT32(decoder->attributes, &MF_SA_D3D11_AWARE, wg_mft_d3d11_aware())" in decoder
    assert "IMFAttributes_SetUINT32(impl->attributes, &MF_SA_D3D11_AWARE, wg_mft_d3d11_aware())" in processor
    assert "IMFAttributes_SetUINT32(decoder->attributes, &MF_SA_D3D_AWARE, TRUE)" in decoder
    assert "IMFAttributes_SetUINT32(impl->attributes, &MF_SA_D3D_AWARE, TRUE)" in processor

    start = header.index("static inline BOOL wg_mft_d3d11_aware(void)")
    end = header.index("\n#endif", start)
    helper = header[start:end]

    code = (
        "#include <assert.h>\n"
        "#include <stdio.h>\n"
        "#include <stdlib.h>\n"
        "#include <string.h>\n"
        "typedef int BOOL;\n"
        "#define FALSE 0\n"
        "#define TRUE 1\n"
        + helper
        + "\n"
        "static void check(const char *disable_mgr, const char *opt_in, BOOL expected)\n"
        "{\n"
        "    if (disable_mgr) setenv(\"WINE_DO_NOT_CREATE_DXGI_DEVICE_MANAGER\", disable_mgr, 1);\n"
        "    else unsetenv(\"WINE_DO_NOT_CREATE_DXGI_DEVICE_MANAGER\");\n"
        "    if (opt_in) setenv(\"WINEHUA_MF_D3D11_AWARE\", opt_in, 1);\n"
        "    else unsetenv(\"WINEHUA_MF_D3D11_AWARE\");\n"
        "    assert(wg_mft_d3d11_aware() == expected);\n"
        "}\n"
        "int main(void)\n"
        "{\n"
        "    check(NULL, NULL, FALSE);\n"
        "    check(\"\", NULL, FALSE);\n"
        "    check(NULL, \"\", FALSE);\n"
        "    check(NULL, \"0\", FALSE);\n"
        "    check(NULL, \"true\", FALSE);\n"
        "    check(NULL, \"1x\", FALSE);\n"
        "    check(NULL, \"1\", TRUE);\n"
        "    check(\"\", \"1\", TRUE);\n"
        "    check(\"1\", NULL, FALSE);\n"
        "    check(\"1\", \"1\", FALSE);\n"
        "    check(\"yes\", \"1\", FALSE);\n"
        "    puts(\"winegstreamer MF_SA_D3D11_AWARE policy: 11 scenarios PASS\");\n"
        "    return 0;\n"
        "}\n"
    )

    with tempfile.TemporaryDirectory(prefix="wg-d3d11-aware-") as tmp:
        src = Path(tmp) / "test.c"
        exe = Path(tmp) / "test"
        src.write_text(code)
        subprocess.run(
            ["cc", "-D_POSIX_C_SOURCE=200809L", "-Wall", "-Wextra", "-Werror", str(src), "-o", str(exe)],
            check=True,
        )
        subprocess.run([str(exe)], check=True)


if __name__ == "__main__":
    main()
