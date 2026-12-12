"""Exercise the native font migration on a case-sensitive filesystem."""
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
import subprocess
import tempfile


def main():
    source = Path(__file__).resolve().parents[1] / "entry/src/main/cpp/wine"
    with tempfile.TemporaryDirectory() as directory:
        tmp = Path(directory)
        main_cpp = tmp / "main.cpp"
        main_cpp.write_text('#include "prefix_fonts.h"\n'
                            'int main(int, char **v) { return !NormalizePrefixFontsDir(v[1]); }\n')
        exe = tmp / "normalize"
        subprocess.run(["c++", "-std=c++17", "-Wall", "-Wextra", "-Werror", "-I", source,
                        main_cpp, source / "prefix_fonts.cpp", "-o", exe], check=True)
        windows = tmp / "drive_c/windows"
        windows.mkdir(parents=True)
        lower, upper = windows / "fonts", windows / "Fonts"
        subprocess.run([exe, tmp], check=True)
        assert lower.is_dir() and not upper.exists()
        lower.rmdir()
        upper.mkdir()
        (upper / "Solo.ttf").write_bytes(b"legacy")
        subprocess.run([exe, tmp], check=True)
        assert (lower / "Solo.ttf").read_bytes() == b"legacy"
        upper.mkdir()
        for name, content in [("Game.ttf", b"old"), ("Game (imported 1).ttf", b"in use")]:
            (lower / name).write_bytes(content)
        (upper / "Game.ttf").write_bytes(b"localized")
        with ThreadPoolExecutor(2) as pool:
            list(pool.map(lambda _: subprocess.run([exe, tmp], check=True), range(2)))
        subprocess.run([exe, tmp], check=True)
        assert not upper.exists()
        assert {p.name: p.read_bytes() for p in lower.iterdir()} == {
            "Game.ttf": b"old", "Game (imported 1).ttf": b"in use",
            "Game (imported 2).ttf": b"localized", "Solo.ttf": b"legacy"}
        upper.symlink_to(lower, target_is_directory=True)
        assert subprocess.run([exe, tmp]).returncode != 0
        assert upper.is_symlink() and len(list(lower.iterdir())) == 4
    print("prefix font migration: new, legacy, conflict, concurrent retry and directory alias PASS")


if __name__ == "__main__":
    main()
