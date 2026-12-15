#!/bin/sh
# Xcode "Build secure core" phase: builds libpocket_keys_secure_ffi.a for the active iOS platform into
# $DERIVED_FILE_DIR, which the app links. Requires Rust with the matching iOS standard library
# (rustup target add aarch64-apple-ios [aarch64-apple-ios-sim x86_64-apple-ios]).
# CARGO / RUSTC may point at a specific toolchain; otherwise cargo is taken from PATH or ~/.cargo/bin.
set -eu

crate_dir=$(cd "$(dirname "$0")" && pwd)
export PATH="$HOME/.cargo/bin:/opt/homebrew/bin:/usr/local/bin:$PATH"
cargo=${CARGO:-cargo}
library=libpocket_keys_secure_ffi.a
target_dir=${PK_CARGO_TARGET_DIR:-${PROJECT_TEMP_DIR:?}/secure-core-ffi}

case "${CONFIGURATION:-Debug}" in
    Release) profile=release; profile_flag=--release ;;
    *) profile=debug; profile_flag= ;;
esac

triples=
case "${PLATFORM_NAME:?}" in
    iphoneos) triples=aarch64-apple-ios ;;
    iphonesimulator)
        for arch in ${ARCHS:?}; do
            case "$arch" in
                arm64) triples="$triples aarch64-apple-ios-sim" ;;
                x86_64) triples="$triples x86_64-apple-ios" ;;
                *) echo "error: unsupported simulator architecture $arch" >&2; exit 1 ;;
            esac
        done ;;
    *) echo "error: unsupported platform $PLATFORM_NAME" >&2; exit 1 ;;
esac

libraries=
for triple in $triples; do
    # Xcode exports the iOS SDKROOT; host build scripts must link against the macOS SDK.
    env -u SDKROOT "$cargo" build --manifest-path "$crate_dir/Cargo.toml" --locked \
        --target "$triple" $profile_flag --target-dir "$target_dir"
    libraries="$libraries $target_dir/$triple/$profile/$library"
done

mkdir -p "${DERIVED_FILE_DIR:?}"
# shellcheck disable=SC2086
lipo -create $libraries -output "$DERIVED_FILE_DIR/$library"
