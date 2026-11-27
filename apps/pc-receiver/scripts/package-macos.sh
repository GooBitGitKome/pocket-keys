#!/bin/bash
# Package a previously built Apple Silicon app for local evaluation.
set -euo pipefail

script_dir="$(cd "$(dirname "$0")" && pwd)"
receiver_dir="$(cd "$script_dir/.." && pwd)"
app="$receiver_dir/src-tauri/target/aarch64-apple-darwin/release/bundle/macos/PocketKeys Receiver.app"
output_dir="$receiver_dir/src-tauri/target/aarch64-apple-darwin/release/bundle/pkg"

if [[ "$(uname -s)" != Darwin ]]; then
  echo "This package must be built on macOS." >&2
  exit 1
fi
if [[ ! -d "$app" ]]; then
  echo "Apple Silicon app bundle not found. Build the aarch64-apple-darwin app first." >&2
  exit 1
fi
executable=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleExecutable' "$app/Contents/Info.plist")
version=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$app/Contents/Info.plist")
if ! lipo -verify_arch arm64 "$app/Contents/MacOS/$executable"; then
  echo "App executable does not contain arm64." >&2
  exit 1
fi
mkdir -p "$output_dir"
output="$output_dir/PocketKeys-Receiver_${version}_macos-arm64-unsigned.pkg"
pkgbuild --component "$app" --install-location /Applications "$output"
echo "Unsigned evaluation package: $output"
echo "Do not distribute as a signed or notarized release."
