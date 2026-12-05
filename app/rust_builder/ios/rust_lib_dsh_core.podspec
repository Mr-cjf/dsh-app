#
# Cargokit podspec for the dsh_core Rust crate (Flutter package rust_lib_dsh_core).
#
# NOTE (Windows): written on a Windows host without Xcode/CocoaPods. It has NOT
# been built, linted or validated here; verify with `pod lib lint` and a real
# Xcode build on macOS before relying on it.
#
# Naming caveat: the crate and the produced static library are `dsh_core`
# (libdsh_core.a), while the Flutter/Dart package and this pod are
# `rust_lib_dsh_core`. The flutter_rust_bridge default loader looks for
# `dsh_core.framework/dsh_core` on iOS, which does not exist with Cargokit's
# static linking, so the Dart side must pass an explicit `externalLibrary`
# (for example `ExternalLibrary.process(iKnowHowToUseIt: true)` once the archive
# is force-loaded). Do not change Dart code from this file.
#
# The Rust library is built by ../cargokit/build_pod.sh, which exists in this
# package; the first argument below is the path from ios/ to Cargo.toml.
#
Pod::Spec.new do |s|
  s.name             = 'rust_lib_dsh_core'
  s.version          = '0.0.1'
  s.summary          = 'Cargokit build wrapper for the dsh_core Rust crate.'
  s.description      = <<-DESC
Builds the dsh_core crate from app/rust through Cargokit and links the resulting
static library into the iOS app.
                       DESC
  s.homepage         = 'https://github.com/ccch1mneyyy/dsh-go'
  s.license          = { :type => 'AGPL-3.0-or-later' }
  s.author           = { 'dsh-go' => 'noreply@example.com' }

  # Classes/ holds a placeholder C file: CocoaPods needs at least one source
  # file to create the pod target. The actual code is the Rust library built by
  # the script phase below.
  s.source           = { :path => '.' }
  s.source_files     = 'Classes/**/*'
  s.dependency 'Flutter'
  s.platform         = :ios, '15.0'

  # Flutter.framework does not contain an i386 slice.
  # -force_load keeps the Rust symbols in the final image (the static archive is
  # not referenced by any Objective-C code). The archive is written to
  # ${BUILT_PRODUCTS_DIR} by cargokit/build_pod.sh, and the path is quoted so
  # checkouts with spaces in them still link.
  s.pod_target_xcconfig = {
    'DEFINES_MODULE' => 'YES',
    'EXCLUDED_ARCHS[sdk=iphonesimulator*]' => 'i386',
    'OTHER_LDFLAGS' => '$(inherited) -force_load "$(BUILT_PRODUCTS_DIR)/libdsh_core.a"',
  }
  s.swift_version = '5.0'

  s.script_phase = {
    :name => 'Build Rust library',
    # $1: path from this pod root (app/rust_builder/ios) to app/rust.
    # $2: crate name; Cargokit writes libdsh_core.a into ${BUILT_PRODUCTS_DIR}.
    # build_pod.sh and run_build_tool.sh are bash scripts (arrays, [[ ]]), so run
    # them with bash instead of the /bin/sh that Xcode would otherwise pick.
    # Exported here only: pins the toolchain and requires Cargo.lock for this
    # script phase (the vendored builder.dart validates both variables).
    :script => 'export CARGOKIT_RUST_TOOLCHAIN=1.95.0; export CARGOKIT_CARGO_LOCKED=1; bash "$PODS_TARGET_SRCROOT/../cargokit/build_pod.sh" ../../rust dsh_core',
    :execution_position => :before_compile,
    :input_files => ['${BUILT_PRODUCTS_DIR}/cargokit_phony'],
    # Tells Xcode which file the script creates; used by -force_load above.
    :output_files => ["${BUILT_PRODUCTS_DIR}/libdsh_core.a"],
  }
end
