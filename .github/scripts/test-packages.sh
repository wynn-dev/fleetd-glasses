#!/bin/bash
# Tests every package under Packages/, each the way it is built to be tested:
#   - a package with a TestHost/project.yml (one that needs an iOS app around it, like an SDK that runs only on iOS)
#     runs that host's tests on an iOS simulator;
#   - any other package with a Tests/ folder runs `swift test` on this Mac.
# Usage: .github/scripts/test-packages.sh [Packages/Name ...]   (no names: all of them)
set -euo pipefail
cd "$(dirname "$0")/../.."

packages=("$@")
if [ ${#packages[@]} -eq 0 ]; then
  for dir in Packages/*/; do packages+=("${dir%/}"); done
fi

# The first available iPhone simulator, for packages tested inside an iOS host.
simulator() {
  xcrun simctl list devices available --json |
    python3 -c 'import json,sys; d=json.load(sys.stdin)["devices"]; print(next(x["udid"] for k in sorted(d, reverse=True) if "iOS" in k for x in d[k] if x["name"].startswith("iPhone")))'
}

failed=()
for pkg in "${packages[@]}"; do
  [ -f "$pkg/Package.swift" ] || continue
  echo "::group::$pkg"
  if [ -f "$pkg/TestHost/project.yml" ]; then
    (
      cd "$pkg/TestHost"
      xcodegen generate --quiet
      project=$(ls -d *.xcodeproj | head -n1)
      scheme=$(xcodebuild -list -json -project "$project" | python3 -c 'import json,sys; print(json.load(sys.stdin)["project"]["schemes"][0])')
      xcodebuild test -project "$project" -scheme "$scheme" -destination "id=$(simulator)" \
        -parallel-testing-enabled NO -clonedSourcePackagesDirPath "$PWD/.spm" CODE_SIGN_IDENTITY=- DEVELOPMENT_TEAM= -quiet
    ) || failed+=("$pkg")
  elif [ -d "$pkg/Tests" ]; then
    (cd "$pkg" && swift test) || failed+=("$pkg")
  else
    echo "$pkg has no tests"
  fi
  echo "::endgroup::"
done

if [ ${#failed[@]} -gt 0 ]; then
  echo "::error::Tests failed in: ${failed[*]}"
  exit 1
fi
