#!/bin/bash
set -euo pipefail

archive="${RUNNER_TEMP:?}/FleetdGlasses.xcarchive"
xcodegen generate
xcodebuild archive -project FleetdGlasses.xcodeproj -scheme FleetdGlasses \
  -configuration Release -destination generic/platform=iOS -archivePath "$archive" \
  DEVELOPMENT_TEAM="${APPLE_TEAM_ID:-}" CURRENT_PROJECT_VERSION="${GITHUB_RUN_NUMBER:?}" \
  CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO CODE_SIGN_IDENTITY="" -quiet

app="$archive/Products/Applications/FleetdGlasses.app"
for framework in "$app"/Frameworks/*.framework; do
  if [[ -d "$framework" ]]; then codesign --force --sign - "$framework"; fi
done
codesign --force --sign - --entitlements App/FleetdGlasses.entitlements "$app"
codesign --verify --deep --strict "$app"
version=$(plutil -extract CFBundleShortVersionString raw "$app/Info.plist")
build=$(plutil -extract CFBundleVersion raw "$app/Info.plist")
echo "Archived fleetd Glasses $version ($build)"
[[ "$build" == "$GITHUB_RUN_NUMBER" ]]
