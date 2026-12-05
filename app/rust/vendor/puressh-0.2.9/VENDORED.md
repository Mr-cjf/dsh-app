# Vendored `puressh` 0.2.9

This directory is a **vendored, locally patched copy** of the `puressh` crate
version `0.2.9`. It is not a fork published anywhere; it exists only so the
DSH app's Rust transport can carry the protocol fixes described in
[`PATCHES.md`](PATCHES.md) without waiting for an upstream release.

Local patches are **uncommitted, unbuilt and untested** in this workspace —
see [Status](#status). Nothing here has been verified by a compiler or test
run.

## Upstream identity

| Field | Value |
| --- | --- |
| Crate | `puressh` |
| Version | `0.2.9` |
| Upstream repository | <https://github.com/KarpelesLab/puressh> |
| Upstream commit (`git sha1` in `.cargo_vcs_info.json`) | `93cb44b6dd871f332f83a5149ad5e3545efee4b1` |
| Licence | MIT — see [`LICENSE`](LICENSE) |
| Copyright holder | Karpelès Lab Inc. (year 2026, per `LICENSE`) |
| Edition / MSRV | edition 2024, `rust-version = "1.95"` |
| Archive SHA-256 | `f01cf7f3c71453d6a4621225bea4633860aa7d94a23e420c4487e6b098e90eb5` |

The SHA-256 above is the digest of the published archive
`puressh-0.2.9.crate`, measured locally with `Get-FileHash -Algorithm SHA256`
on

```
C:\Users\14023\.cargo\registry\cache\index.crates.io-1949cf8c6b5b557f\puressh-0.2.9.crate
```

and it matches the `checksum` recorded for `puressh 0.2.9` in the app's
`app/rust/Cargo.lock`. The `git sha1` is quoted from the crate's own
`.cargo_vcs_info.json` (which is part of the published archive), not from a
local `git` checkout — no git metadata is vendored here.

## What was imported

The directory tree was copied from the local Cargo registry unpack
directory

```
C:\Users\14023\.cargo\registry\src\index.crates.io-1949cf8c6b5b557f\puressh-0.2.9
```

(which Cargo produced by unpacking the checksum-verified `.crate` above) into
this folder with `robocopy /E`, excluding `target/` and `.git/`. No other
transformation was applied to the imported files.

- **289 imported upstream files** (identical count to the registry unpack).
- 53 directories.
- **2 locally added files**: `VENDORED.md` (this file) and `PATCHES.md`. The
  directory therefore holds 291 files in total; the 289 upstream files are
  otherwise unrenamed and only the five files listed in `PATCHES.md` have
  modified contents.
- Preserved from the archive: `Cargo.toml`, `Cargo.toml.orig`, `Cargo.lock`,
  `LICENSE`, `README.md`, `CHANGELOG.md`, `docs/`, `examples/`, `include/`,
  `packaging/`, `scripts/`, `tests/`, `.github/`, `.cargo_vcs_info.json`,
  `.cargo-ok`, `.gitattributes`, `.gitignore`.
- Excluded: `target/` (build artefacts) and `.git/` (VCS metadata). No
  credentials, environment files or machine-local configuration were present
  in the source directory and none were added.

`Cargo.toml` and `Cargo.toml.orig` are kept exactly as published so the patch
set can be re-applied to a pristine copy and so the upstream manifest remains
auditable.

## Status

- **Not built, not tested, not formatted in this workspace.** The integration
  task that produced these patches was explicitly forbidden from running
  `cargo build`, `cargo test`, `cargo metadata`, `cargo fmt`, or any code
  generation, to avoid contending with a concurrently running verifier on the
  same `target` directory. Every statement in `PATCHES.md` about behaviour is
  a source-level argument, not an observed test result.
- No production wiring is included here. `app/rust/Cargo.toml`,
  `app/rust/Cargo.lock` and `app/rust/src/**` are **not** modified by this
  vendor drop; pointing the app at this directory (a `path` dependency or a
  `[patch.crates-io]` entry) is a separate, later change that also has to
  regenerate `Cargo.lock`.
- The crate's own test modules are gated per feature. The app depends on
  `puressh` with `default-features = false, features = ["client", "compress",
  "multichannel"]`, so the `server`-gated test modules in `src/driver/*.rs`
  do not compile in this configuration; patches that touch shared KEX code
  were validated by reading both driver call sites, not by compiling the
  server side.

## Feature set used by the app

```toml
puressh = { version = "=0.2.9", default-features = false, features = ["client", "compress", "multichannel"] }
```

Relevant mappings: `client = ["std"]`, `compress = ["dep:compcol"]`,
`std = ["purecrypto/std", "alloc"]`.

## Licence compliance

`LICENSE` (MIT, Copyright (c) 2026 Karpelès Lab Inc.) is kept verbatim at the
crate root and must ship with any binary that links this crate. Modified files
retain their upstream contents apart from the hunks listed in
`PATCHES.md`; upstream authorship is unchanged and the patches are documented
rather than hidden.
