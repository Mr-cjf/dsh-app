#!/usr/bin/env python3
"""Unit tests for tooling/ohos/toolchain.py: no SDK, no build, no network.

Only pure helpers are covered: ABI allowlist, Rust target/Toolchain contract,
Dart floor, secret/build-product exclusion, Cargokit crate resolution and the
frozen-copy staging that keeps rust_builder/ and rust/ adjacent.
"""
import json
import os
from pathlib import Path
import sys
import tempfile
import unittest
from unittest import mock

sys.path.insert(0, str(Path(__file__).resolve().parent / 'ohos'))

import toolchain  # noqa: E402


def write(path, text=''):
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(text, encoding='utf-8')
    return path


class AbiTest(unittest.TestCase):
    def test_arm64_is_the_only_verified_abi(self):
        spec = toolchain.abi_spec('ohos-arm64')
        self.assertEqual(spec['rust'], 'aarch64-unknown-linux-ohos')
        self.assertEqual(spec['ohos'], 'arm64-v8a')
        self.assertEqual(spec['clang'], 'aarch64-linux-ohos')
        self.assertEqual(spec['engine'], 'ohos-arm64')

    def test_declared_second_abi_is_rejected_with_evidence_gap(self):
        with self.assertRaises(ValueError) as raised:
            toolchain.abi_spec('ohos-x64')
        message = str(raised.exception)
        self.assertIn('未验证', message)
        self.assertIn('x86_64-unknown-linux-ohos', message)
        self.assertIn('abiFilters', message)

    def test_unknown_abi_is_rejected(self):
        with self.assertRaises(ValueError) as raised:
            toolchain.abi_spec('ohos-mips')
        self.assertIn('未知 ABI', str(raised.exception))


class RustContractTest(unittest.TestCase):
    def test_installed_target_passes(self):
        installed = 'aarch64-unknown-linux-ohos\nx86_64-unknown-linux-gnu\n'
        self.assertEqual(
            toolchain.require_target('1.95.0', 'aarch64-unknown-linux-ohos', installed),
            'aarch64-unknown-linux-ohos')

    def test_missing_target_names_the_exact_command(self):
        with self.assertRaises(ValueError) as raised:
            toolchain.require_target('1.95.0', 'aarch64-unknown-linux-ohos',
                                     'x86_64-unknown-linux-gnu\n')
        message = str(raised.exception)
        self.assertIn('aarch64-unknown-linux-ohos', message)
        self.assertIn('不自动安装', message)
        self.assertIn('rustup target add --toolchain 1.95.0', message)

    def test_pinned_defaults_are_explicit(self):
        self.assertEqual(toolchain.RUST_TOOLCHAIN, '1.95.0')
        self.assertEqual(toolchain.RUST_TARGET, 'aarch64-unknown-linux-ohos')
        self.assertEqual(toolchain.FLUTTER_VERSION, '3.50.0+ohos-1.3.3')
        self.assertEqual(toolchain.FLUTTER_COMMIT,
                         '6e0a8da6a027845897a18c6683440a2836afdeed')
        self.assertEqual(toolchain.FLUTTER_ENGINE,
                         '371f77202a73e8dff57a8b3bff75bca55c090aee')
        self.assertEqual(toolchain.DART_OHOS, (3, 14, 0))


