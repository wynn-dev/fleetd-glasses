import FleetdKit
import Foundation
import MediaPlayer
import Observation
import VoiceKit

/// The hands-free loop, glasses first: the person talks (a Neural Band pinch or the glasses' button, the phone's mic,
/// a headset's button), the words become an intent, and the intent acts on the current or named bot. Leads' replies
/// and asks come back spoken and on the display.
///
/// Plain messages go at once. Anything that answers an ask, and any photo, waits for one confirmation on the glasses
/// (a pinch) or the phone first, so a word the recognizer got wrong can't approve a deploy or send a picture.
@MainActor @Observable
final class HandsFree {
    /// Something waiting for the person's yes before it goes.
    struct Confirmation: Identifiable, Equatable {
        enum Action: Equatable {
            case answer(OpenAsk, option: String)
            case photo(Data, caption: String, to: ProjectRef)
        }

        let id = UUID()
        /// "Approve inventory on factory-a?"
        let question: String
        /// What it is: the approval's command, the option's words, the photo's caption.
        let detail: String
        let image: Data?
        let action: Action
        /// The bot it goes to.
        let bot: String
    }

    /// What the person is saying now: the words so far, while listening.
    private(set) var listening = false
    private(set) var partial = ""
    /// The last thing done, said back in a line: "Sent to inventory".
    private(set) var outcome: String?
    private(set) var pending: Confirmation?
    /// Working on what was said: a photo being taken, an answer being sent.
    private(set) var busy = false

    @ObservationIgnored private unowned let model: AppModel
    @ObservationIgnored private var listener: Task<Void, Never>?
    /// The ask on the display now, which "option two" or a pinch answers.
    @ObservationIgnored private var presented: OpenAsk?
    @ObservationIgnored private var outcomeClear: Task<Void, Never>?

