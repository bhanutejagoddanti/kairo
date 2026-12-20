#!/usr/bin/env bash
# Builds the release artifacts and prints their sizes.
#   dist/kairo-arm64-v8a.apk     (modern phones – smallest, recommended sideload)
#   dist/kairo-armeabi-v7a.apk   (older 32-bit phones)
#   dist/kairo-x86_64.apk        (emulators)
#   dist/kairo-universal.apk     (all ABIs in one file)
#   dist/kairo.aab               (Play Store upload – Play serves per-device splits)
set -euo pipefail
cd "$(dirname "$0")/.."
source env.sh
[ -f android/key.properties ] || ./scripts/make_keystore.sh

FLAGS=(--release --obfuscate --split-debug-info=build/symbols --tree-shake-icons)
mkdir -p dist build_logs

flutter build apk "${FLAGS[@]}" --split-per-abi 2>&1 | tee build_logs/apk_split.log | tail -5
for abi in arm64-v8a armeabi-v7a x86_64; do
  cp "build/app/outputs/flutter-apk/app-$abi-release.apk" "dist/kairo-$abi.apk"
done
flutter build apk "${FLAGS[@]}" 2>&1 | tee build_logs/apk_universal.log | tail -3
cp build/app/outputs/flutter-apk/app-release.apk dist/kairo-universal.apk
flutter build appbundle "${FLAGS[@]}" 2>&1 | tee build_logs/aab.log | tail -3
cp build/app/outputs/bundle/release/app-release.aab dist/kairo.aab

echo
echo "Artifact sizes:"
for f in dist/*; do printf "  %-28s %6.2f MB\n" "$(basename "$f")" "$(echo "$(stat -f%z "$f") / 1048576" | bc -l)"; done
