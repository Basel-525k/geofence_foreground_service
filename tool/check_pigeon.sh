#!/usr/bin/env bash
# Fails if the committed pigeon output differs from what pigeons/messages.dart generates.
#
# Generates into a temporary copy, so it never changes the working tree.
# To fix a failure, regenerate as the header of pigeons/messages.dart says and commit the result.
#
# Usage: tool/check_pigeon.sh
set -euo pipefail

cd "$(dirname "$0")/.."

generated=(
  lib/src/messages.g.dart
  android/src/main/kotlin/com/f2fk/geofence_foreground_service/Messages.g.kt
  ios/geofence_foreground_service/Sources/geofence_foreground_service/Messages.g.swift
)

[ -f .dart_tool/package_config.json ] || flutter pub get >/dev/null

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

mkdir -p "$work/.dart_tool"
cp pubspec.yaml pubspec.lock "$work/"
cp .dart_tool/package_config.json "$work/.dart_tool/"
cp -R pigeons "$work/"
for file in "${generated[@]}"; do mkdir -p "$work/$(dirname "$file")"; done

(cd "$work" && dart run pigeon --input pigeons/messages.dart >/dev/null && dart format lib/src/messages.g.dart >/dev/null)

stale=0
for file in "${generated[@]}"; do
  if ! diff -u "$file" "$work/$file" >/dev/null; then
    echo "check_pigeon: $file is out of date" >&2
    diff -u "$file" "$work/$file" | head -20 >&2 || true
    stale=1
  fi
done

[ "$stale" = 0 ] || { echo "check_pigeon: regenerate with the commands in pigeons/messages.dart" >&2; exit 1; }
echo "check_pigeon: generated code matches pigeons/messages.dart"
