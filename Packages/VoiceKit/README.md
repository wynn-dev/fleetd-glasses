# VoiceKit

The voice of fleetd on the glasses: hear what the person says, work out what they meant, and say the lead's reply
back. A self-contained Swift package (iOS 26, macOS 26 for its tests) with no dependencies beyond the system.

| Piece | What it does |
| --- | --- |
| `VoiceListener` | Push-to-talk transcription on the device, streamed as it is heard, ending by itself on silence |
| `CommandParser` | Turns a finished transcript into a `VoiceIntent`. Pure and deterministic, no model |
| `VoiceSpeaker` | Says replies as words worth hearing, one after another, and stops when the person talks |
| `SpeechText` | The Markdown-to-speech cleanup the speaker uses, on its own |

## What the app must provide

- `NSMicrophoneUsageDescription` and `NSSpeechRecognitionUsageDescription` in Info.plist. The system ends an app
  that asks for either without them.
- An active audio session that can record (`.playAndRecord`). VoiceKit never touches `AVAudioSession`: the listener
  hears from, and the speaker plays through, whatever route the app set up, so audio follows the glasses when
  GlassesKit has routed it there.

## Putting it together

```swift
import VoiceKit

let listener = VoiceListener()
let speaker = VoiceSpeaker()

// Push-to-talk pressed. The person talking cuts off whatever was being said.
speaker.interrupt()
for await event in listener.start(hints: botNames) {
    switch event {
    case .partial(let text):
        show(text)                                   // live, on the glasses
    case .final(let text):
        let context = VoiceContext(bots: botNames, pendingAsk: .choice(["Ship it now", "Wait for review"]))
        switch CommandParser.parse(text, context: context) {
        case .send(let message, let bot): send(message, to: bot)           // bot nil: the current one
        case .switchBot(let bot): select(bot)
        case .answer(.option(let index)): answer(index)
        case .answer(.approve): approve()
        case .answer(.deny): deny()
        case .noSuchOption(let number): speaker.say("There is no option \(number).")
        case .snapshot(let caption, let bot): sendSnapshot(caption: caption, to: bot)
        case .repeatLast: speaker.repeatLast()
        case .status: sayStatus()
        case .cancel: speaker.interrupt()
        case nil: break                              // nothing was said
        }
    case .failed(let error):
        speaker.say(error.localizedDescription)
    }
}

// Push-to-talk released (or just wait: it ends 1 s after a finished sentence, 1.6 s after any other last word).
listener.stop()

// A lead is writing a reply: each sentence is said once it is whole.
speaker.speak(soFar, id: reply.id, finished: false)
speaker.speak(reply.markdown, id: reply.id)
```

## VoiceListener

```swift
@MainActor final class VoiceListener {
    init(audio: any AudioInput = MicrophoneInput(),
         transcriber: any Transcriber = SystemTranscriber(),
         options: Options = Options())            // silenceTimeout: 1.6 s (nil: until stop()), sentenceTimeout: 1 s, noSpeechTimeout: 8 s
    var isListening: Bool { get }
    func start(hints: [String] = []) -> AsyncStream<ListenerEvent>   // .partial(String)… then .final(String) or .failed(VoiceError)
    func stop()                                   // finish: the final transcript follows
    func cancel()                                 // drop it: the stream ends with no final
}
```

- Transcription stays on the device. `SystemTranscriber` uses `SpeechAnalyzer` with `SpeechTranscriber` where the
  device and language have it, and falls back to `SFSpeechRecognizer` with on-device recognition required. If
  neither can work offline, listening fails with `.recognitionUnavailable`;
  `SystemTranscriber(allowsServerRecognition: true)` lets the fallback use Apple's servers instead.
- A simulator has no speech models (`SpeechTranscriber` reports none, and the older recognizer can't run on-device
  there), so on a simulator the default allows Apple's servers. That path wants speech recognition granted to the
  app (`xcrun simctl privacy <device> grant speech-recognition <bundle id>`).
- `hints` (bot names) bias recognition towards words it wouldn't guess.
- It ends by itself once no word has come for `silenceTimeout`, for `sentenceTimeout` when the words end a sentence,
  or after `noSpeechTimeout` with no words at all (an empty `final`). A full stop or capital the recognizer adds later
  isn't a new word. It watches the transcript, not the loudness, so a noisy street can't hold the
  microphone open.
- Permissions are asked for on first use and a refusal arrives as `.failed(.microphoneDenied)` or
  `.failed(.speechRecognitionDenied)`, each with a sentence in `localizedDescription` to show or say. Call
  `VoicePermissions.request()` to ask at a better moment, such as right after pairing.
