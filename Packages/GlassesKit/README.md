# GlassesKit

Swift 6, iOS 26+. Checked 21 December 2026 against [Meta Wearables DAT for iOS 1.2.0](https://github.com/meta/meta-wearables-dat-ios/tree/1.2.0) and its [changelog](https://github.com/meta/meta-wearables-dat-ios/blob/main/CHANGELOG.md).

## Meta Ray-Ban Display

- **Camera:** DAT supports video, stills during a stream and [standalone photos](https://wearables.developer.meta.com/docs/develop/dat/camera-capture/). This package uses standalone capture (development/Beta only), one request at a time, and returns JPEG. Avoid pressing the physical shutter during a request: both sources use the same callback without request IDs.
- **Display:** [DAT renders components](https://wearables.developer.meta.com/docs/develop/dat/display-ios/) in an active session, not a mirrored phone screen. `show` replaces the whole screen, its highlight and its handlers. Non-display glasses throw `GlassesError.displayUnsupported` without sending anything.
- **Layout:** Measured in the display renderer bundled with the SDK's mock. The canvas is 600 × 600, short content sits at the bottom and taller content scrolls up and down as the highlight moves. Text wraps at spaces only: a longer word runs off the edge, and a line break becomes a space. A button's label never wraps or shortens, a `ButtonGroup` is one row that doesn't wrap, and a button with an icon folds to that icon until highlighted. `GlassesScreen` is built around these rules (a card of words, a bar of short buttons, full-width rows) and `GlassesText` measures, breaks and pages the words. A conversation (`GlassesScreen.thread`) keeps its header at the top and fills the room below its bubbles, so the words stay where they are while a reply grows.
- **Input:** A press on the display emits `.press(id, screen:)`, with the screen it was made on. The display moves its own highlight with the band and touchpad, so with one only the action button is asked for; asking for the rest risks taking pinches from the buttons. [Inputs](https://wearables.developer.meta.com/docs/develop/dat/inputs/) also exposes decoded touchpad and Neural Band navigation, select and drag events, not raw muscle data. Inputs is development/Beta only and requires capability access. Don't rely on Back (mock only), volume (system owned) or an action button on every model.
- **State and audio:** DAT exposes registration, device/link and session state, wear, charging, thermal and optional battery level. [Bluetooth HFP](https://wearables.developer.meta.com/docs/develop/dat/microphones-and-speakers/) carries two-way voice; A2DP is playback only. DAT also offers experimental PCM alongside video, not needed here.

## Try your own glasses

1. In [Wearables Developer Center](https://wearables.developer.meta.com/docs/develop/verification/), verify your developer account by identity or business and designate a test account. Meta requires this for Developer Mode since December 9, 2026.
2. Update [Meta AI and the glasses](https://wearables.developer.meta.com/docs/develop/dat/version-dependencies/), pair them and put them on. In Meta AI → Settings → App Info, tap **App version** five times and enable [Developer Mode](https://wearables.developer.meta.com/docs/develop/dat/getting-started-toolkit/). [Install Device Access Toolkit on the glasses](https://wearables.developer.meta.com/docs/develop/dat/display-overview/), accepting the Wi-Fi prompt.
3. Connect in the app, approve registration in Meta AI, then allow camera and local network access for photos. Developer Mode allows [one registered third-party app at a time](https://wearables.developer.meta.com/docs/develop/dat/permissions-requests/); registering another replaces it.

**TestFlight is separate from Meta access.** Apple upload needs normal signing/provisioning including the networking capabilities below, not a Meta token. A developer-mode build works with empty Meta credentials and a custom callback scheme. To invite others without this setup, verify the organization, [configure an iOS integration](https://wearables.developer.meta.com/docs/develop/dat/manage-projects/) with bundle ID, Apple Team ID, camera, display and experimental capabilities, then assign a version to [Beta and invite their Meta accounts](https://wearables.developer.meta.com/docs/develop/dat/set-up-release-channels/). Use the integration's app ID/client token and a matching HTTPS Universal Link (Associated Domains + hosted AASA), not a custom scheme. Experimental standalone capture and Inputs cannot ship on Meta's production channel.

## Host app

- Follow [Meta's iOS setup](https://wearables.developer.meta.com/docs/develop/dat/build-integration-ios/). In `Info.plist` set `MWDAT` → `AppLinkURLScheme` (e.g. `fleetdglasses://` with `fleetdglasses` in `CFBundleURLTypes` for development), `MetaAppID`, `ClientToken`, `TeamID` from build settings. Never commit credentials. Set `Analytics.OptOut` to true to disable DAT analytics/crash reporting.
- Include `fb-viewapp` in `LSApplicationQueriesSchemes` so GlassesKit can check whether iOS can open Meta AI after a failed handoff. Include `bluetooth-central` in `UIBackgroundModes`, Bluetooth and Local Network purpose strings, `_bonjour._tcp` in `NSBonjourServices`, Hotspot Configuration and Access Wi-Fi Information entitlements. Avoid the optional [Bluetooth Classic/MFi path](https://github.com/meta/meta-wearables-dat-ios/blob/main/plugins/mwdat-ios/skills/getting-started/SKILL.md). Voice needs a microphone purpose string and recording permission.
- Keep one `MetaGlassesDevice()` at launch (`MockGlassesDevice()` on Simulator, and in debug builds on an iPhone when asked for). `MockGlassesDevice.neuralBand(_:)` plays a Neural Band gesture through Meta's mock input, and `content()` is what the mock display was last sent. The mock display's `sendClick(identifier:)` can't target a DAT `Button` (it has no identifier to set), so a simulated press goes to the app as the `.press` a real one emits. Forward Meta URLs from `onOpenURL` to `try await device.handleURL(url)` even while `connect()` awaits registration. Consume `state` and `gestures` once each. Reconnect after disconnection. Call `capturePhoto()` or `show(_ screen: GlassesScreen)` after connecting.
- Before voice capture, call `try GlassesAudio.configure(glassesName: name)` with the Bluetooth name. Recheck `GlassesAudio.activeRoute(glassesName: name)` on route changes. It matches actual ports by name and profile, not just any headset. Simulator has no real Bluetooth route.

## Simulator proof

The [test host](TestHost/Simulator.png) supplies the plist required by Meta's [Mock Device Kit](https://wearables.developer.meta.com/docs/develop/dat/testing-mdk-ios/). Run from `Packages/GlassesKit/TestHost` with XcodeGen, Xcode 27.3 and an iOS simulator UDID:

```sh
xcodegen generate
xcodebuild -scheme GlassesDemo -destination "id=$SIMULATOR_UDID" -parallel-testing-enabled NO test
```

Run the same scheme without tests to see the captured synthetic chart and the SDK's display preview. No account, phone camera or network service is needed after dependency resolution.
