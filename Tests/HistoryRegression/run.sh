#!/bin/sh
set -eu

repo_root=$(CDPATH= cd -- "$(dirname -- "$0")/../.." && pwd)
test_root=$(mktemp -d "${TMPDIR:-/tmp}/search-history-regression.XXXXXX")
trap 'rm -rf "$test_root"' EXIT HUP INT TERM

# Exercise the same modules as the app without depending on SwiftPM's build layout.
core="$repo_root/Packages/SearchCore/Sources"
for module in URLRules HistorySearch; do
  swiftc -parse-as-library -swift-version 6 -strict-concurrency=complete -whole-module-optimization \
    -emit-object -emit-module -module-name "$module" -I "$test_root" \
    -emit-module-path "$test_root/$module.swiftmodule" -o "$test_root/$module.o" "$core/$module/"*.swift
done

swiftc \
  -I "$test_root" "$test_root/URLRules.o" "$test_root/HistorySearch.o" \
  -parse-as-library \
  -swift-version 6 -strict-concurrency=complete \
  "$repo_root/Sources/Search/Features/Address/Address.swift" \
  "$repo_root/Sources/Search/Features/Address/InternationalDomain.swift" \
  "$repo_root/Sources/Search/Features/History/History.swift" \
  "$repo_root/Tests/HistoryRegression/Stubs.swift" \
  "$repo_root/Tests/HistoryRegression/main.swift" \
  -o "$test_root/history-regression"

SEARCH_HISTORY_TEST_ROOT="$test_root/store" "$test_root/history-regression"
