"""Verify fresh-prefix font substitution parity, UTF-8 BOM wine.inf assembly,
and Wine 0111/0112 patch lockfile consistency."""
from pathlib import Path
import re
import sys


REPO = Path(__file__).resolve().parent.parent


def parse_ets_master_font_substitutes(ets_text: str) -> list[tuple[str, str]]:
    match = re.search(
        r"const MASTER_FONT_SUBSTITUTES: FontSubstitute\[\] = \[(.*?)\];",
        ets_text,
        re.S,
    )
    assert match, "MASTER_FONT_SUBSTITUTES not found in WineEngineService.ets"
    body = match.group(1)
    consts = {
        "MASTER_FONT_SC": "鸿蒙黑体",
        "MASTER_FONT_SC_GB2312": "鸿蒙黑体,134",
    }
    entries: list[tuple[str, str]] = []
    for item in re.finditer(
        r"\{\s*name:\s*'([^']+)'\s*,\s*replacement:\s*(?:'([^']+)'|([A-Z0-9_]+))",
        body,
    ):
        name = item.group(1)
        replacement = item.group(2) if item.group(2) is not None else consts[item.group(3)]
        entries.append((name, replacement))
    assert len(entries) >= 80, f"Unexpectedly few MASTER_FONT_SUBSTITUTES entries: {len(entries)}"
    return entries


def parse_assemble_font_substitutes(assemble_text: str) -> list[tuple[str, str]]:
    block = (
        assemble_text.split("sed_i '/^\\[MCI\\]$/i\\\n", 1)[1]
        .split("' \"$wine_data/share/wine/wine.inf\"", 1)[0]
        .replace("\\\n", "\n")
    )
    entries: list[tuple[str, str]] = []
    for line in block.splitlines():
        m = re.match(r'^HKLM,%FontSubStr%,"([^"]+)",,"([^"]+)"$', line.strip())
        if m:
            entries.append((m.group(1), m.group(2)))
    return entries


def main() -> None:
    sys.path.insert(0, str(REPO / "scripts"))
    import wine_build_identity

    wine_build_identity.verify_production_overlay_lock(REPO)

    ets_text = (REPO / "entry/src/main/ets/service/WineEngineService.ets").read_text(encoding="utf-8")
    assemble_text = (REPO / "scripts/assemble.sh").read_text(encoding="utf-8")
    pkg_text = (REPO / "scripts/package_wine_upstream_candidate.py").read_text(encoding="utf-8")
    launch_text = (REPO / "entry/src/main/cpp/wine/wine_launch.cpp").read_text(encoding="utf-8")

    ets_entries = parse_ets_master_font_substitutes(ets_text)
    asm_entries = parse_assemble_font_substitutes(assemble_text)
    assert asm_entries == ets_entries, (
        f"assemble.sh FontSubstitutes ({len(asm_entries)}) != "
        f"WineEngineService.ets MASTER_FONT_SUBSTITUTES ({len(ets_entries)})"
    )
    assert 'b"\\xef\\xbb\\xbf"' in assemble_text, "assemble.sh must prepend UTF-8 BOM to wine.inf"
    assert "b'\\xef\\xbb\\xbf'" in pkg_text, "package_wine_upstream_candidate.py must prepend UTF-8 BOM to wine.inf"

    assert '"/drive_c/windows/fonts"' in launch_text
    assert launch_text.count("NormalizePrefixFontsDir(p->prefixDir);") >= 3
    assert "testNapi.normalizeWineFonts(containerId)" in ets_text

    patch_0111 = (REPO / "patches/wine/0111-ntdll-amd64-processor-architectures.patch").read_text(encoding="utf-8")
    assert "machine == IMAGE_FILE_MACHINE_AMD64" in patch_0111
    assert "machines[0].Process = (machine == IMAGE_FILE_MACHINE_AMD64);" in patch_0111
    assert "machines[1].Process = (machine == IMAGE_FILE_MACHINE_I386);" in patch_0111

    patch_0112 = (REPO / "patches/wine/0112-uiautomationcore-disconnect-all-providers.patch").read_text(encoding="utf-8")
    assert "@ stdcall UiaDisconnectAllProviders()" in patch_0112
    assert "HRESULT WINAPI UiaDisconnectAllProviders(void)" in patch_0112
    assert "while (!list_empty(&provider_thread.nodes_list))" in patch_0112

    print(
        f"wine_fresh_prefix_and_compat_test: PASS "
        f"({len(asm_entries)} FontSubstitutes aligned, UTF-8 BOM + 0111/0112 verified)"
    )


if __name__ == "__main__":
    main()
