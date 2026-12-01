"""Test bridge staging with disposable fixtures; no installed node_modules needed.

The bridge's committed lock declares no dependencies, so staging copies the
package tree as-is. Installed dependency files are not part of it.
"""
import importlib.util
import json
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import unittest

sys.dont_write_bytecode = True
ROOT = Path(__file__).resolve().parents[2]


def load(name, path):
    spec = importlib.util.spec_from_file_location(name, path)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


dependencies = load('bridge_dependencies', ROOT / 'runtime/lib/bridge_dependencies.py')


class BridgeDependencyTests(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory(prefix='bridge-dependency-test-')
        self.addCleanup(temporary.cleanup)
        self.root = Path(temporary.name)

    def test_staged_bridge_is_the_package_tree_without_node_modules(self):
        staged = self.root / 'bridge'
        subprocess.run([sys.executable, '-I', str(ROOT / 'runtime/lib/bridge_dependencies.py'),
                        '--out', str(staged)], check=True)
        expected = {path.relative_to(dependencies.BRIDGE).as_posix()
                    for path in dependencies.BRIDGE.rglob('*')
                    if path.is_file() and 'node_modules' not in path.relative_to(dependencies.BRIDGE).parts}
        self.assertEqual({path.relative_to(staged).as_posix()
                          for path in staged.rglob('*') if path.is_file()}, expected)
        self.assertFalse((staged / 'node_modules').exists())
        for name in sorted(expected):
            self.assertEqual((staged / name).read_bytes(), (dependencies.BRIDGE / name).read_bytes(), name)

    def test_lock_declaring_installed_packages_is_rejected(self):
        fake = self.root / 'bridge'
        shutil.copytree(dependencies.BRIDGE, fake, symlinks=True,
                        ignore=shutil.ignore_patterns('node_modules'))
        lock = json.loads((fake / 'package-lock.json').read_text())
        lock['packages']['node_modules/fixture'] = {'version': '1.0.0'}
        (fake / 'package-lock.json').write_text(json.dumps(lock))
        with self.assertRaisesRegex(ValueError, 'declares installed packages'):
            dependencies.check_lock(fake)

    def test_android_recipe_identity_ignores_installed_dependency_files(self):
        recipe = load('bridge_android_recipe', ROOT / 'runtime/lib/android_recipe.py')
        runtime = self.root / 'runtime'
        for name in ['build-runtime.sh', 'locks/android-recipe-compat.json']:
            target = runtime / name
            target.parent.mkdir(parents=True, exist_ok=True)
            shutil.copyfile(ROOT / 'runtime' / name, target)
        for name in ['lib', 'patches', 'bridge', 'boot', 'direct', 'session-deletion']:
            shutil.copytree(ROOT / 'runtime' / name, runtime / name, symlinks=True,
                            ignore=shutil.ignore_patterns('node_modules', '__pycache__'))
        before = recipe.recipe_inputs(runtime, '0.2.2-rc.1')
        bridge = runtime / 'bridge/dsh-go-bridge'
        installed = bridge / 'node_modules/fixture'
        installed.mkdir(parents=True)
        (installed / 'package.json').write_text('{"name":"fixture"}\n')
        self.assertEqual(recipe.recipe_inputs(runtime, '0.2.2-rc.1'), before)
        with (bridge / 'package-lock.json').open('a') as lock:
            lock.write('\n')
        self.assertNotEqual(recipe.recipe_inputs(runtime, '0.2.2-rc.1'), before)


if __name__ == '__main__':
    unittest.main(verbosity=2)
