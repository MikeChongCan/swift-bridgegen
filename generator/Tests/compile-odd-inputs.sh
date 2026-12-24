#!/bin/sh
# Compiles the code that the generator makes for odd inputs (see OddInputTests.swift).
# Usage: compile-odd-inputs.sh generate|swift|typescript|dart ...
set -eu
root="$(cd "$(dirname "$0")/../.." && pwd)"
out="$root/generator/.build/odd-inputs"

for step in "$@"; do
  case "$step" in
    generate)
      rm -rf "$out"
      ODD_INPUTS_OUT="$out" swift test --package-path "$root/generator" --filter 'odd'
      ;;
    swift)
      swift build --package-path "$root" --target SwiftBridge
      modules="$(swift build --package-path "$root" --show-bin-path)"
      [ -d "$modules/Modules" ] && modules="$modules/Modules"
      sdk=""
      [ "$(uname)" = Darwin ] && sdk="-sdk $(xcrun --show-sdk-path) -target $(uname -m)-apple-macosx13.0"
      # shellcheck disable=SC2016,SC2086
      ls -d "$out"/swift/* | xargs -P 4 -I {} sh -c '
        folder="$1"; shift
        "$@" -typecheck -parse-as-library -swift-version 6 -module-name Odd -package-name odd -suppress-warnings \
          "$folder"/Input.swift "$folder"/Output.swift >"$folder/log" 2>&1 || { cat "$folder/log"; exit 1; }
      ' _ {} swiftc $sdk -I "$modules"
      ;;
    typescript)
      cat >"$out/typescript/tsconfig.json" <<JSON
{ "extends": "$root/examples/typescript/tsconfig.json",
  "compilerOptions": { "noEmit": true, "types": [], "paths": {
    "swift-bridgegen/generated": ["$root/hosts/typescript/dist/generated.d.ts"],
    "swift-bridgegen": ["$root/hosts/typescript/dist/index.d.ts"] } },
  "include": ["*.ts"], "exclude": [] }
JSON
      (cd "$root/examples/typescript" && bunx tsc -p "$out/typescript")
      ;;
    dart)
      cat >"$out/dart/pubspec.yaml" <<YAML
name: odd
publish_to: none
environment: { sdk: ^3.10.0 }
dependencies: { swift_bridgegen: { path: "$root/hosts/dart" } }
YAML
      (cd "$out/dart" && dart pub get >/dev/null && dart analyze)
      ;;
    *) echo "unknown step: $step" >&2; exit 2 ;;
  esac
done
