#!/bin/bash
set -euo pipefail

if [[ ${GITHUB_EVENT_NAME:-} == push && -z ${APPLE_TEAM_ID:-}${ASC_KEY_ID:-}${ASC_ISSUER_ID:-}${ASC_KEY_P8:-} ]]; then
  echo '::warning::Archive only: TestFlight secrets are not configured. See scripts/release/README.md.'
  echo 'No TestFlight upload: Apple signing is not configured.' >> "$GITHUB_STEP_SUMMARY"
  exit 0
fi
for name in APPLE_TEAM_ID ASC_KEY_ID ASC_ISSUER_ID ASC_KEY_P8; do
  if [[ -z ${!name:-} ]]; then
    echo "::error::Missing GitHub Actions secret: $name"
    exit 1
  fi
done

umask 077
work=$(mktemp -d "${RUNNER_TEMP:?}/signing.XXXXXXXX")
trap 'rm -rf "$work"' EXIT
key="$work/AuthKey_$ASC_KEY_ID.p8"
printf '%s' "$ASC_KEY_P8" | base64 -D > "$key"
unset ASC_KEY_P8
openssl pkey -in "$key" -noout -passin pass:

options="$work/ExportOptions.plist"
plutil -create xml1 "$options"
plutil -insert method -string app-store-connect "$options"
plutil -insert destination -string upload "$options"
plutil -insert teamID -string "$APPLE_TEAM_ID" "$options"
plutil -insert signingStyle -string automatic "$options"
plutil -insert manageAppVersionAndBuildNumber -bool NO "$options"
xcodebuild -exportArchive -archivePath "$RUNNER_TEMP/FleetdGlasses.xcarchive" \
  -exportOptionsPlist "$options" -exportPath "$work/export" -allowProvisioningUpdates \
  -authenticationKeyPath "$key" -authenticationKeyID "$ASC_KEY_ID" \
  -authenticationKeyIssuerID "$ASC_ISSUER_ID"
echo "Uploaded build $GITHUB_RUN_NUMBER to App Store Connect for processing." >> "$GITHUB_STEP_SUMMARY"