    init(model: AppModel) {
        self.model = model
        model.glasses.onInput = { [weak self] input in self?.input(input) }
        // A headset's (or the glasses') play/pause button is push-to-talk too.
        MPRemoteCommandCenter.shared().togglePlayPauseCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.talk() }
            return .success
        }
    }

    private var glasses: GlassesLink { model.glasses }
    private var voice: VoiceLink { model.voice }
    private var workspace: Workspace? { model.workspace }
    private var bots: [Bot] { workspace?.bots ?? [] }
    /// The bot spoken to without a name: the chat on screen.
    private var current: Bot? { model.activeBot.flatMap { workspace?.bot($0) } }

    // MARK: - Talking

    /// Push-to-talk: starts listening, or finishes the utterance being heard.
    func talk() {
        if listening {
            voice.stopListening()
            return
        }
        guard workspace != nil else { return }
        voice.hush()
        begin()
        listener = Task {
            do {
                let said = try await voice.listen(hints: bots.map(\.title)) { words in self.hearing(words) }
                end()
                if let said { await heard(said) } else { restoreDisplay() }
            } catch {
                end()
                restoreDisplay()
                report(error.localizedDescription, speak: true)
            }
        }
    }

    /// Stops listening and drops what was said.
    func cancelListening() {
        guard listening else { return }
        listener?.cancel()
        voice.stopListening()
        end()
        restoreDisplay()
    }

    /// Plays an utterance as if it were heard, word by word: the simulator has no microphone to speak into.
    func simulate(_ said: String) {
        guard workspace != nil, !listening else { return }
        voice.hush()
        begin()
        listener = Task {
            var words: [Substring] = []
            for word in said.split(separator: " ") {
                words.append(word)
                hearing(words.joined(separator: " "))
                try? await Task.sleep(for: .milliseconds(180))
            }
            try? await Task.sleep(for: .milliseconds(500))
            end()
            await heard(said)
        }
    }

    private func begin() {
        listening = true
        partial = ""
        outcome = nil
        glasses.show(GlassesCard(title: "Listening", body: "…"))
    }

    private func hearing(_ words: String) {
        partial = words
        glasses.show(GlassesCard(title: "Listening", body: words))
    }

    private func end() {
        listening = false
        listener = nil
    }

    // MARK: - What was said

    /// Acts on a finished utterance.
    func heard(_ said: String) async {
        guard let workspace else { return }
        partial = said
        defer { partial = "" }
        // A confirmation waits: a yes confirms it, a no drops it, anything else drops it and is heard afresh.
        if pending != nil {
            switch CommandParser.parse(said, context: VoiceContext(pendingAsk: .approval)) {
            case .answer(.approve):
                return await confirm()
            case .answer(.deny), .cancel:
                return cancelPending()
            default:
                cancelPending(quietly: true)
            }
        }
        let ask = currentAsk
        let context = VoiceContext(bots: bots.map(\.title), pendingAsk: ask.map(Self.pending))
        guard let intent = CommandParser.parse(said, context: context) else { return restoreDisplay() }
        switch intent {
        case .send(let text, let name):
            guard let bot = target(named: name) else { return }
            model.go(to: bot.ref)
            await workspace.send(text, to: bot.ref)
            let failed = workspace.chats[bot.ref]?.outgoing.last?.failure
            if let failed {
                report(failed, speak: true)
            } else {
                note("Sent to \(bot.title)")
                glasses.show(GlassesCard(title: bot.title, body: "Sent: \(text)"))
            }
        case .switchBot(let name):
            guard let bot = target(named: name) else { return }
            model.go(to: bot.ref)
            note("Talking to \(bot.title)")
            voice.say("Talking to \(bot.title).")
            if let open = await openAsk(in: bot.ref) { present(open, from: bot, speak: true) }
        case .answer(let answer):
            guard let ask else { return }
            choose(answer, for: ask)
        case .noSuchOption(let number):
            report("There is no option \(number).", speak: true)
        case .snapshot(let caption, let name):
            guard let bot = target(named: name) else { return }
            await snapshot(caption: caption, for: bot)
        case .repeatLast:
            if !voice.repeatLast() { report("Nothing to repeat yet.", speak: true) }
        case .status:
            let line = Self.status(of: bots)
            note(line)
            voice.say(line)
            glasses.show(GlassesCard(title: "Status", body: line))
        case .cancel:
            voice.hush()
            restoreDisplay()
        }
    }

    /// The bot a command is for: the one named, else the chat on screen. Says why when there is none.
    private func target(named name: String?) -> Bot? {
        if let name {
            if let bot = bots.first(where: { $0.title == name }) { return bot }
            report("There's no bot called \(name).", speak: true)
            return nil
        }
        if let current { return current }
        if bots.count == 1 { return bots[0] }
        report("Say who it's for: “tell inventory …”", speak: true)
        return nil
    }

    // MARK: - Asks

    /// The ask the person answers by voice: the one on the display, else the oldest waiting on them in the chat on
    /// screen.
    private var currentAsk: OpenAsk? {
        if let presented, stillOpen(presented) { return presented }
        guard let ref = model.activeBot, let workspace else { return nil }
        return workspace.openAsks(ref).first { $0.isFor(workspace.me) }
    }

    private func stillOpen(_ ask: OpenAsk) -> Bool {
        guard let workspace else { return false }
        if workspace.chats[ask.project] != nil { return workspace.openAsks(ask.project).contains { $0.id == ask.id } }
        return workspace.bot(ask.project)?.activity == .needsYou
    }

    private func openAsk(in ref: ProjectRef) async -> OpenAsk? {
        guard let workspace else { return nil }
        if workspace.chats[ref] == nil || workspace.chats[ref]?.loading == true { await workspace.open(ref) }
        return workspace.openAsks(ref).first { $0.isFor(workspace.me) }
    }

    private static func pending(_ ask: OpenAsk) -> PendingAsk {
        switch ask.kind {
        case .question(let options): .choice(options)
        case .approval: .approval
        }
    }

    /// An answer heard or picked: it waits for the person's confirmation.
    private func choose(_ answer: AskAnswer, for ask: OpenAsk) {
        let bot = workspace?.bot(ask.project)?.title ?? "the lead"
        switch (ask.kind, answer) {
        case (.approval(let approval), .approve):
            guard approval.approvableHere else {
                return report("Approve this one in fleetd on your computer: it can only be denied here.", speak: true)
            }
            // Where it runs matters most: "Approve inventory on factory-a?"
            let place = approval.machineId.map { "\(bot) on \($0)" } ?? bot
            requestConfirmation(Confirmation(question: "Approve \(place)?", detail: approval.command ?? approval.title, image: nil, action: .answer(ask, option: "Approve"), bot: bot))
        case (.approval(let approval), .deny):
            requestConfirmation(Confirmation(question: "Deny on \(bot)?", detail: approval.title, image: nil, action: .answer(ask, option: "Deny"), bot: bot))
        case (.question(let options), .option(let index)) where options.indices.contains(index):
            requestConfirmation(Confirmation(question: "Answer \(bot)?", detail: options[index], image: nil, action: .answer(ask, option: options[index]), bot: bot))
        default:
            report("That isn't one of the answers.", speak: true)
        }
    }

    /// Shows an ask on the display, with its answers as buttons, and says it.
    private func present(_ ask: OpenAsk, from bot: Bot, speak: Bool) {
        presented = ask
        glasses.show(Self.card(for: ask, from: bot))
        if speak { voice.say(Self.spoken(ask, from: bot)) }
    }

    static func card(for ask: OpenAsk, from bot: Bot) -> GlassesCard {
        switch ask.kind {
        case .question(let options):
            return GlassesCard(title: bot.title, body: ask.question, options: options)
        case .approval(let approval):
            let what = [approval.title, approval.command].compactMap { $0 }.joined(separator: "\n")
            return GlassesCard(title: "\(bot.title) · approval", body: what, options: approval.approvableHere ? ["Approve", "Deny"] : ["Deny"])
        }
    }

    static func spoken(_ ask: OpenAsk, from bot: Bot) -> String {
        switch ask.kind {
        case .question(let options):
            return "\(bot.title) asks: \(ask.question) \(Self.list(options))."
        case .approval:
            return "\(bot.title) wants your approval: \(ask.question)."
        }
    }

    /// "Lean, Full, or Full, run 3 at a time".
    private static func list(_ options: [String]) -> String {
        guard options.count > 1 else { return options.first ?? "" }
        return options.dropLast().joined(separator: ", ") + ", or " + options[options.count - 1]
    }

    // MARK: - Photos

    private func snapshot(caption: String?, for bot: Bot) async {
        guard glasses.status.isConnected else {
            return report("Connect your glasses to take a picture.", speak: true)
        }
        busy = true
        defer { busy = false }
        glasses.show(GlassesCard(title: "Camera", body: "Taking a picture…"))
        do {
            guard let photo = try await glasses.capturePhoto() else { return restoreDisplay() }
            requestConfirmation(Confirmation(question: "Send to \(bot.title)?", detail: caption ?? "No caption", image: photo, action: .photo(photo, caption: caption ?? "", to: bot.ref), bot: bot.title))
        } catch {
            restoreDisplay()
            report(error.localizedDescription, speak: true)
        }
    }

    // MARK: - Confirming

    private func requestConfirmation(_ confirmation: Confirmation) {
        pending = confirmation
        let options = ["Confirm", "Cancel"]
        glasses.show(GlassesCard(title: confirmation.question, body: confirmation.detail, options: options, image: confirmation.image))
        let how = glasses.status.isConnected ? "Pinch to confirm." : "Say yes to confirm."
        voice.say("\(confirmation.question) \(how)")
    }

    /// The person said yes: what waited goes.
    func confirm() async {
        guard let confirmation = pending, let workspace else { return }
        pending = nil
        busy = true
        defer { busy = false }
        switch confirmation.action {
        case .answer(let ask, let option):
            glasses.show(GlassesCard(title: confirmation.bot, body: "Sending “\(option)”…"))
            do {
                try await workspace.answer(ask, with: option)
                presented = nil
                let done = option == "Approve" ? "Approved" : option == "Deny" ? "Denied" : "Answered “\(option)”"
                note("\(done) on \(confirmation.bot)")
                glasses.show(GlassesCard(title: confirmation.bot, body: done))
                voice.say("\(done).")
            } catch {
                report(error.message, speak: true)
            }
        case .photo(let jpeg, let caption, let ref):
            model.go(to: ref)
            glasses.show(GlassesCard(title: confirmation.bot, body: "Sending the photo…"))
            await workspace.send(caption, photo: Photo(jpeg: jpeg, name: "Glasses.jpg"), to: ref)
            if let failed = workspace.chats[ref]?.outgoing.last?.failure {
                report(failed, speak: true)
            } else {
                note("Photo sent to \(confirmation.bot)")
                glasses.show(GlassesCard(title: confirmation.bot, body: "Photo sent"))
                voice.say("Sent.")
            }
        }
    }

    /// The person said no, or looked away: nothing goes.
    func cancelPending(quietly: Bool = false) {
        guard pending != nil else { return }
        pending = nil
        if !quietly {
            note("Cancelled")
            voice.say("Cancelled.")
        }
        restoreDisplay()
    }

    // MARK: - The glasses

    /// A pinch, a button, a picked option.
    func input(_ input: GlassesInput) {
        switch input {
        case .option(let index):
            if pending != nil {
                if index == 0 { Task { await confirm() } } else { cancelPending() }
            } else if let ask = presented, stillOpen(ask) {
                switch ask.kind {
                case .question: choose(.option(index), for: ask)
                case .approval(let approval):
                    // The display's buttons: Approve and Deny, or Deny alone.
                    let approve = approval.approvableHere && index == 0
                    choose(approve ? .approve : .deny, for: ask)
                }
            }
        case .select:
            // On a display a pinch presses the focused button, which arrives as `.option`. Without one, a pinch
            // confirms, else talks.
            if glasses.hasDisplay, glasses.shown?.options.isEmpty == false { return }
            if pending != nil { Task { await confirm() } } else { talk() }
        case .back:
            if pending != nil { cancelPending() } else if listening { cancelListening() }
        case .action:
            talk()
        }
    }

    /// What the display showed before listening: the ask still waiting, else nothing new.
    private func restoreDisplay() {
        if let ask = currentAsk, let bot = workspace?.bot(ask.project) {
            presented = ask
            glasses.show(Self.card(for: ask, from: bot))
        } else if let bot = current {
            glasses.show(GlassesCard(title: bot.title, body: "Pinch to talk"))
        } else {
            glasses.show(GlassesCard(title: "fleetd", body: "Pinch to talk"))
        }
    }

    /// A chat came on screen: what waits there goes on the display.
    func entered(_ ref: ProjectRef) {
        guard pending == nil, !listening, let workspace, let bot = workspace.bot(ref) else { return }
        if let ask = workspace.openAsks(ref).first(where: { $0.isFor(workspace.me) }) {
            present(ask, from: bot, speak: false)
        } else {
            presented = nil
            glasses.show(GlassesCard(title: bot.title, body: bot.statusLine ?? "Pinch to talk"))
        }
    }

    // MARK: - From the leads

    /// A lead's message arrived live. An ask for this person, from any bot, is said and shown with its answers; a reply
    /// in the chat on screen is said and shown.
    func announce(_ message: ChatMessage, from bot: Bot) {
        let me = workspace?.me
        if let ask = OpenAsks.find(in: [message]).first(where: { $0.isFor(me) }) {
            guard pending == nil, !listening else { return }
            present(ask, from: bot, speak: true)
            return
        }
        guard bot.ref == model.activeBot else { return }
        let card = Self.card(for: message, from: bot)
        guard !card.body.isEmpty else { return }
        voice.speak(card.body)
        guard pending == nil, !listening else { return }
        presented = nil
        glasses.show(card)
    }

    /// What a reply says, glanceable: its words, a few lines of them.
    static func card(for message: ChatMessage, from bot: Bot) -> GlassesCard {
        var lines: [String] = []
        for bubble in message.bubbles {
            if case .words(let words, _) = bubble { lines.append(words) }
        }
        return GlassesCard(title: bot.title, body: Self.glanceable(lines.joined(separator: "\n\n")))
    }

    /// The first lines of a reply, without Markdown's marks: the display holds a few short lines.
    static func glanceable(_ text: String, limit: Int = 220) -> String {
        let plain = text
            .replacingOccurrences(of: #"```[\s\S]*?```"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"\[([^\]]+)\]\([^)]+\)"#, with: "$1", options: .regularExpression)
            .replacingOccurrences(of: #"[*_`#>]"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"\n{3,}"#, with: "\n\n", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard plain.count > limit else { return plain }
        let cut = plain.prefix(limit)
        let end = cut.lastIndex(where: { ".!?\n".contains($0) }).map { cut.index(after: $0) } ?? cut.lastIndex(of: " ") ?? cut.endIndex
        return String(cut[..<end]).trimmingCharacters(in: .whitespacesAndNewlines) + " …"
    }

    /// "inventory and QA need you. storefront is working."
    static func status(of bots: [Bot]) -> String {
        func names(_ list: [Bot]) -> String {
            let titles = list.map(\.title)
            guard titles.count > 1 else { return titles.first ?? "" }
            return titles.dropLast().joined(separator: ", ") + " and " + titles[titles.count - 1]
        }
        let waiting = bots.filter { $0.activity == .needsYou }
        let working = bots.filter { $0.activity == .working }
        var parts: [String] = []
        if !waiting.isEmpty { parts.append("\(names(waiting)) \(waiting.count == 1 ? "needs" : "need") you.") }
        if !working.isEmpty { parts.append("\(names(working)) \(working.count == 1 ? "is" : "are") working.") }
        return parts.isEmpty ? "All quiet: nothing is running or waiting on you." : parts.joined(separator: " ")
    }

    // MARK: - Saying back

    private func note(_ line: String) {
        outcome = line
        outcomeClear?.cancel()
        outcomeClear = Task {
            try? await Task.sleep(for: .seconds(4))
            guard !Task.isCancelled else { return }
            outcome = nil
        }
    }

    private func report(_ problem: String, speak: Bool) {
        note(problem)
        if speak { voice.say(problem) }
        glasses.show(GlassesCard(title: current?.title ?? "fleetd", body: problem))
    }
}
