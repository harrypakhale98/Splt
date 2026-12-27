#!/bin/sh
# Builds the receipt bench from the app's own scanner sources and runs it on this Mac.
# Usage: Tools/ReceiptBench/run.sh score Tools/ReceiptBench/Samples
set -e
cd "$(dirname "$0")/../.."
out="${TMPDIR:-/tmp}/splt-receipt-bench"
mkdir -p "$out"
xcrun swiftc -swift-version 6 -O -parse-as-library -module-name SpltCore -emit-module \
  -emit-module-path "$out/SpltCore.swiftmodule" -emit-library -static -o "$out/libSpltCore.a" \
  $(find Packages/SpltKit/Sources/SpltCore -name '*.swift')
xcrun swiftc -swift-version 6 -O -module-name ReceiptBench -I "$out" -L "$out" -lSpltCore -o "$out/receipt-bench" \
  Splt/Intelligence/Receipts/ReceiptScanner.swift \
  Shared/Inbox/UprightImage.swift \
  Splt/Intelligence/Receipts/ParsedReceipt.swift \
  Splt/Intelligence/Receipts/ReceiptRows.swift \
  Splt/Intelligence/Receipts/ReceiptRowParser.swift \
  Splt/Intelligence/Receipts/ReceiptNameRepairer.swift \
  Splt/Intelligence/Support/CurrencyDetector.swift \
  Shared/Inbox/CurrencySign.swift \
  Splt/Intelligence/Support/MinorUnitParser.swift \
  Splt/Intelligence/Support/TextMatching.swift \
  Splt/Intelligence/Support/OnDeviceModel.swift \
  Tools/ReceiptBench/main.swift
exec "$out/receipt-bench" "$@"
