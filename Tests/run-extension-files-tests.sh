#!/bin/sh
set -eu

repo_dir=$(CDPATH= cd "$(dirname "$0")/.." && pwd -P)
build_dir=$(mktemp -d "${TMPDIR:-/tmp}/search-extension-files-tests.XXXXXX")
trap 'rm -rf "$build_dir"' EXIT HUP INT TERM

swiftc -swift-version 6 -strict-concurrency=complete \
    "$repo_dir/Sources/Search/Features/Extensions/ExtensionFiles.swift" \
    "$repo_dir/Tests/ExtensionFilesTests.swift" \
    -o "$build_dir/extension-files-tests"
"$build_dir/extension-files-tests"
