# ---------------------------------------------------------------------------
# Cargokit/CMake wrapper for the dsh_core Rust crate (HAR: rust_lib_dsh_core).
#
# NOTE (Windows): authored on a Windows host without an OpenHarmony SDK,
# hvigor or ohpm. It has NOT been configured, compiled or validated here;
# verify with DevEco Studio / hvigor on a machine where OHOS_SDK_HOME points at
# the HarmonyOS SDK.
#
# Naming caveat: the crate and the produced shared library are dsh_core /
# libdsh_core.so, while the Flutter package and this HAR are rust_lib_dsh_core.
# If the Dart side cannot use the default loader it must pass an explicit
# externalLibrary pointing at libdsh_core.so. Do not change Dart code here.
#
# Paths (this file lives in rust_builder/ohos/src/main/cpp):
#   ../../../../cargokit/cmake/cargokit.cmake -> rust_builder/cargokit/cmake
#   ../../../../../rust                       -> app/rust (Cargo.toml)
#   ../../../libs/${OHOS_ARCH}                -> rust_builder/ohos/libs/<abi>
# ---------------------------------------------------------------------------

cmake_minimum_required(VERSION 3.10)

# Project name == crate name: Cargokit writes lib${PROJECT_NAME}.so, and
# flutter_rust_bridge's default loader expects libdsh_core.so (stem "dsh_core").
set(PROJECT_NAME "dsh_core")

project(${PROJECT_NAME} LANGUAGES CXX)

# ABI gate (unconditional): runs before TARGET_LIB_DIR, file(MAKE_DIRECTORY),
# include(cargokit.cmake) and apply_cargokit, so an unsupported architecture
# fails without leaving directories behind and cannot be skipped by an
# upstream-defined FLUTTER_TARGET_PLATFORM. Only the official arm64-v8a
# (ohos-arm64) has a validated OHOS engine, linker and sysroot; nothing else is
# mapped to a target and no Android .so is reused.
if (NOT OHOS_ARCH STREQUAL "arm64-v8a")
    message(FATAL_ERROR
        "Unsupported OHOS_ARCH '${OHOS_ARCH}': this HAR only builds arm64-v8a "
        "(ohos-arm64). Other ABI declarations, including x86_64, have no "
        "validated OHOS engine/linker/sysroot and are never mapped to one.")
endif ()

if (NOT DEFINED FLUTTER_TARGET_PLATFORM)
    set(FLUTTER_TARGET_PLATFORM "ohos-arm64")
    message(STATUS "Detected OpenHarmony platform: ${FLUTTER_TARGET_PLATFORM}")
elseif (NOT FLUTTER_TARGET_PLATFORM STREQUAL "ohos-arm64")
    message(FATAL_ERROR
        "FLUTTER_TARGET_PLATFORM '${FLUTTER_TARGET_PLATFORM}' does not match "
        "OHOS_ARCH '${OHOS_ARCH}': this HAR only builds ohos-arm64.")
endif ()

set(TARGET_LIB_DIR ${CMAKE_CURRENT_SOURCE_DIR}/../../../libs/${OHOS_ARCH})

# The destination is a fresh checkout path that hvigor does not create; Cargokit
# copies libdsh_core.so there (cmake -E copy needs the parent directory).
file(MAKE_DIRECTORY "${TARGET_LIB_DIR}")

include("../../../../cargokit/cmake/cargokit.cmake")
# apply_cargokit(<target> <manifest dir> <lib name> <any symbol>)
apply_cargokit(${PROJECT_NAME} ../../../../../rust dsh_core "")
