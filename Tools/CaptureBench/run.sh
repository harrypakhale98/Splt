#!/bin/sh
# Builds the capture bench from the app's own Shared/Inbox sources and runs it on this Mac.
# Usage: Tools/CaptureBench/run.sh all
set -e
cd "$(dirname "$0")/../.."
out="${TMPDIR:-/tmp}/splt-capture-bench"
mkdir -p "$out"
xcrun swiftc -swift-version 6 -O -parse-as-library -module-name SpltCore -emit-module \
  -emit-module-path "$out/SpltCore.swiftmodule" -emit-library -static -o "$out/libSpltCore.a" \
  $(find Packages/SpltKit/Sources/SpltCore -name '*.swift')
xcrun swiftc -swift-version 6 -O -module-name CaptureBench -I "$out" -L "$out" -lSpltCore -o "$out/capture-bench" \
  $(find Shared/Inbox -name '*.swift' ! -name 'ToSplitSnapshot.swift') \
  Tools/CaptureBench/main.swift
CAPTURE_BENCH_OUT="$out" exec "$out/capture-bench" "$@"