- A microphone cut off mid-sentence (the glasses disconnect, the route changes) ends in `.failed(.interrupted)`, and
  so does a recognizer that breaks before its final result. Neither gives a `final`: half a sentence ("Yes" of "Yes,
  but run the tests first") is never an answer. Act only on `final`.
- Without a microphone (a simulator, a UI test), pass `audio: AudioFileInput(url:)` to play a recording through the
  real transcriber, or your own `Transcriber` to script what is heard.

## CommandParser

```swift
CommandParser.parse(_ transcript: String, context: VoiceContext = VoiceContext()) -> VoiceIntent?

struct VoiceContext { var bots: [String]; var pendingAsk: PendingAsk? }
enum PendingAsk { case choice([String]), approval }
```

| Said | Intent |
| --- | --- |
| "How is the build going?" | `.send("How is the build going?", to: nil)` |
| "Tell Atlas to ship it" · "To Atlas: ship it" · "Ask Atlas …" · "Hey Atlas, …" | `.send("Ship it", to: "Atlas")` |
| "Switch to Atlas" · "Talk to Atlas" · "Tell Atlas" | `.switchBot("Atlas")` |
| "Option two" · "the second one" · "two" · "the last one" · the option's own words ("wait for review", "wait") | `.answer(.option(1))` |
| "Option seven" (of three) | `.noSuchOption(7)` |
| "Approve" · "yes" · "yes, go" · "go ahead" · "okay, do it" | `.answer(.approve)` |
| "Deny" · "no" · "nope" · "don't do it" | `.answer(.deny)` |
| "Take a picture" · "look at this" | `.snapshot(caption: nil, to: nil)` |
| "Take a picture and ask what's wrong with this wiring" | `.snapshot(caption: "What's wrong with this wiring", to: nil)` |
| "Send a photo to Atlas" · "Tell Atlas to look at this" | `.snapshot(caption: nil, to: "Atlas")` |
| "Take a picture of the whiteboard and send it to Atlas" | `.snapshot(caption: "The whiteboard", to: "Atlas")` |
| "Repeat" · "say that again" · "what did it say?" | `.repeatLast` |
| "Status" · "what's running?" | `.status` |
| "Cancel" · "never mind" · "stop" | `.cancel` |

The rules it keeps:

- Anything that isn't a command is a message for the current bot, so nothing the person says is lost.
- Commands are whole utterances. "Cancel the deploy to staging" is a message.
- Answers are only heard while an ask waits, and an approval is never guessed: "yes but run the tests first" is a
  message, not an approve.
- Bot names match as a recognizer hears them: "fleet d" for Fleetd, "tern" for Tern Money when only one bot starts
  that way, "enginering" for Engineering. After a bare "to", only an exact name counts ("to be fair …").
- An option's exact words or number outrank a fixed command, since an option may itself read "Cancel".
- Words inside a "no" never pick it: with "Yes, ship" and "No, do not go ahead", "go ahead" is the yes. An option that
  says not to do something is picked only by its exact words, its number or a plain "no". And a "not" from the person
  never picks an option by loose words: "don't ship" is a message for the lead, not a guess.
- A picture only goes to a bot the person named clearly: as "send it to Atlas", or as "to Atlas" / "for Atlas" right
  after the command or after what the picture is of ("… of the invoice and receipt to Atlas"). When who gets it is
  unclear, no picture is taken and the words go to the current bot as a message: a name two bots share ("to Tern" with
  Tern Money and Tern Travel), a name that is no bot, two names, a name inside a question, or a name anywhere after a
  "not" ("… but don't send it to Atlas", and "… of the part that's not working and send it to Atlas" too). A bot named
  in the caption after "ask" ("… and ask if this is ready for Engineering") is only a word of it, and "tell Atlas to
  take a picture …" always goes to Atlas.

## VoiceSpeaker

```swift
@MainActor final class VoiceSpeaker {
    init(voice: (any SpeechVoice)? = nil, limit: Int = SpeechText.defaultLimit)   // the system's best voice; 500 characters
    // a lead's Markdown reply, cleaned and capped, queued a sentence at a time; given again as it grows, with its id
    func speak(_ reply: String, id: String? = nil, finished: Bool = true, more: String = SpeechText.more)
    func say(_ line: String)           // a short line of the app's own, as written
    func repeatLast() -> Bool          // the last reply again, now
    func interrupt()                   // the person is talking: stop mid-word, drop the queue
    var isSpeaking: Bool { get }
    var lastReply: String? { get }
    let events: AsyncStream<SpeakerEvent>   // .speaking(String, reply: String?), .idle(interrupted: Bool)
}
```

`SpeechText.spoken(_:limit:)` is the cleanup by itself:

| Written | Said |
| --- | --- |
| `**Done**: see [the pull request](https://…)` | Done: see the pull request. |
| a fenced code block | Code on your phone. |
| `` `Sources/VoiceKit/CommandParser.swift` `` | CommandParser.swift |
| `https://example.com/a/b` | a link |
| a Markdown table | A table on your phone. |
| a `fleetd-block` image with a caption | A photo on your phone: the caption. |
| headings, lists, quotes | their words, one sentence each |
| a reply longer than the limit | its first whole sentences, then "More on your phone." |

## Tests

```sh
swift test                                                   # macOS
xcodebuild test -scheme VoiceKit -destination 'platform=iOS Simulator,name=iPhone 17'
VOICEKIT_LIVE=1 swift test --filter LiveSpeech               # the real engines, on a Mac with speech models
```

The parser and the cleanup are table tests; the listener and speaker run against a scripted microphone, transcriber
and voice, driven by the test with no clocks or sleeps. The live test has the system's voice say a sentence into a
file and checks that the listener hears it back through `SpeechAnalyzer`; it is off by default.
