#!/usr/bin/env python3
"""Stage the bridge package tree for the Android rootfs.

The bridge's committed lock declares no dependencies, so staging copies the
package itself and never a node_modules tree. A lock that grows a dependency
fails here instead of shipping a bridge with missing modules.
"""
import argparse
import json
from pathlib import Path
import shutil


BRIDGE = Path(__file__).resolve().parents[1] / 'bridge/dsh-go-bridge'


def check_lock(bridge=BRIDGE):
    """The bridge lock must stay dependency-free; staging installs nothing."""
    packages = json.loads((bridge / 'package-lock.json').read_text())['packages']
    if set(packages) != {''}:
        raise ValueError('Bridge lock declares installed packages; install them before staging')


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--out', required=True, type=Path)
    args = parser.parse_args()
    check_lock()
    shutil.copytree(BRIDGE, args.out, symlinks=True, ignore=shutil.ignore_patterns('node_modules'))


if __name__ == '__main__':
    main()
