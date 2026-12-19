#!/bin/zsh
# Builds the core smoke tests and runs every preset against one recording.
# Usage: Tests/run.sh path/to/recording.webm [output-folder]
set -euo pipefail
cd "${0:A:h}/.."
source_file="${1:?Usage: Tests/run.sh recording.webm [output-folder]}"
out="${2:-$(mktemp -d)}"
mkdir -p .build/module-cache "$out"
export CLANG_MODULE_CACHE_PATH="$PWD/.build/module-cache" SWIFT_MODULE_CACHE_PATH="$PWD/.build/module-cache"
swiftc -O -swift-version 5 Sources/Core/*.swift Tests/CoreSmoke.swift -o .build/core-smoke
swiftc -O -swift-version 5 Sources/Core/*.swift Tests/CancellationSmoke.swift -o .build/cancel-smoke
run() { print "\n▶ $*"; .build/core-smoke "$source_file" "$out" "$@" | grep -v '^ffmpeg '; }
run --preset instant --audio original
run --preset instant --audio aac --trim 2 8
run --preset edit
run --preset edit --prores --trim 0 4
run --preset edit --audio aac --loudness --deband --denoise --sharpen 0.4 --trim 0 6
run --preset youtube1440
run --preset youtube4K --trim 0 6
print "\n▶ cancellation"
.build/cancel-smoke "$source_file" "$out"
