#!/usr/bin/env python3
"""Offline source provenance and unsigned/signed packaging regression tests."""
import io
import sys
import importlib.util
import hashlib
import json
import os
from pathlib import Path
import subprocess
import tempfile
import unittest
from unittest.mock import patch
import zipfile

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "scripts"))
from v2_product_contract import REQUIRED_GUEST, REQUIRED_HOST
spec = importlib.util.spec_from_file_location("ci_release", ROOT / "scripts/verify_ci_release.py")
release = importlib.util.module_from_spec(spec)
spec.loader.exec_module(release)
APP = {"bundleName": "com.vintage.pomelopro", "versionName": "1.3.3", "versionCode": 1003003}


def write(path, text):
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(text, encoding="utf-8")


def git(root, *args):
    return subprocess.check_output(["git", "-C", str(root), *args], text=True,
                                   stderr=subprocess.PIPE).strip()


def init_repo(root):
    root.mkdir(parents=True, exist_ok=True)
    git(root, "init", "-q")
    git(root, "config", "user.name", "CI test")
    git(root, "config", "user.email", "ci-test@example.invalid")
    write(root / "AppScope/app.json5", json.dumps({"app": APP}))
    commit(root)


def commit(root):
    git(root, "add", ".")
    git(root, "commit", "-qm", "test fixture")


class SourceTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory(prefix="winehua-ci-test-")
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name) / "root"
        init_repo(self.root)
        self.sha = git(self.root, "rev-parse", "HEAD")

    def test_source_and_annotated_tag(self):
        git(self.root, "tag", "-am", "RC", "rc-1.3.3")
        result = release.verify_source(self.root, self.sha, "rc-1.3.3")
        self.assertEqual(result["app"], APP)
        self.assertEqual(result["commit"], self.sha)

    def test_final_snapshot_preserves_numeric_app_version(self):
        git(self.root, "tag", "-am", "Final snapshot", "rc-1.3.3-final")
        result = release.verify_source(self.root, self.sha, "rc-1.3.3-final")
        self.assertEqual(result["app"], APP)
        self.assertEqual(result["releaseTag"], "rc-1.3.3-final")

    def test_final_qualifier_does_not_relax_version_or_suffix_checks(self):
        for tag in ("rc-1.3.2-final", "rc-1.3.30-final", "rc-1.3.3-final-extra",
                    "rc-1.3.3-FINAL", "rc-1.3.3-rc1", "rc-1.3.3-final-final"):
            with self.subTest(tag=tag):
                git(self.root, "tag", tag)
                with self.assertRaisesRegex(ValueError, "versionName"):
                    release.verify_source(self.root, self.sha, tag)

    def test_final_tag_cannot_point_to_another_commit(self):
        git(self.root, "tag", "-am", "Final snapshot", "rc-1.3.3-final")
        write(self.root / "another.txt", "new source")
        commit(self.root)
        with self.assertRaisesRegex(ValueError, "different commit"):
            release.verify_source(self.root, git(self.root, "rev-parse", "HEAD"), "rc-1.3.3-final")

    def test_dev_labels_keep_their_existing_contract(self):
        git(self.root, "tag", "dev-winsteam-2.0-p0")
        result = release.verify_source(self.root, self.sha, "dev-winsteam-2.0-p0")
        self.assertEqual(result["app"], APP)

    def test_version_tag_must_match_the_app(self):
        git(self.root, "tag", "v1.3.3")
        self.assertEqual(release.verify_source(self.root, self.sha, "v1.3.3")["app"], APP)
        git(self.root, "tag", "v1.3.4")
        with self.assertRaisesRegex(ValueError, "versionName"):
            release.verify_source(self.root, self.sha, "v1.3.4")

    def test_fetch_annotated_tag_preserves_checkout_lightweight_ref(self):
        git(self.root, "tag", "-am", "RC", "rc-1.3.3")
        checkout = Path(self.temp.name) / "checkout"
        checkout.mkdir()
        git(checkout, "init", "-q")
        git(checkout, "fetch", "--depth=1", "--no-tags", str(self.root), self.sha)
        git(checkout, "checkout", "-q", "--detach", "FETCH_HEAD")
        # Matches actions/checkout's shallow, SHA-targeted tag representation.
        git(checkout, "tag", "rc-1.3.3", self.sha)
        git(checkout, "fetch", "--depth=1", "--no-tags", str(self.root), "refs/tags/rc-1.3.3")
        self.assertEqual(git(checkout, "rev-parse", "FETCH_HEAD^{commit}"), self.sha)
        self.assertEqual(git(checkout, "cat-file", "-t", "refs/tags/rc-1.3.3"), "commit")
        self.assertEqual(release.verify_source(checkout, self.sha, "rc-1.3.3")["commit"], self.sha)

    def test_sha_checkout_without_local_tag_is_recreated(self):
        git(self.root, "tag", "-am", "RC", "rc-1.3.3")
        checkout = Path(self.temp.name) / "checkout"
        checkout.mkdir()
        git(checkout, "init", "-q")
        git(checkout, "fetch", "--depth=1", "--no-tags", str(self.root), self.sha)
        git(checkout, "checkout", "-q", "--detach", "FETCH_HEAD")
        git(checkout, "fetch", "--depth=1", "--no-tags", str(self.root), "refs/tags/rc-1.3.3")
        with self.assertRaisesRegex(ValueError, "not in checkout"):
            release.verify_source(checkout, self.sha, "rc-1.3.3")
        git(checkout, "tag", "rc-1.3.3", self.sha)
        self.assertEqual(release.verify_source(checkout, self.sha, "rc-1.3.3")["commit"], self.sha)

    def test_wrong_sha_and_version(self):
        with self.assertRaises(ValueError):
            release.verify_source(self.root, "0" * 40, "")
        git(self.root, "tag", "rc-1.3.2")
        with self.assertRaisesRegex(ValueError, "versionName"):
            release.verify_source(self.root, self.sha, "rc-1.3.2")

    def test_tag_must_point_to_built_commit(self):
        git(self.root, "tag", "rc-1.3.3")
        write(self.root / "another.txt", "changed")
        commit(self.root)
        with self.assertRaisesRegex(ValueError, "different commit"):
            release.verify_source(self.root, git(self.root, "rev-parse", "HEAD"), "rc-1.3.3")

    def test_recursive_gitlinks_not_branch_tips(self):
        child = self.root / "thirdparty/test"
        init_repo(child)
        git(self.root, "submodule", "add", "./thirdparty/test", "thirdparty/test")
        commit(self.root)
        sha = git(self.root, "rev-parse", "HEAD")
        result = release.verify_source(self.root, sha, "")
        self.assertEqual(result["submodules"]["thirdparty/test"], git(child, "rev-parse", "HEAD"))
        write(child / "other.txt", "newer branch tip")
        commit(child)
        with self.assertRaisesRegex(ValueError, "gitlink mismatch"):
            release.verify_source(self.root, sha, "")
        child.rename(self.root / "saved-child")
        child.mkdir()
        with self.assertRaisesRegex(ValueError, "not initialized"):
            release.verify_source(self.root, sha, "")

    def test_dirty_source_fails(self):
        write(self.root / "AppScope/app.json5", json.dumps({"app": dict(APP, vendor="dirty")}))
        with self.assertRaises(subprocess.CalledProcessError):
            release.verify_source(self.root, self.sha, "")

    def test_runtime_records_selected_wine_gitlink(self):
        child = self.root / 'thirdparty/wine-valve'
        init_repo(child)
        git(self.root, 'submodule', 'add', './thirdparty/wine-valve', 'thirdparty/wine-valve')
        commit(self.root)
        target = self.root / 'build/runtime-manifest.json'
        write(target, json.dumps(dict(schemaVersion=1, payload='wine-data.zip')))
        identity = release.record_runtime(self.root, target, child, 'arm64-v8a', 'aarch64')
        self.assertEqual(identity['submodules']['thirdparty/wine-valve'], git(child, 'rev-parse', 'HEAD'))
        self.assertEqual(identity['commit'], git(self.root, 'rev-parse', 'HEAD'))
        self.assertEqual(json.loads(target.read_text())['payload'], 'wine-data.zip')
        with self.assertRaisesRegex(ValueError, 'pinned in-repository'):
            release.record_runtime(self.root, target, self.root / 'untracked-wine', 'arm64-v8a', 'aarch64')

    def test_artifact_version_and_architecture(self):
        modules = ("wine-valve", "fex", "box64", "mesa", "virglrenderer", "gstreamer",
                   "gnutls", "nettle", "glib", "pcre2", "dxvk", "dxvk-modern")
        submodules = {"thirdparty/" + module: hashlib.sha1(module.encode()).hexdigest()
                      for module in modules}
        manifest = {"commit": self.sha, "releaseTag": "rc-1.3.3", "app": APP,
                    "submodules": submodules}
        hap = self.root / "test.hap"
        def create(app, machine=183, stale_wine=False, corrupt_runtime=False,
                   include_version=True, stale_mesa=False, missing_memory_probe=False, include_smoke=False, app_record=None, old_origin=False):
            guest = io.BytesIO()
            with zipfile.ZipFile(guest, 'w') as wine:
                for name in REQUIRED_GUEST: wine.writestr(name, b'guest')
            with zipfile.ZipFile(hap, "w") as archive:
                archive.writestr("module.json", json.dumps({"app": dict(app, minAPIVersion=60100023, targetAPIVersion=60100023)}))
                header = b"\x7fELF\x02\x01" + bytes(12) + machine.to_bytes(2, "little")
                libraries = ["libentry.so", "libwine_child.so", "libwinehua_vtest_server.so",
                             "libvirglrenderer.so.1", "libvirgl_child.so"]
                if include_smoke:
                    libraries.append("libsmoke_napi.so")
                if not missing_memory_probe:
                    libraries.append('libwinehua_native_memory_probe.so')
                for name in set(libraries) | set(REQUIRED_HOST):
                    archive.writestr("libs/arm64-v8a/" + name, header)
                archive.writestr("resources/rawfile/wine-data.zip", guest.getvalue())
                version = {module: submodules["thirdparty/" + module][:10] for module in ('wine-valve', 'fex')}
                version['arch'] = 'arm64-v8a:aarch64'
                if stale_wine:
                    version["wine-valve"] = "0" * 10
                if include_version:
                    archive.writestr("resources/rawfile/wine_runtime.version",
                                     ";".join(f"{key}={value}" for key, value in version.items()))
                provenance = dict(commit=self.sha, nativeArch='arm64-v8a', wineArch='aarch64',
                                  wineSource='thirdparty/wine-valve', submodules=dict(submodules))
                if app_record is not None:
                    archive.writestr('resources/rawfile/application-build.json', json.dumps(app_record))
                if old_origin:
                    provenance['commit'] = '1' * 40
                if stale_mesa:
                    provenance['submodules']['thirdparty/mesa'] = '0' * 40
                archive.writestr("resources/rawfile/wine-runtime-manifest.json", json.dumps({
                    "schemaVersion": 1, "payload": "wine-data.zip",
                    "sourceBuild": provenance,
                    "payloadSha256": hashlib.sha256(b"stale" if corrupt_runtime else guest.getvalue()).hexdigest()
                }))
        create(APP)
        self.assertEqual(release.verify_artifact(hap, manifest)["app"], APP)
        with self.assertRaisesRegex(ValueError, 'compile SDK'):
            release.verify_artifact(hap, manifest, '26.0.1.130')
        create(dict(APP, compileSdkVersion='26.0.1.130'))
        self.assertEqual(release.verify_artifact(hap, manifest, '26.0.1.130')['app'], APP)
        create(APP, old_origin=True)
        with self.assertRaisesRegex(ValueError, 'source or architecture'):
            release.verify_artifact(hap, manifest)
        create(APP, old_origin=True, app_record=release.application_build_record(manifest))
        with patch('upstream_release_runtime.verify_hap') as selected:
            self.assertEqual(release.verify_artifact(hap, manifest)['commit'], self.sha)
            selected.assert_called_once_with(hap)
        with patch('upstream_release_runtime.verify_hap', side_effect=ValueError('selected component changed')):
            with self.assertRaisesRegex(ValueError, 'selected component changed'):
                release.verify_artifact(hap, manifest)
        create(APP, old_origin=True, app_record=dict(release.application_build_record(manifest), sourceReceiptSha256='0' * 64))
        with self.assertRaisesRegex(ValueError, 'effective application source'):
            release.verify_artifact(hap, manifest)
        create(APP, include_smoke=True)
        with self.assertRaisesRegex(ValueError, "Device test payload"):
            release.verify_artifact(hap, manifest)
        create(dict(APP, versionCode=1003002))
        with self.assertRaisesRegex(ValueError, "versionCode"):
            release.verify_artifact(hap, manifest)
        create(APP, 62)
        with self.assertRaisesRegex(ValueError, "AArch64"):
            release.verify_artifact(hap, manifest)
        create(APP, stale_wine=True)
        with self.assertRaisesRegex(ValueError, "wine-valve runtime.*differs from pinned"):
            release.verify_artifact(hap, manifest)
        create(APP, stale_mesa=True)
        with self.assertRaisesRegex(ValueError, 'runtime submodule.*mesa'):
            release.verify_artifact(hap, manifest)
        create(APP, missing_memory_probe=True)
        with self.assertRaises(KeyError):
            release.verify_artifact(hap, manifest)
        create(APP, corrupt_runtime=True)
        with self.assertRaisesRegex(ValueError, "SHA-256 manifest"):
            release.verify_artifact(hap, manifest)
        create(APP, include_version=False)
        with self.assertRaises(KeyError):
            release.verify_artifact(hap, manifest)


class PackagingTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory(prefix="winehua-package-test-")
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name)
        for name in ("package.sh", "env.sh", "normalize_unsigned_hap.py"):
            write(self.root / "scripts" / name, (ROOT / "scripts" / name).read_text(encoding="utf-8"))
        # These tests isolate unsigned/signing behavior. Runtime byte validation
        # has dedicated component tests, and the fake hvigor below emits no ELF.
        for name in ('normalize_runtime_identity.py', 'runtime_library_guard.py',
                     'prepare_steam_gpu_dependency.py', 'prepare_windows_steam_runtime.py',
                     'v2_product_contract.py',
                     'check_runtime_components.py', 'verify_x11_runtime.py',
                     'retire_linux_build_outputs.py'):
            write(self.root / 'scripts' / name, '# packaging test validator stub\n')
        write(self.root / "AppScope/app.json5", json.dumps({"app": APP}))
        write(self.root / "entry/build-profile.json5", '{"abiFilters": ["arm64-v8a"]}')
        write(self.root / "entry/src/main/module.json5", '{}')
        self.profile = {"app": {"signingConfigs": [], "products": [{"name": "default",
                        "targetSdkVersion": "6.1.0(23)", "compatibleSdkVersion": "6.1.0(23)"}]}}
        write(self.root / "build-profile.json5", json.dumps(self.profile))
        write(self.root / "sign.py", 'raise SystemExit("unexpected signing invocation")')
        self.hvigor = self.root / "tools/bin/hvigorw"
        write(self.hvigor, '''#!/bin/bash
printf "%s\\n" "$@" > hvigor-arguments.txt
mkdir -p entry/build/default/outputs/default
python3 - <<'PY'
from pathlib import Path
from zipfile import ZipFile
with ZipFile("entry/build/default/outputs/default/entry-default-unsigned.hap", "w") as hap:
    hap.writestr("resources/rawfile/coffee_config.json", "{}")
    hap.writestr("module.json", Path("AppScope/app.json5").read_text())
PY
''')
        self.hvigor.chmod(0o755)
        # No compiler runs in this fixture. Satisfy env.sh's toolchain identity
        # probe without downloading a toolchain into every TemporaryDirectory.
        llvm = self.root / 'llvm-fixture'
        write(llvm / 'bin/arm64ec-w64-mingw32-clang', '#!/bin/sh\nexit 0\n')
        write(llvm / 'bin/llvm-ar', '#!/bin/sh\nprintf "obj.arm64ec/fixture.o\\n"\n')
        for tool in (llvm / 'bin').iterdir():
            tool.chmod(0o755)
        self.env = dict(os.environ, TOOL_HOME=str(self.root / "tools"), WAYLAND_SCANNER="/bin/true",
                        LLVM_MINGW=str(llvm),
                        NATIVE_ARCH="arm64-v8a", USER_PROFILE_DIR=str(self.root / "mount"),
                        USER_SIGNATURE_DIR=str(self.root / "signatures"))
        self.env.pop("SOURCE_BUILD_MANIFEST", None)  # fixture owns its source inputs

    def run_package(self, target):
        return subprocess.run(["bash", str(self.root / "scripts/package.sh"), target],
                              env=self.env, text=True, stdout=subprocess.PIPE, stderr=subprocess.STDOUT)

    def test_unsigned_does_not_sign_or_import_private_mount(self):
        write(self.root / "mount/build-profile.json5", "private invalid profile must not be imported")
        (self.root / "signatures").mkdir()
        result = self.run_package("hap-unsigned")
        self.assertEqual(result.returncode, 0, result.stdout)
        self.assertFalse((self.root / "entry/build/default/outputs/default/entry-default-signed.hap").exists())
        self.assertEqual(json.loads((self.root / "build-profile.json5").read_text()), self.profile)
        self.assertIn('buildMode=release', (self.root / 'hvigor-arguments.txt').read_text().splitlines())
        with zipfile.ZipFile(self.root / "entry/build/default/outputs/default/entry-default-unsigned.hap") as hap:
            self.assertEqual(hap.namelist()[0], "module.json")
            self.assertEqual(json.loads(hap.read("module.json"))["app"], APP)

    def test_signed_default_still_requires_signing(self):
        result = self.run_package("hap")
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("signingConfigs is empty", result.stdout)
        self.assertFalse((self.root / "entry/build").exists())

    def test_ci_unsigned_finalizes_source_build_with_selected_lock_present(self):
        write(self.root / 'docs/upstream-sync/release-runtime.lock.json', '{}')
        write(self.root / 'scripts/package_selected_upstream.py', 'print("selected runtime")\n')
        write(self.root / 'scripts/source_build_contract.py', 'print("finalize source build")\n')
        selected = self.run_package('hap-unsigned')
        self.assertEqual(selected.returncode, 0, selected.stdout)
        self.assertIn('selected runtime', selected.stdout)

        manifest = self.root / 'ci-source.json'
        write(manifest, '{}')
        self.env['SOURCE_BUILD_MANIFEST'] = str(manifest)
        candidate = self.run_package('hap-unsigned')
        self.assertEqual(candidate.returncode, 0, candidate.stdout)
        self.assertIn('finalize source build', candidate.stdout)
        self.assertNotIn('selected runtime', candidate.stdout)

    def test_unsigned_rejects_signing_profile(self):
        self.profile["app"]["signingConfigs"] = [{"name": "private"}]
        write(self.root / "build-profile.json5", json.dumps(self.profile))
        result = self.run_package("hap-unsigned")
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("unsigned profile", result.stdout)

    def test_missing_unsigned_output_is_failure(self):
        write(self.hvigor, '#!/bin/bash\nexit 0\n')
        result = self.run_package("hap-unsigned")
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("unsigned HAP missing", result.stdout)


if __name__ == "__main__":
    unittest.main(verbosity=2)
