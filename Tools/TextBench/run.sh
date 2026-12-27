#!/bin/sh
# Builds the text bench from the app's own quick add, search and category sources and runs it on this Mac.
# Usage: Tools/TextBench/run.sh qa qam search searchm cat catm fresh freshm [-v]
set -e
cd "$(dirname "$0")/../.."
out="${TMPDIR:-/tmp}/splt-text-bench"
mkdir -p "$out"
xcrun swiftc -swift-version 6 -O -parse-as-library -module-name SpltCore -emit-module \
  -emit-module-path "$out/SpltCore.swiftmodule" -emit-library -static -o "$out/libSpltCore.a" \
  $(find Packages/SpltKit/Sources/SpltCore -name '*.swift')
if ! xcrun swiftc -swift-version 6 -O -parse-as-library -module-name TextBench -I "$out" -L "$out" -lSpltCore \
  -o "$out/text-bench" \
  -enable-upcoming-feature NonisolatedNonsendingByDefault -enable-upcoming-feature InferIsolatedConformances \
  Splt/Intelligence/QuickAdd/*.swift \
  Splt/Intelligence/Support/*.swift \
  Shared/Inbox/CurrencySign.swift \
  Splt/Intelligence/Category/*.swift \
  Splt/Features/Search/NaturalSearchParser.swift \
  Splt/Features/Search/SearchFilter.swift \
  Splt/Features/Search/SearchVocabulary.swift \
  Splt/Features/Search/SearchIntentReader.swift \
  Splt/Data/Values/Person.swift \
  Splt/Data/Models/PersonKind.swift \
  Splt/Features/Expenses/Support/AmountInput.swift \
  Tools/TextBench/main.swift > "$out/build.log" 2>&1; then
  grep -A3 'error:' "$out/build.log"
  exit 1
fi
exec "$out/text-bench" "$@"
