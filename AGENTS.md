# Agents

Native iOS 26+ app, Swift 6 and SwiftUI. The Xcode project is generated from `project.yml`; never commit `*.xcodeproj`.

- `App/`: the app; `App/Tests` tests the hands-free loop on FleetdKit's fixture workspace. `App/Sources/Seams.swift` holds the `GlassesLink` and `VoiceLink` protocols the glasses and voice layers plug into.
- `Packages/FleetdKit`: the fleetd workspace client, the same protocol as fleetd's phone app (`app/mobile/src/hub` in unlaboredlabs/fleetd). Never invent server endpoints.
- `Packages/*`: one Swift package each, tested by `.github/scripts/test-packages.sh`.

On the agents' Mac (`mac --help`), from this folder:

```sh
mac push
mac run -- 'mkdir -p "$FLEETD_MAC_DIR/tools" && cd "$FLEETD_MAC_DIR/tools" && curl -fsSL -o xcodegen.zip https://github.com/yonaskolb/XcodeGen/releases/latest/download/xcodegen.zip && unzip -qo xcodegen.zip'   # once, when "$FLEETD_MAC_DIR/tools/xcodegen" isn't there yet (outside the folder mac push keeps in step)
mac run -- '"$FLEETD_MAC_DIR"/tools/xcodegen/bin/xcodegen generate && xcodebuild build -project FleetdGlasses.xcodeproj -scheme FleetdGlasses -destination "generic/platform=iOS Simulator" -derivedDataPath "$FLEETD_MAC_DERIVED_DATA" CODE_SIGNING_ALLOWED=NO -quiet'
mac run -- '"$FLEETD_MAC_DIR"/tools/xcodegen/bin/xcodegen generate && xcodebuild test -project FleetdGlasses.xcodeproj -scheme FleetdGlasses -destination "id=$FLEETD_MAC_SIM" -derivedDataPath "$FLEETD_MAC_DERIVED_DATA" CODE_SIGN_IDENTITY=- DEVELOPMENT_TEAM= -quiet'   # the app's tests (App/Tests), after mac sim start
mac run -- 'cd Packages/FleetdKit && swift test'
mac run -- 'PATH="$FLEETD_MAC_DIR/tools/xcodegen/bin:$PATH" .github/scripts/test-packages.sh'   # every package, as CI does
```

To run it: `mac sim start`, build without `CODE_SIGNING_ALLOWED=NO` (add `CODE_SIGN_IDENTITY=- DEVELOPMENT_TEAM=`), then `xcrun simctl --set "$FLEETD_MAC_SIM_SET" install "$FLEETD_MAC_SIM" <the .app>`. Pair it with a throwaway workspace from fleetd's `scripts/phone-lab.sh up --screen-check`, never a real one.

Before pushing: the app builds for the simulator, its tests and every package's tests pass.
