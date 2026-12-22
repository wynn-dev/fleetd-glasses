# fleetd-glasses

Run your fleetd bots hands-free from Meta Ray-Ban Display glasses: pair the iPhone with your workspace, talk to a bot's lead, hear and see its replies and questions, answer them, and send a lead what you're looking at.

## Pair

- **fleetd cloud** — Choose **Open on your phone** in the desktop or web app and scan the QR code in Glasses. It works once for two minutes.
- **Self-hosted** — Run `fleetd pair` on your computer and scan the QR code, or enter the address and code manually.

You can also paste either pairing link in Glasses. The app keeps your workspace keys in the iPhone Keychain.

## Hands-free

Pinch on the Neural Band (or press the glasses' button, the phone's mic, a headset's play button) and talk:

| Say | It does |
| --- | --- |
| "How's the build going?" | Sends it to the chat on screen's lead, at once |
| "Tell inventory to restock the blue mugs" | Sends it to inventory's lead, and opens that chat |
| "Switch to QA" | Opens QA's chat and reads out what waits there |
| "Option two", "Approve", "Lean" | Answers the ask on the display, once confirmed |
| "Take a picture and ask what's wrong with this wiring" | Takes a photo with the glasses, sends it with the words once confirmed |
| "Repeat", "Status", "Cancel" | Says the last reply again, says what waits and what works, stops |

Leads' replies in the chat on screen, and asks from any bot waiting on you, are spoken through the glasses and shown on
their display. Answering an ask and sending a photo wait for one confirmation, a pinch on the glasses (or "yes"), so a
misheard word never approves anything. Plain messages go at once.

## The display

![The glasses' display, drawn by Meta's own renderer: Home with the bots that need you and those working, a long reply in pages, a question with its answers, an approval, listening, and a photo waiting for a yes](docs/display.jpg)

Swipe to move the highlight, pinch to press what is highlighted. **Talk** is highlighted first, so a pinch still talks.
Home lists the bots that need you, then those working; pinch one to open its question, approval or latest reply. Long
replies and commands come in pages, more answers scroll. While you talk the highlight is on **Done**, and what needs a
yes comes up with **Confirm** highlighted. A pinch counts only for the screen it was made on.

The phone draws the same screen over the chat. Glasses without a display work by voice, touchpad and button.

The first time, tap the glasses chip: it walks through Meta AI's developer mode and connecting. On a simulator the app
uses Meta's mock Ray-Ban Display instead; in a debug build the chip's sheet has a Developer section to switch to it on
an iPhone, press the mock display's buttons, and say a line without a microphone
(on a simulator, `xcrun simctl openurl booted "fleetdglasses://say?text=tell%20inventory%20hello"` does the same).

## Build

```sh
brew install xcodegen
xcodegen generate
open FleetdGlasses.xcodeproj
```

Signing is automatic: set your team with `DEVELOPMENT_TEAM` (in Xcode or `xcodebuild DEVELOPMENT_TEAM=…`). The Meta toolkit's `META_APP_ID` and `CLIENT_TOKEN` stay empty in developer mode; never commit real ones.

## Test

`.github/scripts/test-packages.sh` tests every package under `Packages/`, which is what CI runs, along with a simulator build of the app.
