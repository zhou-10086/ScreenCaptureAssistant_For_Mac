#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
TEST_BUILD="$(mktemp -d "${TMPDIR:-/tmp}/screen-recorder-tests.XXXXXX")"
trap 'rm -rf "$TEST_BUILD"' EXIT
export CLANG_MODULE_CACHE_PATH="$PWD/.build/clang-cache"
mkdir -p "$CLANG_MODULE_CACHE_PATH"
swiftc Sources/ScreenRecorder/AudioMixer.swift Tests/ScreenRecorderTests/main.swift -o "$TEST_BUILD/AudioMixerTests"
"$TEST_BUILD/AudioMixerTests"