class DartFloorTest(unittest.TestCase):
    def test_version_parsing(self):
        self.assertEqual(toolchain.version_tuple('3.13.4 (stable)', 'Dart'), (3, 13, 4))
        with self.assertRaises(ValueError):
            toolchain.version_tuple('no digits here', 'Dart')

    def test_at_or_above_floor_passes(self):
        self.assertEqual(toolchain.require_dart((3, 13, 4)), (3, 13, 4))
        self.assertEqual(toolchain.require_dart((3, 14, 0)), (3, 14, 0))

    def test_below_floor_fails_with_actual_version(self):
        with self.assertRaises(ValueError) as raised:
            toolchain.require_dart((3, 12, 2))
        message = str(raised.exception)
        self.assertIn('3.12.2', message)
        self.assertIn('3.13.4', message)

    def test_bundled_version_file_wins_over_running_dart(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            write(root / 'bin/cache/dart-sdk/version', '3.13.4\n')
            with mock.patch.object(toolchain, 'probe') as probe:
                self.assertEqual(toolchain.dart_version(root), (3, 13, 4))
                probe.assert_not_called()


class FlutterIdentityTest(unittest.TestCase):
    """Synthetic SDK fixtures: NOT actual OHOS Flutter SDK output."""

    def sdk(self, root, engine=None, git=True):
        write(root / 'packages/flutter_tools/lib/src/commands/build_hap.dart', '// ohos\n')
        write(root / 'version', '3.50.0\n')
        write(root / 'bin/internal/engine.version',
              (engine or toolchain.FLUTTER_ENGINE) + '\n')
        if git:
            (root / '.git').mkdir()
        return root

    def test_pinned_checkout_with_engine_and_ohos_task_passes(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = self.sdk(Path(temporary))
            with mock.patch.object(toolchain, 'probe',
                                   return_value=toolchain.FLUTTER_COMMIT + '\n'):
                self.assertEqual(toolchain.flutter_identity(root), '3.50.0')

    def test_engine_or_commit_mismatch_is_rejected(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = self.sdk(Path(temporary), engine='0' * 40)
            with self.assertRaises(ValueError) as raised:
                toolchain.flutter_identity(root)
            self.assertIn('引擎修订', str(raised.exception))
        with tempfile.TemporaryDirectory() as temporary:
            root = self.sdk(Path(temporary))
            with mock.patch.object(toolchain, 'probe', return_value='0' * 40 + '\n'):
                with self.assertRaises(ValueError) as raised:
                    toolchain.flutter_identity(root)
            self.assertIn(toolchain.FLUTTER_COMMIT, str(raised.exception))


class ExclusionTest(unittest.TestCase):
    def test_build_products_and_vcs_are_excluded(self):
        for relative in ('target/debug/x.rlib', 'build/out', '.dart_tool/x',
                         '.git/HEAD', 'oh_modules/pkg/a.d.ts', '.cxx/a.o',
                         '.hvigor/cache', '.vendor/prepare-1/a', '.idea/a.xml'):
            self.assertTrue(toolchain.excluded(Path(relative)), relative)

    def test_signing_material_is_excluded(self):
        for relative in ('signing/default.p12', 'foo/app.p7b', 'bar/a.jks',
                         'keystore/a.keystore'):
            self.assertTrue(toolchain.excluded(Path(relative)), relative)

    def test_dependency_pem_fixture_is_kept(self):
        # puressh ships real *.pem test fixtures inside vendor; dropping them
        # would break that crate's own build in a relocated scratch tree.
        self.assertFalse(toolchain.excluded(
            Path('vendor/puressh-0.2.9/tests/fixtures/pkcs11/p384-cert.pem')))

    def test_ordinary_sources_are_kept(self):
        for relative in ('src/lib.rs', 'Cargo.toml', 'vendor/x/build.rs',
                         'src/generated/bindings_generated.rs'):
            self.assertFalse(toolchain.excluded(Path(relative)), relative)


class CargokitLayoutTest(unittest.TestCase):
    CMAKE = ('cmake_minimum_required(VERSION 3.10)\n'
             'set(PROJECT_NAME "dsh_core")\n'
             'apply_cargokit(${PROJECT_NAME} ../../../../../rust dsh_core "")\n')

    def builder(self):
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        app = Path(temporary.name) / 'app'
        builder = app / 'rust_builder'
        write(builder / 'ohos/src/main/cpp/CMakeLists.txt', self.CMAKE)
        write(app / 'rust' / 'Cargo.toml', '[package]\nname = "dsh_core"\n')
        return builder

    def test_relative_crate_resolves_to_sibling_rust_tree(self):
        builder = self.builder()
        crate = toolchain.cargokit_crate(builder)
        self.assertEqual(crate.parent, builder.parent)
        self.assertEqual(crate.name, 'rust')
        self.assertEqual([label for label, _ in toolchain.native_sources(builder)],
                         ['rust_builder', 'rust'])

    def test_missing_cargo_manifest_fails(self):
        builder = self.builder()
        (builder.parent / 'rust' / 'Cargo.toml').unlink()
        with self.assertRaises(ValueError) as raised:
            toolchain.cargokit_crate(builder)
        self.assertIn('Cargo.toml', str(raised.exception))

    def test_absolute_manifest_directory_is_rejected(self):
        builder = self.builder()
        # A genuinely absolute path (resolved inside this temp fixture) so the
        # rejection is exercised on Windows too, where '/elsewhere/rust' is not
        # absolute. The absolute --crate form itself stays forbidden.
        absolute = (builder.parent / 'elsewhere' / 'rust').resolve()
        self.assertTrue(absolute.is_absolute())
        write(builder / 'ohos/src/main/cpp/CMakeLists.txt',
              self.CMAKE.replace('../../../../../rust', absolute.as_posix()))
        with self.assertRaises(ValueError) as raised:
            toolchain.cargokit_crate(builder)
        self.assertIn('相对路径', str(raised.exception))

    def test_missing_cmake_entry_fails(self):
        with tempfile.TemporaryDirectory() as temporary:
            with self.assertRaises(ValueError) as raised:
                toolchain.cargokit_crate(Path(temporary) / 'rust_builder')
            self.assertIn('CMake', str(raised.exception))


class StageTest(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        self.root = Path(temporary.name)
        self.builder = self.root / 'app' / 'rust_builder'
        write(self.builder / 'ohos/src/main/cpp/CMakeLists.txt',
              CargokitLayoutTest.CMAKE)
        write(self.builder / 'pubspec.yaml', 'name: rust_lib_dsh_core\n')
        write(self.builder / 'target/stale.bin', 'stale')
        write(self.builder / 'ohos/build/stale.txt', 'stale')
        write(self.root / 'app' / 'rust' / 'Cargo.toml', '[package]\nname = "dsh_core"\n')
        write(self.root / 'app' / 'rust' / 'src/lib.rs', 'pub fn f() {}\n')
        write(self.root / 'app' / 'rust' / 'target/debug/junk', 'junk')

    def test_stage_keeps_siblings_and_drops_products(self):
        sources = toolchain.native_sources(self.builder)
        staged = self.root / 'scratch'
        copied = toolchain.stage(sources, staged)
        self.assertTrue((staged / 'rust_builder/ohos/src/main/cpp/CMakeLists.txt').is_file())
        self.assertTrue((staged / 'rust/src/lib.rs').is_file())
        self.assertEqual(toolchain.cargokit_crate(staged / 'rust_builder').parent, staged)
        self.assertFalse((staged / 'rust/target').exists())
        self.assertFalse((staged / 'rust_builder/target').exists())
        self.assertFalse((staged / 'rust_builder/ohos/build').exists())
        self.assertNotIn('rust_builder/target/stale.bin', copied)
        self.assertNotIn('rust_builder/ohos/build/stale.txt', copied)
        self.assertIn('rust/src/lib.rs', copied)
        manifest = json.loads((staged / 'manifest.json').read_text(encoding='utf-8'))
        self.assertEqual(manifest['files'], copied)

    def test_source_change_between_freezes_is_refused(self):
        sources = toolchain.native_sources(self.builder)
        frozen = toolchain.freeze(sources)
        changed = dict(frozen)
        changed['rust/src/lib.rs'] = '0' * 64
        with mock.patch.object(toolchain, 'freeze', side_effect=[frozen, changed]):
            with self.assertRaises(ValueError) as raised:
                toolchain.stage(sources, self.root / 'scratch')
        self.assertIn('复制期间源码变化', str(raised.exception))

    def test_copied_tree_mismatch_is_refused(self):
        sources = toolchain.native_sources(self.builder)
        frozen = toolchain.freeze(sources)
        with mock.patch.object(toolchain, 'freeze', side_effect=[frozen, frozen]):
            with mock.patch.object(toolchain, 'digest', return_value='1' * 64):
                with self.assertRaises(ValueError) as raised:
                    toolchain.stage(sources, self.root / 'scratch')
        self.assertIn('临时副本与冻结清单不一致', str(raised.exception))


class NativeRootTest(unittest.TestCase):
    """The Cargokit native root is explicit; the hvigor version dir never stands in."""

    EXE = '.exe' if os.name == 'nt' else ''

    def test_missing_native_root_is_refused(self):
        with self.assertRaises(ValueError) as raised:
            toolchain.native_root(None, Path('/sdk/26.0.0'))
        message = str(raised.exception)
        self.assertIn('--native-sdk', message)
        self.assertIn('不能代替', message)

    def test_version_dir_shape_is_not_a_native_root(self):
        with tempfile.TemporaryDirectory() as temporary:
            version = Path(temporary) / '26.0.0'
            for part in ('ets', 'js', 'native', 'toolchains'):
                (version / part).mkdir(parents=True)
            with self.assertRaises(ValueError) as raised:
                toolchain.native_root(str(version), version)
            self.assertIn('llvm', str(raised.exception))

    def test_empty_sysroot_is_refused(self):
        with tempfile.TemporaryDirectory() as temporary:
            native = Path(temporary)
            write(native / ('llvm/bin/clang' + self.EXE), 'x')
            write(native / ('llvm/bin/llvm-ar' + self.EXE), 'x')
            (native / 'sysroot').mkdir()
            with self.assertRaises(ValueError) as raised:
                toolchain.native_root(str(native), Path('/sdk/26.0.0'))
            self.assertIn('sysroot', str(raised.exception))

    def test_complete_native_root_is_resolved(self):
        with tempfile.TemporaryDirectory() as temporary:
            native = Path(temporary)
            write(native / ('llvm/bin/clang' + self.EXE), 'x')
            write(native / ('llvm/bin/llvm-ar' + self.EXE), 'x')
            write(native / 'sysroot/include/stddef.h', 'x')
            resolved = toolchain.native_root(str(native), Path('/sdk/26.0.0'))
            self.assertEqual(resolved, native.resolve())


class ExplicitToolTest(unittest.TestCase):
    def test_flutter_sdk_flag_is_required(self):
        with self.assertRaises(ValueError) as raised:
            toolchain.executable(None, '--flutter / FLUTTER_OHOS')
        self.assertIn('--flutter / FLUTTER_OHOS', str(raised.exception))

    def test_missing_tool_is_named(self):
        with self.assertRaises(ValueError) as raised:
            toolchain.executable('/no/such/ohpm-binary', '--ohpm')
        self.assertIn('--ohpm', str(raised.exception))

    def test_file_is_not_a_directory(self):
        with tempfile.TemporaryDirectory() as temporary:
            path = write(Path(temporary) / 'native-sdk', 'x')
            with self.assertRaises(ValueError) as raised:
                toolchain.directory(str(path), '--native-sdk')
            self.assertIn('不是目录', str(raised.exception))

    def test_existing_directory_resolves(self):
        with tempfile.TemporaryDirectory() as temporary:
            resolved = toolchain.directory(temporary, '--sdk')
            self.assertTrue(resolved.is_absolute())
            self.assertTrue(resolved.is_dir())


if __name__ == '__main__':
    unittest.main()
