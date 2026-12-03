#!/usr/bin/env python3
"""Unsigned DSH App OHOS preparation and strict ArkTS compilation.

All tools are explicit and preflighted; nothing is installed automatically and
no signing material, runtime or device is involved. Two SDK roots stay distinct:

  --sdk         HarmonyOS/OpenHarmony SDK version directory
                (ets/ js/ native/ toolchains/) handed to hvigor
  --native-sdk  OpenHarmony native SDK root (llvm/ and sysroot/) handed to
                Cargokit through OHOS_SDK_HOME

Preparation restores the original Dart resolution on every exit; a successful
run retains a unique private dependency tree for the checker.
"""
import argparse
from collections import namedtuple
import hashlib
import importlib.util
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile
import zipfile

HERE = Path(__file__).resolve().parent
APP = HERE.parents[1] / 'app'
REGISTRY = Path('entry/src/main/ets/plugins/GeneratedPluginRegistrant.ets')
# Official oh-flutter stable release (tag 3.50.0+ohos-1.3.3, Dart 3.14.0 OHOS
# fork). The release tag is not asserted against <root>/version display text;
# the exact git HEAD and engine revision are checked instead.
FLUTTER_VERSION = '3.50.0+ohos-1.3.3'
FLUTTER_COMMIT = '6e0a8da6a027845897a18c6683440a2836afdeed'
FLUTTER_ENGINE = '371f77202a73e8dff57a8b3bff75bca55c090aee'
DART_OHOS = (3, 14, 0)
MIN_DART = (3, 13, 4)
SDK_API = 26
RUST_TOOLCHAIN = '1.95.0'
RUST_TARGET = 'aarch64-unknown-linux-ohos'
# The pinned private OHOS SDK caches an arm64 engine only. An abiFilters entry is
# a declaration, not evidence that an ABI has an engine, a linker or a sysroot.
ABIS = {
    'ohos-arm64': {'rust': RUST_TARGET, 'ohos': 'arm64-v8a',
                   'clang': 'aarch64-linux-ohos', 'engine': 'ohos-arm64'},
}
UNVERIFIED_ABIS = {
    'ohos-arm': 'armv7-unknown-linux-ohos',
    'ohos-x64': 'x86_64-unknown-linux-ohos',
}
# Build products, generated trees and VCS data never enter a scratch copy or a
# frozen input manifest.
EXCLUDED = frozenset({'target', 'build', '.dart_tool', '.git', 'oh_modules',
                      'node_modules', '.cxx', '.hvigor', '.vendor', '.idea'})
# Signing material is never copied, hashed or reported. Only signing containers
# are listed: dependency source trees legitimately ship *.pem test fixtures, and
# dropping one from a relocated crate tree would break that crate's own build.
SECRET_PATTERNS = ('*.p12', '*.pfx', '*.jks', '*.keystore', '*.p7b', '*.p8')
SECRET_DIRS = frozenset({'signing', 'signature', 'signatures'})
RUST_TREE = 'rust'
BUILDER_TREE = 'rust_builder'
Tools = namedtuple('Tools', 'flutter root sdk native ohpm hvigor engine env abi toolchain dart')


def run(argv, cwd=None, capture=False, env=None):
    return subprocess.run([str(value) for value in argv], cwd=cwd, check=True,
                          env=env, text=True, encoding='utf-8', errors='replace',
                          stdout=subprocess.PIPE if capture else None,
                          stderr=subprocess.STDOUT if capture else None)


