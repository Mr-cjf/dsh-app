# Contributing

[简体中文](CONTRIBUTING.md) · [Home](README.en.md)

## External pull requests are not accepted

This repository currently does **not accept any external pull request** (code, documentation, configuration or templates).

- Entry checks close external PRs automatically; see `.github/workflows/pr-gate.yml`.
- To suggest a feature, an improvement or a bug: open an issue in this repository and describe your use case and the behavior you expect.
- Internal PRs from the maintainers (and their agents) are not affected.

This is a temporary restriction; this page will be updated when external PRs are accepted again.

## How to help

Issues are welcome: report problems, improve documentation and translations, add tests, or build plugins. For larger changes that affect protocols, data formats or permission behavior, explain the problem and the plan first.

## Reporting a problem

Use the repository's bug or feature request template. Include the app version, Android version, host connection type and minimal repeatable steps. Add a screenshot or short recording for interface issues, after reviewing and redacting private information.

For credential exposure, unauthorized access or actions, and other security issues, follow [SECURITY.en.md](SECURITY.en.md) for private reporting.

## Set up development

Follow [README.en.md](README.en.md) to prepare the toolchain and runtime. Ordinary app development does not require the maintainer's signing key, beta-channel token or production deployment credentials.

- Flutter/Dart: use the repository's Flutter version and the app's Dart SDK requirement.
- Android: use JDK 17 and match the runtime ABI to the APK flavor.
- Plugin SDK: use Node.js 22.19 or later. The SDK is used from `sdk/plugin-kit/` and is not published to npm.

## Keep changes focused

Use one PR for one independently reviewable problem. Explain the old behavior, its trigger and the resulting behavior. Keep unrelated renames, formatting and directory moves out of the change.

- Maintain interface text in the existing Chinese and English structure. Prefer existing components and icons.
- Add tests that cover behavior changes. For text or layout-only changes, provide relevant checks or screenshots.
- When changing a client, bridge or plugin protocol, check compatibility and the callers on the other side.
- Edit generator inputs, then regenerate their outputs.
- For new or adapted third-party content, record the project, version or commit, source files and license. Keep required attribution, license text and modification notices. Check compatibility with the destination directory's license. Moving a file does not change its license.

## Common checks

Run these commands from the repository root. Select checks relevant to your change and record the commands and actual results in the PR. If a device, asset or dependency is unavailable, say what was not run and why.

[CI](.github/workflows/ci.yml) runs these checks on PRs and `main`: a PR runs the general checks plus what it touches, a push to `main` runs everything, and `CI OK` is the result to read. CI has no devices or real accounts, so verify those separately.

On a PR the Flutter tests run as bundles, one per directory (`app/tool/bundle_tests.py`): a directory's test files are compiled once and share a process, and the shared state is reset before each file. CI runs a file that fails in its bundle once more by itself, and that result is the one that counts; a file that passes alone and fails in its bundle is named in a CI warning, and belongs in `app/test/bundle_solo.txt`. `main` still runs every file by itself.

**Flutter app:**

```bash
(cd app && flutter pub get && flutter analyze && flutter test)
```

**UI work on a phone (hot reload):** `tooling/dev-run.sh` installs the debug build over the release build already on the phone, then attaches Flutter, so pressing `r` applies a change within seconds. It uses `adb install -r` and `flutter attach` instead of `flutter run`, because a failed `flutter run` install uninstalls the app first, which erases the phone's data. Animations stutter in debug mode, so use it for layout, sizes and colours, and judge smoothness on a release build. It needs `app/android/key.properties` with the same key as the build on the phone.

**Dart communication packages:**

```bash
(cd packages/dsh_client && dart pub get && dart analyze && dart test)
(cd packages/dsh_remote && dart pub get && dart analyze && dart test)
```

**Plugin SDK:**

```bash
(cd sdk/plugin-kit && npm install && npm test)
```

The SDK type check requires its TypeScript development dependency. That test is skipped when TypeScript is not installed. Review the output and distinguish a skip from a pass. See [SDK maintenance](sdk/plugin-kit/README.en.md) for generator and synchronization steps.

**Interface text:** edit the Chinese and English ARB files in `app/lib/l10n/parts/`, then generate and check:

```bash
python3 app/tool/l10n_merge.py
python3 app/tool/l10n_merge.py --check
```

**User guide:** edit `docs/guide/`, then synchronize the app's bundled guide skill:

```bash
python3 app/tool/guide_sync.py
python3 app/tool/guide_sync.py --check
```

**Plugin authoring skill:** edit `sdk/plugin-kit/skill/` or the relevant SDK inputs, then synchronize:

```bash
node sdk/plugin-kit/scripts/sync-skill.mjs
node sdk/plugin-kit/scripts/sync-skill.mjs --check
```

For APK validation, use the build entry point in the README. For changes to Android processes, PRoot, direct startup, phone control or update installation, record the ABI, Android version, startup mode and device used. Desktop test results do not establish device behavior.

Online checks, deployments and publishing scripts under `services/` and `infra/` are not part of routine contribution checks. When changing a companion service, confirm that tests target your own local environment; do not run examples with production credentials.

## Open a PR

Complete the default PR template in Chinese or English:

1. What the problem is, why it needs a change, and the resulting behavior.
2. Related issues, the main modules affected and compatibility impact.
3. The checks actually run, their results and what was not verified.
4. Before/after screenshots or recordings for UI changes, with test data and private content redacted.
5. The source, license and required notices for any new content.

Review the diff before submitting and remove keys, personal configuration, real conversations, device serial numbers, build caches and private operations material. Diagnostic bundles and logs need a manual review too; do not treat automatic redaction as a guarantee.

Keep comments focused on the problem, evidence and implementation, and respect different environments. AI-assisted changes still need the submitter to understand, verify and maintain them.
