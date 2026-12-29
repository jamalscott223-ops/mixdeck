#!/bin/bash
# Checks that the app, the share extension and the tests compile, without building them.
# Reports every compiler error in one GitHub annotation, so nothing is hidden by log formatting.
set -uo pipefail
cd "$(dirname "$0")/../ios"
sdk=$(xcrun --sdk iphoneos --show-sdk-path)
log=$(mktemp)
failed=0
check() {
  name=$1; shift
  find "$@" -name '*.swift' -print0 | xargs -0 xcrun swiftc -typecheck -swift-version 5 \
    -sdk "$sdk" -target arm64-apple-ios17.0 -module-name "$name" >> "$log" 2>&1 || failed=1
}
check Mixdeck Sources Shared
check MixdeckShare Share Shared

# The tests need the simulator's XCTest, and the unit tests also need the app as a module.
sdk=$(xcrun --sdk iphonesimulator --show-sdk-path)
xctest="$(xcrun --sdk iphonesimulator --show-sdk-platform-path)/Developer"
module=$(mktemp -d)
swift_tests=(xcrun swiftc -swift-version 5 -D DEBUG -sdk "$sdk" -target arm64-apple-ios17.0-simulator)
if [ "$failed" = 0 ]; then
  find Sources Shared -name '*.swift' -print0 | xargs -0 "${swift_tests[@]}" -emit-module -parse-as-library \
    -enable-testing -module-name Mixdeck -emit-module-path "$module/Mixdeck.swiftmodule" >> "$log" 2>&1 || failed=1
  for target in Tests:MixdeckTests UITests:MixdeckUITests; do
    find "${target%%:*}" -name '*.swift' -print0 | xargs -0 "${swift_tests[@]}" -typecheck -module-name "${target##*:}" \
      -I "$module" -I "$xctest/usr/lib" -F "$xctest/Library/Frameworks" >> "$log" 2>&1 || failed=1
  done
fi
grep -E 'warning:' "$log" | sort -u | head -40
if [ "$failed" = 1 ]; then
  grep -E -A3 'error:' "$log" | head -200
  text=$(grep -E 'error:' "$log" | sort -u | sed "s|$PWD/||" | head -60 | sed 's/%/%25/g' | awk '{printf "%s%%0A", $0}')
  echo "::error title=Swift errors::${text:-See the log}"
  tail -5 "$log"
  exit 1
fi
echo "No errors."
