#!/bin/sh
set -eu

repo_root=$(CDPATH= cd -- "$(dirname -- "$0")/../.." && pwd)
build_dir=$(mktemp -d "${TMPDIR:-/tmp}/search-address-regression.XXXXXX")
trap 'rm -rf "$build_dir"' EXIT HUP INT TERM

swiftc \
  -swift-version 6 -strict-concurrency=complete \
  "$repo_root/Sources/Search/Features/Address/Address.swift" \
  "$repo_root/Sources/Search/Features/Address/InternationalDomain.swift" \
  "$repo_root/Tests/AddressRegression/main.swift" \
  -o "$build_dir/address-regression"

"$build_dir/address-regression"
