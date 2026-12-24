#!/bin/sh
# Writes the bindings of the example library for all hosts. Add --check to only compare.
set -eu
cd "$(dirname "$0")/.."
swift run --package-path generator swift-bridgegen \
  --module BridgeDemo \
  --sources examples/swift/Sources/BridgeDemo \
  --swift-out examples/swift/Sources/BridgeDemo/Generated/BridgeDemo.g.swift \
  --dart-out examples/flutter/lib/src/bridge_demo.g.dart \
  --dart-asset package:bridge_demo_app/src/bridge_demo.g.dart \
  --ts-out examples/typescript/src/bridge-demo.g.ts \
  "$@"
