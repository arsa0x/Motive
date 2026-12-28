#!/bin/sh
# Build am_core and am_render for Linux, build the Flutter app, and put both libraries in the
# bundle's lib folder, where lib/core/am_core.dart and am_render.dart look first.
# Needs Rust, Flutter, clang, cmake, ninja, pkg-config, the GTK 3 and ALSA headers
# (Debian/Ubuntu: clang cmake ninja-build pkg-config libgtk-3-dev libasound2-dev).
# Running the app needs ffmpeg and a Vulkan or OpenGL driver.
# Args go to `flutter build linux` (default --release). App assets come from build_android_core.sh.
set -eu
root=$(cd "$(dirname "$0")/.." && pwd)
# Panic messages name source files; keep this computer's user name out of them.
export CARGO_ENCODED_RUSTFLAGS="--remap-path-prefix=$HOME=~"
for crate in core render; do
  (cd "$root/$crate" && cargo build --release --lib)
done
cd "$root/app"
# The runner is not in git: Flutter writes it the first time.
[ -d linux ] || flutter create --platforms=linux --project-name motive --org com.coflyn .
flutter build linux "${@:---release}"
case " $* " in *" --debug "*) mode=debug ;; *" --profile "*) mode=profile ;; *) mode=release ;; esac
case $(uname -m) in aarch64) arch=arm64 ;; *) arch=x64 ;; esac
out="build/linux/$arch/$mode/bundle"
for crate in core render; do
  cp "$root/$crate/target/release/libam_$crate.so" "$out/lib/"
done
echo "$out/motive"
