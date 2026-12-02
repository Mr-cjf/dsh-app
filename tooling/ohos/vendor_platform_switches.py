#!/usr/bin/env python3
"""Copy only resolved packages needing OHOS exhaustive-switch branches."""
import argparse
import importlib.util
import json
from pathlib import Path
import re
import shutil

spec = importlib.util.spec_from_file_location('forks', Path(__file__).with_name('prepare-forks.py'))
forks = importlib.util.module_from_spec(spec)
spec.loader.exec_module(forks)
PACKAGES = ('cupertino_ui', 'gpt_markdown', 'material_ui', 'xterm')
PATTERNS = (
    (re.compile(r'^(\s*)case TargetPlatform\.android:', re.M),
     r'\1case TargetPlatform.ohos:\n\1case TargetPlatform.android:'),
    (re.compile(r'(?<![=!]= )TargetPlatform\.android(\s*(?:\|\||=>))'),
     r'TargetPlatform.ohos || TargetPlatform.android\1'),
)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--package-config', required=True, type=Path)
    parser.add_argument('--output', required=True, type=Path)
    parser.add_argument('--overrides', required=True, type=Path)
    args = parser.parse_args()
    original = args.overrides.read_text(encoding='utf-8')
    roots = forks.package_roots(args.package_config)
    additions = []
    for name in PACKAGES:
        if name not in roots:
            continue
        changes = {}
        for path in (roots[name] / 'lib').rglob('*.dart'):
            before = path.read_text(encoding='utf-8')
            if 'TargetPlatform.ohos' in before:
                continue
            after = before
            for pattern, replacement in PATTERNS:
                after = pattern.sub(replacement, after)
            if before != after:
                changes[path.relative_to(roots[name])] = after
        if not changes:
            continue
        if re.search(r'^  ' + re.escape(name) + r'\s*:', original, re.M):
            raise ValueError('platform override already exists: ' + name)
        target = args.output / name
        # Keep the complete package, including upstream licenses and notices.
        shutil.copytree(roots[name], target)
        for relative, text in changes.items():
            (target / relative).write_text(text, encoding='utf-8')
        additions.append(f'  {name}:\n    path: {json.dumps(target.resolve().as_posix())}\n')
    if args.overrides.read_text(encoding='utf-8') != original:
        raise ValueError('overrides changed while preparing')
    args.overrides.write_text(original.rstrip('\n') + '\n' + ''.join(additions), encoding='utf-8')


if __name__ == '__main__':
    main()
