#!/bin/bash
# Run from the repository root. Optional arguments are full paths or paths
# relative to the root, e.g. bash ios/EngineTests/run.sh .tools/samples/*.NEF
set -euo pipefail
cd "$(dirname "$0")"/../..
bin="$(mktemp -d -t icyan-host)"
trap 'rm -rf "$bin"' EXIT
ln -s "$PWD/app/src/main/assets" "$bin/assets"
clang++ -Wall -std=c++17 -O3 -c ios/Engine/FilmBridge.cpp -o "$bin/engine.o"
clang++ -Wall -std=c++17 -O3 -c app/src/main/cpp/nikon_wifi.cpp -o "$bin/nikon_wifi.o"
clang++ -Wall -std=c++17 -O3 -c app/src/main/cpp/camera_wifi.cpp -o "$bin/camera_wifi.o"
swiftc -O -import-objc-header ios/Engine/FilmBridge.h ios/Engine/*.swift \
    ios/EngineTests/main.swift "$bin/engine.o" "$bin/nikon_wifi.o" "$bin/camera_wifi.o" -lc++ -o "$bin/check"
"$bin/check" "$@"
