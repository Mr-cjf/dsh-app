#!/usr/bin/env python3
"""Offline, unsigned DSH App OHOS preparation and strict ArkTS compilation.

All tools are explicit. Preparation restores the original Dart resolution on every
exit; a successful run retains a unique private dependency tree for the checker.
No standard Flutter SDK, signing material, runtime or device is involved.
"""
import argparse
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
FLUTTER_VERSION = '3.47.9-ohos-1.0.0'
SDK_API = 26


def run(argv, cwd=None, capture=False, env=None):
    return subprocess.run([str(value) for value in argv], cwd=cwd, check=True,
                          env=env, text=True, encoding='utf-8', errors='replace',
                          stdout=subprocess.PIPE if capture else None,
                          stderr=subprocess.STDOUT if capture else None)


def helper(name, *args, capture=False):
    return run([sys.executable, '-I', '-B', HERE / name, *args], capture=capture)


def digest(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def executable(value, label):
    if not value:
        raise ValueError('必须显式指定 ' + label)
    path = Path(value).expanduser().resolve(strict=True)
    if not path.is_file():
        raise ValueError('工具不是文件: ' + str(path))
    return path


def preflight(args):
    # This entire function is read-only, including version probes.
    flutter = executable(args.flutter, '--flutter / FLUTTER_OHOS')
    root = flutter.parent.parent
    private = Path(args.private_flutter_sdk).expanduser().resolve(strict=True)
    if root != private:
        raise ValueError('--private-flutter-sdk 必须是显式 Flutter 可执行文件所属 SDK')
    if not (root / 'packages/flutter_tools/lib/src/commands/build_hap.dart').is_file():
        raise ValueError('指定 SDK 不是 Flutter OHOS；不允许修改标准 Flutter')
    version_file = root / 'version'
    if not version_file.is_file() or version_file.read_text().strip() != FLUTTER_VERSION:
        raise ValueError('仅支持固定 Flutter OHOS ' + FLUTTER_VERSION)
    sdk = Path(args.sdk).expanduser().resolve(strict=True)
    for part in ('ets', 'js', 'native', 'toolchains'):
        if not (sdk / part / 'oh-uni-package.json').is_file():
            raise ValueError('SDK 组件缺失: ' + part)
    if json.loads((sdk / 'ets/oh-uni-package.json').read_bytes())['apiVersion'] != SDK_API:
        raise ValueError('需要 SDK API 26')
    ohpm = executable(args.ohpm, '--ohpm')
    hvigor = executable(args.hvigor, '--hvigor')
    java = executable(str(Path(args.java_home) / 'bin' / ('java.exe' if os.name == 'nt' else 'java')),
                      '--java-home')
    version = run([java, '-version'], capture=True).stdout
    found = re.search(r'version "(\d+)', version)
    if not found or int(found[1]) < 17:
        raise ValueError('JDK 必须为 17 或更新版本')
    for tool in (ohpm, hvigor):
        run([tool, '--version'], capture=True)
    if not shutil.which('git'):
        raise ValueError('缺少 git（本地补丁应用所需，不访问网络）')
    mode = 'debug' if args.debug else 'release'
    engine = root / 'bin/cache/artifacts/engine' / ('ohos-arm64' if args.debug else 'ohos-arm64-release')
    for name in (f'flutter_embedding_{mode}.har', f'arm64_v8a_{mode}.har'):
        if not (engine / name).is_file():
            raise ValueError('缺少已缓存的 OHOS artifact: ' + str(engine / name))
    if args.command == 'check':
        executable(str(sdk / 'toolchains' / ('ark_disasm.exe' if os.name == 'nt' else 'ark_disasm')),
                   'SDK ark_disasm')
    env = dict(os.environ, JAVA_HOME=str(Path(args.java_home).resolve()),
               OHOS_SDK_HOME=str(sdk), OHOS_BASE_SDK_HOME=str(sdk.parent),
               PATH=str(java.parent) + os.pathsep + os.environ.get('PATH', ''),
               PUB_ENVIRONMENT='dsh-ohos-offline')
    return flutter, root, sdk, ohpm, hvigor, engine, env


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


def sdk_embedding(engine, root, destination, debug):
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
    flutter, root, sdk, ohpm, hvigor, engine, env = tools
    project = APP / 'ohos'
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
                # --offline makes missing cached dependencies an explicit failure.
                run([flutter, 'pub', 'get', '--offline'], cwd=APP, env=env)
                config = APP / '.dart_tool/package_config.json'
                helper('vendor_platform_switches.py', '--package-config', config,
                       '--output', output / 'platforms', '--overrides', overrides)
                helper('prepare-forks.py', '--package-config', config,
                       '--output', output / 'forks', '--overrides', overrides)
                run([flutter, 'pub', 'get', '--offline'], cwd=APP, env=env)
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
                embedding = sdk_embedding(engine, root, output, args.debug)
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
                             '--target-platform', 'ohos-arm64', '--no-tree-shake-icons',
                             '--no-pub', '--dart-define=ENABLE_FLEX_OVERFLOW=false'], cwd=APP, env=env)
                        helper('prepare-forks.py', '--verify-package-config', config,
                               '--output', output / 'forks', '--after-build')
                        helper('prepare-forks.py', '--verify-installed', project,
                               '--resolved-config', config)
                    finally:
                        shutil.copy2(kept, original)
                        kept.unlink()
                (output / 'prepared.json').write_text(json.dumps({
                    'flutterVersion': FLUTTER_VERSION, 'project': str(project),
                    'mode': 'debug' if args.debug else 'release',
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
    shutil.copytree(source, target, symlinks=False,
                    ignore=shutil.ignore_patterns('build', '.hvigor', '.cxx', '.vendor', 'local.properties'))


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
    flutter, root, sdk, ohpm, hvigor, engine, env = tools
    source = Path(args.source).resolve(strict=True)
    registry = require_registry(source)
    prepared = Path(args.prepared).resolve(strict=True)
    identity = json.loads((prepared / 'prepared.json').read_bytes())
    mode = 'debug' if args.debug else 'release'
    if identity['project'] != str(source) or identity['mode'] != mode:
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
    for plugin in plugins:
        destination = run_root / 'plugins' / plugin['name']
        shutil.copytree(Path(plugin['path']), destination, symlinks=False,
                        ignore=shutil.ignore_patterns('build', '.hvigor', '.cxx'))
        native = destination / 'ohos'
        modules = native / 'oh_modules'
        if not modules.exists():
            shutil.copytree(project / 'entry/oh_modules', modules, symlinks=False)
        nodes.append((plugin['name'], native))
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
    sdk_home = sdk
    if args.hms_stubs:
        sdk_root = Path(helper('hms-stubs/prepare-sdk.py', sdk, run_root,
                               HERE / 'hms-stubs', capture=True).stdout.strip())
        sdk_home = sdk_root / '26.0.0'
        print('UNCOMPILED_HMS：非官方 CoreSpeechKit 声明，仅检查调用方；不证明真机能力')
    (project / 'local.properties').write_text('sdk.dir=' + sdk_root.as_posix() + '\n', encoding='utf-8')
    hvigor_home = run_root / 'home'
    hvigor_home.mkdir()
    env = dict(env, OHOS_BASE_SDK_HOME=str(sdk_root),
               OHOS_SDK_HOME=str(sdk_home),
               HVIGOR_USER_HOME=str(hvigor_home))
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
        command.add_argument('--sdk', required=True)
        command.add_argument('--ohpm', required=True)
        command.add_argument('--hvigor', required=True)
        command.add_argument('--java-home', required=True)
        mode = command.add_mutually_exclusive_group()
        mode.add_argument('--debug', action='store_true')
        mode.add_argument('--release', action='store_true')
        if name == 'build':
            command.add_argument('--prepare-only', action='store_true')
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
