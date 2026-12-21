# fleetd-glasses

Run your fleetd bots hands-free from Meta Ray-Ban Display glasses: pair the iPhone with your workspace, talk to a bot's lead, hear and see its replies and questions, answer them, and send a lead what you're looking at.

## Pair

On the workspace's computer run `fleetd pair` (or choose **Pair a Phone** in the desktop app), then scan the code, paste the pairing link, or type the address and code. The app keeps the workspace's key in the Keychain.

## Build

```sh
brew install xcodegen
xcodegen generate
open FleetdGlasses.xcodeproj
```

Signing is automatic: set your team with `DEVELOPMENT_TEAM` (in Xcode or `xcodebuild DEVELOPMENT_TEAM=…`). The Meta toolkit's `META_APP_ID` and `CLIENT_TOKEN` stay empty in developer mode; never commit real ones.

## Test

`.github/scripts/test-packages.sh` tests every package under `Packages/`, which is what CI runs, along with a simulator build of the app.