def probe(argv, label, hint=''):
    """Run one bounded read-only probe; name the tool and the remedy on failure."""
    try:
        result = subprocess.run([str(value) for value in argv], check=True,
                                text=True, encoding='utf-8', errors='replace',
                                stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
    except FileNotFoundError:
        raise ValueError('无法执行' + label + ': ' + str(argv[0])
                         + ('；' + hint if hint else '')) from None
    except subprocess.CalledProcessError as error:
        output = (error.stdout or '').strip()
        raise ValueError(label + ' 不可用' + ('（' + output + '）' if output else '')
                         + ('；' + hint if hint else '')) from None
    return result.stdout


def helper(name, *args, capture=False):
    return run([sys.executable, '-I', '-B', HERE / name, *args], capture=capture)


def digest(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def executable(value, label):
    if not value:
        raise ValueError('必须显式指定 ' + label)
    path = Path(value).expanduser()
    if not path.is_file():
        raise ValueError(label + ' 不是文件: ' + str(path))
    return path.resolve()


def directory(value, label):
    if not value:
        raise ValueError('必须显式指定 ' + label)
    path = Path(value).expanduser()
    if not path.is_dir():
        raise ValueError(label + ' 不是目录: ' + str(path))
    return path.resolve()


def version_tuple(text, label):
    match = re.search(r'(\d+)\.(\d+)\.(\d+)', text)
    if not match:
        raise ValueError('无法解析' + label + '版本: ' + text.strip())
    return tuple(int(part) for part in match.groups())


def dart_version(root):
    """Read the bundled Dart version from the private SDK, without running Flutter."""
    version_file = root / 'bin/cache/dart-sdk/version'
    if version_file.is_file():
        return version_tuple(version_file.read_text(encoding='utf-8'), 'Dart')
    dart = root / 'bin/cache/dart-sdk/bin' / ('dart.exe' if os.name == 'nt' else 'dart')
    if not dart.is_file():
        raise ValueError('无法读取 Dart 版本：' + str(version_file) + ' 与 ' + str(dart)
                         + ' 均不存在；请先用固定 OHOS Flutter 完成一次 precache'
                         '（本脚本不运行 Flutter）')
    return version_tuple(probe([dart, '--version'], 'Dart'), 'Dart')


def require_dart(version):
    if version < MIN_DART:
        raise ValueError('Dart 版本 ' + '.'.join(map(str, version))
                         + ' 低于 app/pubspec.yaml 要求的 >= '
                         + '.'.join(map(str, MIN_DART))
                         + '；请使用配套的 Flutter OHOS SDK')
    return version


def abi_spec(name):
    if name in ABIS:
        return ABIS[name]
    allowed = ', '.join(sorted(ABIS))
    hint = UNVERIFIED_ABIS.get(name)
    if hint:
        raise ValueError('ABI ' + name + ' 未验证：Rust target ' + hint
                         + ' 与 HAR abiFilters 的声明都不证明已配置的 OHOS 引擎 ABI；'
                         '当前仅允许 ' + allowed)
    raise ValueError('未知 ABI ' + name + '；当前仅允许 ' + allowed)


def require_target(toolchain, target, installed):
    if target not in installed.split():
        raise ValueError('Rust target 未安装: ' + target + '（工具链 ' + toolchain
                         + '）；本脚本不自动安装，请先执行 rustup target add --toolchain '
                         + toolchain + ' ' + target)
    return target


def cargokit_crate(builder):
    """Resolve the crate directory named by rust_builder's Cargokit CMakeLists."""
    cmake = builder / 'ohos/src/main/cpp/CMakeLists.txt'
    if not cmake.is_file():
        raise ValueError('缺少 rust_builder Cargokit CMake 入口: ' + str(cmake))
    match = re.search(r'apply_cargokit\(\s*\$\{PROJECT_NAME\}\s+(\S+)',
                      cmake.read_text(encoding='utf-8'))
    if not match:
        raise ValueError('rust_builder CMakeLists 未声明 apply_cargokit 的 manifest 目录')
    if Path(match[1]).is_absolute():
        raise ValueError('Cargokit manifest 目录必须是 rust_builder 内的相对路径: ' + match[1])
    crate = (cmake.parent / match[1]).resolve()
    if not (crate / 'Cargo.toml').is_file():
        raise ValueError('Cargokit 引用的 crate 不含 Cargo.toml: ' + str(crate))
    return crate


def native_sources(builder):
    """The Cargokit builder plus the Rust crate its relative reference resolves to."""
    return [(BUILDER_TREE, builder), (RUST_TREE, cargokit_crate(builder))]


def excluded(relative):
    """True when a relative path is a build product, VCS data or signing material."""
    return (any(part in EXCLUDED or part in SECRET_DIRS for part in relative.parts)
            or any(Path(relative.name).match(pattern) for pattern in SECRET_PATTERNS))


def freeze(sources):
    """Digest an explicit source list; build products and secrets never enter it."""
    files = {}
    for label, root in sources:
        if root.is_file():
            files[label + '/' + root.name] = digest(root)
            continue
        for path in sorted(root.rglob('*')):
            relative = path.relative_to(root)
            if excluded(relative):
                continue
            if path.is_file():
                files[label + '/' + relative.as_posix()] = digest(path)
            elif not path.is_dir():
                raise ValueError('源码清单包含非文件项: ' + str(path))
    return files


def ignore_entries(parent, names):
    """copytree hook: `parent` is unused, each name is relative to the copied root."""
    return [name for name in names if excluded(Path(name))]


def stage(sources, destination):
    """Copy an explicit source list into one container, keeping sibling layout."""
    before = freeze(sources)
    destination.mkdir(parents=True)
    for label, source in sources:
        target = destination / label
        if source.is_dir():
            shutil.copytree(source, target, symlinks=False, ignore=ignore_entries)
        else:
            target.parent.mkdir(parents=True, exist_ok=True)
            shutil.copyfile(source, target)
    if freeze(sources) != before:
        raise ValueError('复制期间源码变化，拒绝混版构建: ' + str(destination))
    copied = {}
    for path in sorted(destination.rglob('*')):
        if path.is_file():
            copied[path.relative_to(destination).as_posix()] = digest(path)
    if copied != before:
        changed = sorted(set(copied) ^ set(before)) + sorted(
            key for key in copied if key in before and copied[key] != before[key])
        raise ValueError('临时副本与冻结清单不一致: ' + ', '.join(changed[:5]))
    (destination / 'manifest.json').write_text(json.dumps({
        'sources': {label: str(path) for label, path in sources},
        'files': copied,
    }, indent=2) + '\n', encoding='utf-8')
    return copied


def native_root(value, sdk):
    """Validate the native root Cargokit needs; it is never derived from `sdk`."""
    if not value:
        raise ValueError('必须显式指定 --native-sdk 或设置 OHOS_NATIVE_SDK_HOME：'
                         'Cargokit 需要含 llvm/bin/clang 与 sysroot/ 的原生 SDK 根，'
                         + str(sdk) + ' 是交给 hvigor 的版本目录，不能代替它')
    native = directory(value, '--native-sdk')
    suffix = '.exe' if os.name == 'nt' else ''
    for relative in ('llvm/bin/clang' + suffix, 'llvm/bin/llvm-ar' + suffix):
        if not (native / relative).is_file():
            raise ValueError('native SDK 缺少 Cargokit 所需工具: ' + str(native / relative))
    sysroot = native / 'sysroot'
    if not sysroot.is_dir() or not any(sysroot.iterdir()):
        raise ValueError('native SDK 缺少非空 sysroot/: ' + str(sysroot))
    return native


def flutter_identity(root):
    """Verify the pinned OHOS Flutter checkout without running Flutter.

    The release tag display text is not asserted: an actual `--version` string
    need not equal the git tag. Instead the SDK must be the pinned git checkout
    (exact commit), carry the pinned engine revision, and contain the OHOS
    `build_hap.dart` that a standard Flutter lacks. Synthetic fixtures in the
    unit tests are not real SDK output.
    """
    build_hap = root / 'packages/flutter_tools/lib/src/commands/build_hap.dart'
    if not build_hap.is_file():
        raise ValueError('指定 SDK 不是 Flutter OHOS（缺少 build_hap.dart）；'
                         '不允许修改标准 Flutter')
    version_file = root / 'version'
    if not version_file.is_file():
        raise ValueError('Flutter SDK 缺少 version 文件: ' + str(version_file))
    version = version_file.read_text(encoding='utf-8').strip()
    engine_file = root / 'bin/internal/engine.version'
    if not engine_file.is_file():
        raise ValueError('Flutter SDK 缺少 engine.version: ' + str(engine_file)
                         + '；无法校验引擎修订')
    engine = engine_file.read_text(encoding='utf-8').strip().splitlines()
    if not engine or engine[0].strip() != FLUTTER_ENGINE:
        raise ValueError('Flutter OHOS 引擎修订不符：需要 ' + FLUTTER_ENGINE
                         + '，实际为 ' + (engine[0].strip() if engine else '<空>'))
    if not (root / '.git').exists():
        raise ValueError('该 SDK 不是 git 检出，无法校验精确 commit ' + FLUTTER_COMMIT
                         + '；请改用固定 OHOS Flutter git 检出（本脚本不下载或安装）')
    head = probe(['git', '-C', str(root), 'rev-parse', 'HEAD'],
                 'Flutter SDK git HEAD', '请提供固定 OHOS Flutter git 检出')
    if head.strip() != FLUTTER_COMMIT:
        raise ValueError('Flutter OHOS commit 不符：需要 ' + FLUTTER_COMMIT
                         + '，实际为 ' + head.strip())
    return version


def preflight(args):
    """Read-only: verify existing tools and files; install and build nothing."""
    abi = abi_spec(args.abi)
    flutter = executable(args.flutter, '--flutter / FLUTTER_OHOS')
    root = flutter.parent.parent
    if directory(args.private_flutter_sdk, '--private-flutter-sdk') != root:
        raise ValueError('--private-flutter-sdk 必须是显式 Flutter 可执行文件所属 SDK')
    version = flutter_identity(root)
    dart = require_dart(dart_version(root))
    if dart != DART_OHOS:
        raise ValueError('Dart 必须是官方 OHOS 对应版本 '
                         + '.'.join(map(str, DART_OHOS)) + '，实际为 '
                         + '.'.join(map(str, dart))
                         + '；请使用固定 OHOS Flutter 检出（本脚本不下载或安装）')
    builder = APP / BUILDER_TREE
    if cargokit_crate(builder) != (APP / RUST_TREE).resolve():
        raise ValueError('Cargokit 的 crate 必须与 app/' + BUILDER_TREE + ' 相邻: '
                         + str(cargokit_crate(builder)))

    # HarmonyOS SDK version dir for hvigor: ets/js/native/toolchains + API 26.
    sdk = directory(args.sdk, '--sdk')
    for part in ('ets', 'js', 'native', 'toolchains'):
        if not (sdk / part / 'oh-uni-package.json').is_file():
            raise ValueError('SDK 组件缺失: ' + str(sdk / part / 'oh-uni-package.json'))
    api = json.loads((sdk / 'ets/oh-uni-package.json').read_bytes())['apiVersion']
    if api != SDK_API:
        raise ValueError('需要 SDK API ' + str(SDK_API) + '，实际为 ' + str(api))

    # OpenHarmony native SDK root for Cargokit: the real llvm/ and sysroot/.
    # No path is guessed: a missing value fails instead of deriving one.
    native = native_root(args.native_sdk, sdk)

    ohpm = executable(args.ohpm, '--ohpm')
    hvigor = executable(args.hvigor, '--hvigor')
    java = executable(str(Path(args.java_home) / 'bin'
                          / ('java.exe' if os.name == 'nt' else 'java')), '--java-home')
    java_version = probe([java, '-version'], 'JDK',
                        '请通过 --java-home 指向 JDK 17+ 的根目录')
    found = re.search(r'version "(\d+)', java_version)
    if not found or int(found[1]) < 17:
        raise ValueError('JDK 必须为 17 或更新版本，实际: '
                         + java_version.strip().splitlines()[0])
    ohpm_version = probe([ohpm, '--version'], 'ohpm',
                         '请通过 --ohpm 指定固定 OpenHarmony 工具链自带的 ohpm').strip().splitlines()
    hvigor_version = probe([hvigor, '--version'], 'hvigor',
                           '请通过 --hvigor 指定固定 OpenHarmony 工具链自带的 hvigor').strip().splitlines()

    rustup = executable(args.rustup or shutil.which('rustup'), '--rustup')
    toolchain = args.rust_toolchain
    toolchains = probe([rustup, 'toolchain', 'list'], 'rustup').split()
    if not any(name == toolchain or name.startswith(toolchain + '-')
               for name in toolchains):
        raise ValueError('rustup 未安装固定工具链 ' + toolchain
                         + '；本脚本不自动安装，请先执行 rustup toolchain install '
                         + toolchain)
    rustc = probe([rustup, 'run', toolchain, 'rustc', '--version'],
                  'rustc ' + toolchain)
    cargo = probe([rustup, 'run', toolchain, 'cargo', '--version'],
                  'cargo ' + toolchain)
    installed = probe([rustup, 'target', 'list', '--toolchain', toolchain, '--installed'],
                      'rustup target ' + toolchain)
    require_target(toolchain, abi['rust'], installed)

    if not shutil.which('git'):
        raise ValueError('缺少 git（本地补丁应用所需，不访问网络）')
    mode = 'debug' if args.debug else 'release'
    engine = root / 'bin/cache/artifacts/engine' / (
        abi['engine'] if args.debug else abi['engine'] + '-release')
    if not engine.is_dir():
        raise ValueError('缺少已缓存的 OHOS 引擎目录: ' + str(engine))
    # The embedding HAR has a fixed name; other ABI artifacts are not guessed.
    embedding = engine / ('flutter_embedding_' + mode + '.har')
    if not embedding.is_file():
        raise ValueError('缺少已缓存的 OHOS embedding: ' + str(embedding))
    if args.command == 'check':
        executable(str(sdk / 'toolchains' / ('ark_disasm.exe' if os.name == 'nt' else 'ark_disasm')),
                   'SDK ark_disasm')
    env = dict(os.environ,
               JAVA_HOME=str(Path(args.java_home).resolve()),
               FLUTTER_ROOT=str(root),
               # Cargokit's cmake reads exactly OHOS_SDK_HOME and needs llvm/ + sysroot/.
               OHOS_SDK_HOME=str(native),
               # hvigor resolves the SDK by its base directory, never by the native root.
               OHOS_BASE_SDK_HOME=str(sdk.parent),
               CARGOKIT_RUST_TOOLCHAIN=toolchain,
               CARGOKIT_CARGO_LOCKED='1',
               PATH=str(java.parent) + os.pathsep + os.environ.get('PATH', ''),
               PUB_ENVIRONMENT='dsh-ohos-toolchain')
    print('Flutter OHOS: ' + version + ' (' + str(root) + ')')
    print('Dart: ' + '.'.join(map(str, dart)))
    print('HarmonyOS SDK (hvigor): ' + str(sdk) + ' API ' + str(api))
    print('Native SDK (Cargokit): ' + str(native))
    print('ohpm: ' + (ohpm_version[0] if ohpm_version else str(ohpm)))
    print('hvigor: ' + (hvigor_version[0] if hvigor_version else str(hvigor)))
    print('JDK: ' + java_version.strip().splitlines()[0])
    print('Rust: ' + rustc.strip() + ' / ' + cargo.strip()
          + ' / target ' + abi['rust'])
    print('ABI: ' + args.abi + ' -> ' + abi['ohos'] + ', clang ' + abi['clang']
          + ', engine ' + engine.name)
    return Tools(flutter, root, sdk, native, ohpm, hvigor, engine, env, abi,
                 toolchain, dart)


class ResolutionBackup:
    """Byte-preserve original overrides, lock and affected Flutter/pub metadata."""
    def __init__(self, app, temporary):
        self.app, self.temporary = app, temporary
        self.paths = [Path(value) for value in (
            'pubspec_overrides.yaml', 'pubspec.lock', '.flutter-plugins',
            '.flutter-plugins-dependencies', '.dart_tool/package_config.json',
            '.dart_tool/package_graph.json', '.dart_tool/version',
            '.dart_tool/flutter_build/dart_plugin_registrant.dart')]
        self.exists = {}

    def __enter__(self):
        for relative in self.paths:
            path = self.app / relative
            self.exists[relative] = path.exists()
            if path.exists():
                target = self.temporary / relative
                target.parent.mkdir(parents=True, exist_ok=True)
                shutil.copy2(path, target)
        return self

    def __exit__(self, *exception):
        for relative in self.paths:
            path = self.app / relative
            if self.exists[relative]:
                path.parent.mkdir(parents=True, exist_ok=True)
                shutil.copy2(self.temporary / relative, path)
            else:
                path.unlink(missing_ok=True)
        for relative in ('.dart_tool/flutter_build', '.dart_tool'):
            path = self.app / relative
            if path.is_dir() and not any(path.iterdir()):
                path.rmdir()


def sdk_embedding(engine, destination, debug):
    """Prepare the release embedding HAP; debug ships its cached HAR unchanged."""
    if debug:
        return engine / 'flutter_embedding_debug.har'
    source = engine / 'flutter_embedding_release.har'
    output = destination / 'embedding'
    helper('prepare-pasteboard.py', '--input-har', source, '--output', output)
    prepared = output / 'flutter_embedding_release.har'
    helper('prepare-pasteboard.py', '--input-har', source, '--verify-har', prepared)
    return prepared


def require_registry(project):
    path = project / REGISTRY
    if not path.is_file():
        raise ValueError('缺少 Flutter OHOS 正式生成的 GeneratedPluginRegistrant.ets；'
                         '确认固定 OHOS Flutter 的 pub get 已生成该文件，或先运行 --prepare-only')
    return path


def prepare(args, tools):
    flutter, root, sdk, native, ohpm, hvigor, engine, env, abi, toolchain, dart = tools
    project = APP / 'ohos'
    sources = native_sources(APP / BUILDER_TREE)
    # --locked freezes Cargo.lock; it does not mean the resolver may skip network.
    pub = [flutter, 'pub', 'get'] + (['--offline'] if args.offline else [])
    phase = 'offline（缺缓存即失败）' if args.offline else '允许网络解析（Cargo.lock 冻结不等于离线）'
    # All preflight probes completed before creating a directory in the checkout.
    vendor = project / '.vendor'
    vendor.mkdir(exist_ok=True)
    output = Path(tempfile.mkdtemp(prefix='prepare-', dir=vendor))
    success = False
    try:
        with tempfile.TemporaryDirectory(prefix='dsh-pub-restore-') as temporary:
            with ResolutionBackup(APP, Path(temporary)):
                overrides = APP / 'pubspec_overrides.yaml'
                shutil.copyfile(project / 'pubspec_overrides.ohos.yaml', overrides)
                print('pub get: ' + phase)
                run(pub, cwd=APP, env=env)
                config = APP / '.dart_tool/package_config.json'
                helper('vendor_platform_switches.py', '--package-config', config,
                       '--output', output / 'platforms', '--overrides', overrides)
                helper('prepare-forks.py', '--package-config', config,
                       '--output', output / 'forks', '--overrides', overrides)
                run(pub, cwd=APP, env=env)
                helper('prepare-forks.py', '--verify-package-config', config,
                       '--output', output / 'forks')
                registry = require_registry(project)
                # Store absolute roots: the snapshot is relocated from .dart_tool.
                spec = importlib.util.spec_from_file_location('forks', HERE / 'prepare-forks.py')
                module = importlib.util.module_from_spec(spec)
                spec.loader.exec_module(module)
                data = json.loads(config.read_bytes())
                roots = module.package_roots(config)
                for package in data['packages']:
                    package['rootUri'] = roots[package['name']].as_uri() + '/'
                (output / 'package_config.json').write_text(json.dumps(data, indent=2), encoding='utf-8')
                metadata = APP / '.flutter-plugins-dependencies'
                if not metadata.is_file():
                    raise ValueError('Flutter 未生成正式插件依赖元数据')
                shutil.copyfile(metadata, output / 'flutter-plugins-dependencies.json')
                shutil.copyfile(registry, output / 'GeneratedPluginRegistrant.ets')
                # Keep the real OHOS resolution closure as evidence before the
                # standard-lock restore puts the checkout back.
                lock = APP / 'pubspec.lock'
                (output / 'resolution-manifest.json').write_text(json.dumps({
                    'flutterVersion': FLUTTER_VERSION,
                    'flutterCommit': FLUTTER_COMMIT,
                    'flutterEngine': FLUTTER_ENGINE,
                    'dart': '.'.join(map(str, dart)),
                    'pubGet': 'offline' if args.offline else 'network-allowed',
                    'cargoLocked': True,
                    'rustToolchain': toolchain,
                    'abi': args.abi,
                    'pubspecLockSha256': digest(lock) if lock.is_file() else None,
                    'overridesSha256': digest(overrides),
                    'packageConfigSha256': digest(output / 'package_config.json'),
                    'pluginMetadataSha256': digest(output / 'flutter-plugins-dependencies.json'),
                    'registrySha256': digest(registry),
                }, indent=2) + '\n', encoding='utf-8')
                frozen = freeze(sources)
                (output / 'source-manifest.json').write_text(json.dumps({
                    'sources': {label: str(path) for label, path in sources},
                    'files': frozen,
                }, indent=2) + '\n', encoding='utf-8')
                embedding = sdk_embedding(engine, output, args.debug)
                if not args.debug:
                    # Framework changes are limited to the explicitly named private SDK.
                    helper('patch_framework.py', root)
                if not args.prepare_only:
                    original = engine / ('flutter_embedding_debug.har' if args.debug else 'flutter_embedding_release.har')
                    kept = output / 'original-embedding.har'
                    shutil.copy2(original, kept)
                    try:
                        if embedding != original:
                            shutil.copyfile(embedding, original)
                        run([flutter, 'build', 'hap', '--debug' if args.debug else '--release',
                             '--target-platform', abi['engine'], '--no-tree-shake-icons',
                             '--no-pub', '--dart-define=ENABLE_FLEX_OVERFLOW=false'], cwd=APP, env=env)
                        if freeze(sources) != frozen:
                            raise ValueError('构建期间 Rust 源变化，拒绝混版产物: '
                                             + str(APP / BUILDER_TREE))
                        helper('prepare-forks.py', '--verify-package-config', config,
                               '--output', output / 'forks', '--after-build')
                        helper('prepare-forks.py', '--verify-installed', project,
                               '--resolved-config', config)
                    finally:
                        shutil.copy2(kept, original)
                        kept.unlink()
                (output / 'prepared.json').write_text(json.dumps({
                    'flutterVersion': FLUTTER_VERSION, 'project': str(project),
                    'flutterCommit': FLUTTER_COMMIT, 'flutterEngine': FLUTTER_ENGINE,
                    'mode': 'debug' if args.debug else 'release',
                    'abi': args.abi, 'rustToolchain': toolchain,
                    'pubGet': 'offline' if args.offline else 'network-allowed',
                    'registrySha256': digest(registry), 'embedding': str(embedding),
                    'bundleName': bundle_name(project),
                }, indent=2), encoding='utf-8')
                success = True
        print('DSH App preparation: ' + str(output))
    finally:
        if not success:
            shutil.rmtree(output)
            if not any(vendor.iterdir()):
                vendor.rmdir()


def bundle_name(project):
    text = (project / 'AppScope/app.json5').read_text(encoding='utf-8')
    match = re.search(r'"bundleName"\s*:\s*"([^"]+)"', text)
    if not match:
        raise ValueError('AppScope/app.json5 缺少 bundleName')
    return match[1]


def copy_project(source, target):
    # Dereference installed dependency links: no compiler input points back at source.
    # oh_modules stays: it is the installed OHPM closure the check compiles against.
    shutil.copytree(source, target, symlinks=False,
                    ignore=shutil.ignore_patterns('build', '.hvigor', '.cxx', '.vendor',
                                                  '.git', '.dart_tool', 'target',
                                                  'local.properties'))


def replace_scratch(path, old, new, label):
    text = path.read_text(encoding='utf-8')
    if old not in text:
        raise ValueError('临时副本缺少预期的构建配置: ' + label)
    path.write_text(text.replace(old, new, 1), encoding='utf-8')


def replace_scratch_pattern(path, pattern, new, label):
    text = path.read_text(encoding='utf-8')
    text, count = re.subn(pattern, new, text, count=1, flags=re.S)
    if count != 1:
        raise ValueError('临时副本缺少预期的构建配置: ' + label)
    path.write_text(text, encoding='utf-8')


def adapt_scratch(project):
    # The public OpenHarmony SDK has no Huawei login, so the scratch copy uses
    # its build profile without touching the official app/ohos sources.
    replace_scratch(project / 'build-profile.json5',
                    '"runtimeOS": "HarmonyOS"', '"runtimeOS": "OpenHarmony"',
                    'build-profile runtimeOS')
    replace_scratch(project / 'entry/build-profile.json5',
                    '"runtimeOS": "HarmonyOS"', '"runtimeOS": "OpenHarmony"',
                    'entry build-profile runtimeOS')
    profile = (project / 'build-profile.json5').read_text(encoding='utf-8')
    match = re.search(r'"compatibleSdkVersion"\s*:\s*"([^"]+)"', profile)
    if not match:
        raise ValueError('临时副本缺少 compatibleSdkVersion')
    line_start = profile.rfind('\n', 0, match.start()) + 1
    indent = profile[line_start:match.start()]
    profile = (profile[:line_start] + indent + '"compileSdkVersion": "' + match[1]
               + '",\n' + profile[line_start:])
    (project / 'build-profile.json5').write_text(profile, encoding='utf-8')
    replace_scratch_pattern(project / 'hvigor/hvigor-config.json5',
                            r'"modelVersion"\s*:\s*"[^"]+"',
                            '"modelVersion": "6.0.0"',
                            'hvigor-config modelVersion')
    replace_scratch_pattern(project / 'oh-package.json5',
                            r'"modelVersion"\s*:\s*"[^"]+"',
                            '"modelVersion": "6.0.0"',
                            'oh-package modelVersion')
    replace_scratch_pattern(project / 'oh-package.json5',
                            r'"devDependencies"\s*:\s*\{.*?\}',
                            '"devDependencies": {}',
                            'oh-package devDependencies')
    replace_scratch(project / 'entry/src/main/module.json5',
                    '"phone"', '"default"', 'module deviceTypes')


def check(args, tools):
    flutter, root, sdk, native, ohpm, hvigor, engine, env, abi, toolchain, dart = tools
    source = Path(args.source).resolve(strict=True)
    registry = require_registry(source)
    prepared = Path(args.prepared).resolve(strict=True)
    identity = json.loads((prepared / 'prepared.json').read_bytes())
    mode = 'debug' if args.debug else 'release'
    if Path(identity['project']).resolve() != source or identity['mode'] != mode:
        raise ValueError('准备目录的工程或编译模式不一致')
    if digest(registry) != identity['registrySha256'] or registry.read_bytes() != (prepared / 'GeneratedPluginRegistrant.ets').read_bytes():
        raise ValueError('正式注册器与准备结果不一致；重新执行 --prepare-only')
    metadata = json.loads((prepared / 'flutter-plugins-dependencies.json').read_bytes())
    plugins = metadata.get('plugins', {}).get('ohos', [])
    # Require complete installed OHPM closure before copying; never synthesize stubs.
    if not (source / 'oh_modules').is_dir() or not (source / 'entry/oh_modules').is_dir():
        raise ValueError('缺少完整 OHPM 依赖闭包；请先用固定 OHOS 工具完成离线 ohpm install')
    for plugin in plugins:
        if not (Path(plugin['path']) / 'ohos/oh-package.json5').is_file():
            raise ValueError('插件缺少完整 OHOS 源码: ' + plugin['name'])
    work = Path(args.work).resolve()
    if work == source or source in work.parents or work in source.parents:
        raise ValueError('--work 必须在源码工程之外')
    work.mkdir(parents=True, exist_ok=True)
    run_root = Path(tempfile.mkdtemp(prefix='check-', dir=work))
    project = run_root / 'ohos'
    copy_project(source, project)
    require_registry(project)
    inputs = {}
    for path in (source / 'entry/src/main').rglob('*'):
        if path.is_file() and path.suffix in ('.ets', '.ts'):
            relative = path.relative_to(source).as_posix()
            if (project / relative).read_bytes() != path.read_bytes():
                raise ValueError('编译副本字节不同: ' + relative)
            inputs[relative] = digest(path)
    # Preserve complete installed packages AND compile every resolved native plugin.
    adapt_scratch(project)
    nodes = []
    staged = run_root / 'native'
    for plugin in plugins:
        source_dir = Path(plugin['path']).resolve()
        if plugin['name'] == 'rust_lib_dsh_core' or source_dir == (APP / BUILDER_TREE).resolve():
            if staged.exists():
                raise ValueError('插件元数据重复声明 rust_builder: ' + plugin['name'])
            # Cargokit's cpp CMakeLists resolves its crate by a relative path, so the
            # scratch copy needs rust_builder and rust side by side, never the
            # builder alone and never build products from the source checkout.
            stage(native_sources(source_dir), staged)
            crate = cargokit_crate(staged / BUILDER_TREE)
            if crate.parent != staged:
                raise ValueError('Cargokit crate 不在 scratch 内: ' + str(crate))
            nodes.append((plugin['name'], staged / BUILDER_TREE / 'ohos'))
            continue
        destination = run_root / 'plugins' / plugin['name']
        shutil.copytree(source_dir, destination, symlinks=False,
                        ignore=shutil.ignore_patterns('build', '.hvigor', '.cxx', '.git',
                                                      '.dart_tool', 'target'))
        native_dir = destination / 'ohos'
        modules = native_dir / 'oh_modules'
        if not modules.exists():
            shutil.copytree(project / 'entry/oh_modules', modules, symlinks=False)
        nodes.append((plugin['name'], native_dir))
    if not staged.exists():
        raise ValueError('OHOS 插件元数据缺少 rust_builder；无法验证 Cargokit crate 布局')
    # Disable FlutterTask only in the scratch tree: it would regenerate the registry
    # and run Dart again. hvigor's strict ArkTS and HAP tasks remain intact.
    (project / 'hvigorfile.ts').write_text(
        "import { appTasks } from '@ohos/hvigor-ohos-plugin';\n"
        'export default { system: appTasks, plugins: [] };\n', encoding='utf-8')
    (project / 'hvigorconfig.ts').write_text(
        "import { hvigor } from '@ohos/hvigor';\n" + ''.join(
            'hvigor.getHvigorConfig().includeNode(' + json.dumps(name) + ', '
            + json.dumps(str(path)) + ');\n' for name, path in nodes), encoding='utf-8')
    sdk_root = sdk.parent
    if args.hms_stubs:
        sdk_root = Path(helper('hms-stubs/prepare-sdk.py', sdk, run_root,
                               HERE / 'hms-stubs', capture=True).stdout.strip())
        print('UNCOMPILED_HMS：非官方 CoreSpeechKit 声明，仅检查调用方；不证明真机能力')
    (project / 'local.properties').write_text('sdk.dir=' + sdk_root.as_posix() + '\n', encoding='utf-8')
    hvigor_home = run_root / 'home'
    hvigor_home.mkdir()
    # hvigor's SDK comes from local.properties / OHOS_BASE_SDK_HOME; OHOS_SDK_HOME
    # stays the Cargokit native root from preflight.
    env = dict(env, OHOS_BASE_SDK_HOME=str(sdk_root), HVIGOR_USER_HOME=str(hvigor_home))
    env.pop('DEVECO_SDK_HOME', None)
    log = run_root / 'hvigor.log'
    with log.open('w', encoding='utf-8') as stream:
        result = subprocess.run([str(hvigor), '--mode', 'module', '-p', 'product=default',
                                 '-p', 'module=entry@default', '-p', 'buildMode=' + mode,
                                 'assembleHap', '--no-daemon', '--no-parallel', '--no-incremental'],
                                cwd=project, env=env, stdout=stream, stderr=subprocess.STDOUT)
    if result.returncode:
        raise ValueError('hvigor 编译失败，完整诊断: ' + str(log))
    hap = project / 'entry/build/default/outputs/default/entry-default-unsigned.hap'
    with zipfile.ZipFile(hap) as archive:
        abc = archive.read('ets/modules.abc')
    bytecode = run_root / 'modules.abc'
    bytecode.write_bytes(abc)
    disassembly = run_root / 'modules.abc.txt'
    disassembler = sdk / 'toolchains' / ('ark_disasm.exe' if os.name == 'nt' else 'ark_disasm')
    run([disassembler, bytecode, disassembly])
    records = set(re.findall(r'^\.record (\S+)', disassembly.read_text(encoding='utf-8', errors='replace'), re.M))
    bundle = bundle_name(project)
    missing = []
    for relative, expected in inputs.items():
        if digest(source / relative) != expected or digest(project / relative) != expected:
            raise ValueError('编译期间源码变化: ' + relative)
        if relative.endswith('.ets'):
            record = bundle + '.entry.' + relative.removeprefix('entry/src/main/').removesuffix('.ets').replace('/', '.')
            if record not in records:
                missing.append(relative)
    if missing:
        raise ValueError('modules.abc 未覆盖源码: ' + ', '.join(missing))
    text = log.read_text(encoding='utf-8', errors='replace')
    if args.werror and re.search(r'WARN.*(?:ArkTS|entry/src/main)', text):
        raise ValueError('存在 ArkTS 警告，详见 ' + str(log))
    (run_root / 'build-identity.json').write_text(json.dumps({
        'source': str(source), 'sourceFiles': inputs, 'bundleName': bundle,
        'abi': args.abi, 'rustToolchain': toolchain,
        'hapSha256': digest(hap), 'modulesAbcSha256': digest(bytecode),
        'hmsStatus': 'UNCOMPILED_HMS' if args.hms_stubs else 'SDK',
    }, indent=2), encoding='utf-8')
    print('DSH App ArkTS check: ' + str(run_root))


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    sub = parser.add_subparsers(dest='command', required=True)
    for name in ('build', 'check'):
        command = sub.add_parser(name)
        command.add_argument('--flutter', default=os.environ.get('FLUTTER_OHOS'))
        command.add_argument('--private-flutter-sdk', required=True)
        command.add_argument('--sdk', required=True,
                             help='HarmonyOS SDK version directory (ets/js/native/toolchains) for hvigor')
        command.add_argument('--native-sdk', default=os.environ.get('OHOS_NATIVE_SDK_HOME'),
                             help='OpenHarmony native SDK root (llvm/ and sysroot/) for Cargokit')
        command.add_argument('--ohpm', required=True)
        command.add_argument('--hvigor', required=True)
        command.add_argument('--java-home', required=True)
        command.add_argument('--rustup', default=shutil.which('rustup'))
        command.add_argument('--rust-toolchain', default=RUST_TOOLCHAIN)
        command.add_argument('--abi', default='ohos-arm64', metavar='ABI')
        mode = command.add_mutually_exclusive_group()
        mode.add_argument('--debug', action='store_true')
        mode.add_argument('--release', action='store_true')
        if name == 'build':
            command.add_argument('--prepare-only', action='store_true')
            command.add_argument('--offline', action='store_true',
                                 help='pub get --offline: a missing cache is a failure')
        else:
            command.add_argument('--source', default=str(APP / 'ohos'))
            command.add_argument('--prepared', required=True)
            command.add_argument('--work', required=True)
            command.add_argument('--hms-stubs', action='store_true')
            command.add_argument('--werror', action='store_true')
    args = parser.parse_args()
    tools = preflight(args)
    (prepare if args.command == 'build' else check)(args, tools)


if __name__ == '__main__':
    try:
        main()
    except (OSError, ValueError, subprocess.CalledProcessError) as error:
        print('ohos-toolchain: ' + str(error), file=sys.stderr)
        sys.exit(2)
