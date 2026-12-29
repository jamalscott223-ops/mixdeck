#!/bin/bash
# Checks that the app and the share extension compile, without building them.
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
grep -E 'warning:' "$log" | sort -u | head -40
if [ "$failed" = 1 ]; then
  grep -E -A3 'error:' "$log" | head -200
  text=$(grep -E 'error:' "$log" | sort -u | sed "s|$PWD/||" | head -60 | sed 's/%/%25/g' | awk '{printf "%s%%0A", $0}')
  echo "::error title=Swift errors::${text:-See the log}"
  tail -5 "$log"
  exit 1
fi
echo "No errors."
