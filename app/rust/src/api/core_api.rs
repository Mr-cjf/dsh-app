//! The first, deliberately trivial surface of the Rust core.
//!
//! This exists only to prove the Dart -> Rust -> Dart path end to end (the
//! generated bindings, the Cargokit build and the plugin loading). Both calls
//! are synchronous, deterministic and free of side effects, so the smoke test
//! in the integration wave can assert exact values.

/// The version of the `dsh_core` crate, taken from `Cargo.toml` at build time.
#[flutter_rust_bridge::frb(sync)]
pub fn core_version() -> String {
    env!("CARGO_PKG_VERSION").to_owned()
}

/// Returns `text` unchanged; the cheapest round trip through the FFI boundary.
#[flutter_rust_bridge::frb(sync)]
pub fn echo(text: String) -> String {
    text
}

#[flutter_rust_bridge::frb(init)]
pub fn init_app() {
    flutter_rust_bridge::setup_default_user_utils();
}