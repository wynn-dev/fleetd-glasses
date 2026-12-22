import FleetdKit
import Foundation
import Observation
import VoiceKit

/// The hands-free loop, glasses first: the person talks (a Neural Band pinch or the glasses' button, the phone's mic,
/// a headset's button), the words become an intent, and the intent acts on the current or named bot. Leads' replies
/// and asks come back spoken and on the display.
///
/// Plain messages go at once. Anything that answers an ask, and any photo, waits for one confirmation on the glasses
/// (a pinch) or the phone first, so a word the recognizer got wrong can't approve a deploy or send a picture.
///
/// One per paired workspace: everything heard, held, waiting or shown belongs to it. Pairing another or unpairing
/// closes it and starts a new one; whatever of a closed one finishes later (a photo, a send, a transcript) drops itself.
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
    /// Leads' messages that came while the person talked or decided, by bot and id: once they're done, each is read
    /// again as it is then, and only what still waits on them is said and shown.
    @ObservationIgnored private var held: [(ref: ProjectRef, messageId: String)] = []
    /// False once the workspace changed: this loop's late results are dropped.
    @ObservationIgnored private var live = true

    /// The workspace this loop belongs to, `nil` while unpaired.
    private let workspace: Workspace?

    init(model: AppModel, workspace: Workspace?) {
        self.model = model
        self.workspace = workspace
        model.glasses.onInput = { [weak self] input in self?.input(input) }
    }

    /// The workspace changed: nothing heard, shown, held or waiting goes on, and the old one's last reply is forgotten.
    func close() {
        live = false
        listener?.cancel()
        if listening { voice.stopListening() }
        listening = false
        listener = nil
        partial = ""
        pending = nil
        presented = nil
        held = []
        outcomeClear?.cancel()
        outcome = nil
        voice.forget()
        glasses.show(GlassesCard(title: "fleetd", body: "Pinch to talk"))
    }

    private var glasses: GlassesLink { model.glasses }
    private var voice: VoiceLink { model.voice }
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
                guard !Task.isCancelled, live else { return }
                end()
                if let said { await heard(said) } else { restoreDisplay() }
            } catch {
                guard !Task.isCancelled, live else { return }
                end()
                restoreDisplay()
                report(error.localizedDescription, speak: true)
            }
            release()
        }
    }

    /// Stops listening and drops what was said.
    func cancelListening() {
        guard listening else { return }
        listener?.cancel()
        voice.stopListening()
        end()
        restoreDisplay()
        release()
    }

    /// Plays an utterance as if it were heard, word by word: the simulator has no microphone to speak into.
    func simulate(_ said: String) {
        guard workspace != nil, !listening else { return }
        voice.hush()
        begin()
        listener = Task {
            var words: [Substring] = []
            do {
                for word in said.split(separator: " ") {
                    words.append(word)
                    hearing(words.joined(separator: " "))
                    try await Task.sleep(for: .milliseconds(180))
                }
                try await Task.sleep(for: .milliseconds(500))
            } catch {
                return  // Cancelled: nothing was said.
            }
            guard live else { return }
            end()
            await heard(said)
            release()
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
        partial = ""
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
            let failed = await workspace.send(text, to: bot.ref)
            guard live else { return }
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
            let open = await openAsk(in: bot.ref)
            guard live else { return }
            if let open { present(open, from: bot, speak: true) } else { entered(bot.ref) }
        case .answer(let answer):
            guard let ask else { return restoreDisplay() }
            choose(answer, for: ask)
        case .noSuchOption(let number):
            report("There is no option \(number).", speak: true)
        case .snapshot(let caption, let name):
            guard let bot = target(named: name) else { return }
            await snapshot(caption: caption, for: bot)
        case .repeatLast:
            if voice.repeatLast() { restoreDisplay() } else { report("Nothing to repeat yet.", speak: true) }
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
        // Whatever comes of it, what was held while the camera worked is released.
        defer {
            busy = false
            release()
        }
        glasses.show(GlassesCard(title: "Camera", body: "Taking a picture…"))
        do {
            let photo = try await glasses.capturePhoto()
            guard live else { return }
            guard let photo else { return restoreDisplay() }
            requestConfirmation(Confirmation(question: "Send to \(bot.title)?", detail: caption ?? "No caption", image: photo, action: .photo(photo, caption: caption ?? "", to: bot.ref), bot: bot.title))
        } catch {
            guard live else { return }
            restoreDisplay()
            report(error.localizedDescription, speak: true)
        }
    }

    // MARK: - Confirming

    private func requestConfirmation(_ confirmation: Confirmation) {
        pending = confirmation
        glasses.show(Self.card(for: confirmation))
        let how = glasses.status.isConnected ? "Pinch to confirm." : "Say yes to confirm."
        voice.say("\(confirmation.question) \(how)")
    }

    static func card(for confirmation: Confirmation) -> GlassesCard {
        GlassesCard(title: confirmation.question, body: confirmation.detail, options: ["Confirm", "Cancel"], image: confirmation.image)
    }

    /// Whether the glasses show the confirmation, so a pinch means yes to it: not while they show something else.
    private var showingConfirmation: Bool {
        guard let pending, !listening else { return false }
        return !glasses.hasDisplay || glasses.shown == Self.card(for: pending)
    }

    /// The person said yes: what waited goes.
    func confirm() async {
        guard let confirmation = pending, let workspace else { return }
        pending = nil
        busy = true
        defer {
            busy = false
            release()
        }
        switch confirmation.action {
        case .answer(let ask, let option):
            glasses.show(GlassesCard(title: confirmation.bot, body: "Sending “\(option)”…"))
            do {
                try await workspace.answer(ask, with: option)
                guard live else { return }
                presented = nil
                let done = option == "Approve" ? "Approved" : option == "Deny" ? "Denied" : "Answered “\(option)”"
                note("\(done) on \(confirmation.bot)")
                glasses.show(GlassesCard(title: confirmation.bot, body: done))
                voice.say("\(done).")
            } catch {
                guard live else { return }
                report(error.message, speak: true)
            }
        case .photo(let jpeg, let caption, let ref):
            model.go(to: ref)
            glasses.show(GlassesCard(title: confirmation.bot, body: "Sending the photo…"))
            let failed = await workspace.send(caption, photo: Photo(jpeg: jpeg, name: "Glasses.jpg"), to: ref)
            guard live else { return }
            if let failed {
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
        release()
    }

    // MARK: - The glasses

    /// A pinch, a button, a picked option.
    func input(_ input: GlassesInput) {
        switch input {
        case .option(let index):
            // Listening: the display's buttons aren't there.
            guard !listening else { return }
            if pending != nil {
                guard showingConfirmation else { return restoreDisplay() }
                if index == 0 { Task { await confirm() } } else { cancelPending() }
            } else if let ask = presented, stillOpen(ask) {
                switch ask.kind {
                case .question: choose(.option(index), for: ask)
                case .approval(let approval):
                    // The display's buttons: Approve and Deny, or Deny alone.
                    let approve = approval.approvableHere && index == 0
                    choose(approve ? .approve : .deny, for: ask)
                }
            } else {
                // The ask was answered or dismissed elsewhere: its buttons go.
                restoreDisplay()
            }
        case .select:
            // While listening a pinch finishes the utterance. On a display a pinch presses the focused button, which
            // arrives as `.option`; buttons of an ask closed elsewhere are cleared. Without buttons, a pinch confirms
            // what the glasses show waiting, else talks.
            if listening { return talk() }
            if glasses.hasDisplay, glasses.shown?.options.isEmpty == false {
                if pending == nil, presented.map(stillOpen) != true { restoreDisplay() }
                return
            }
            if pending != nil {
                if showingConfirmation { Task { await confirm() } } else { restoreDisplay() }
            } else {
                talk()
            }
        case .back:
            if pending != nil { cancelPending() } else if listening { cancelListening() }
        case .action:
            talk()
        }
    }

    /// What the display showed before listening: the confirmation waiting, else the ask still waiting, else nothing
    /// new.
    private func restoreDisplay() {
        if let pending {
            glasses.show(Self.card(for: pending))
        } else if let ask = currentAsk, let bot = workspace?.bot(ask.project) {
            presented = ask
            glasses.show(Self.card(for: ask, from: bot))
        } else {
            presented = nil
            glasses.show(GlassesCard(title: current?.title ?? "fleetd", body: "Pinch to talk"))
        }
    }

    /// The chat's asks changed (answered or dismissed, here or elsewhere): a closed one leaves the display.
    func asksChanged() {
        guard let presented, !stillOpen(presented), pending == nil, !listening, !busy else { return }
        restoreDisplay()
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
    /// While the person talks, decides or waits on a photo, it is held, and comes once they're done.
    func announce(_ message: ChatMessage, from bot: Bot) {
        guard live else { return }
        guard pending == nil, !listening, !busy else {
            held.append((bot.ref, message.messageId))
            return
        }
        let me = workspace?.me
        if let ask = OpenAsks.find(in: [message]).first(where: { $0.isFor(me) }) {
            present(ask, from: bot, speak: true)
            return
        }
        guard bot.ref == model.activeBot else { return }
        let card = Self.card(for: message, from: bot)
        guard !card.body.isEmpty else { return }
        voice.speak(card.body)
        presented = nil
        glasses.show(card)
    }

    /// Says and shows what came while the person was busy, once they aren't. Nothing is said from the copy that came:
    /// each bot's asks are read again from the workspace, so one answered or dismissed meanwhile, here or elsewhere,
    /// stays quiet; a reply is said only while its chat is still on screen.
    private func release() {
        guard live, pending == nil, !listening, !busy, !held.isEmpty, let workspace else { return }
        let messages = held
        held = []
        Task {
            var asks: [OpenAsk] = []
            for ref in Set(messages.map(\.ref)) {
                let ids = Set(messages.filter { $0.ref == ref }.map(\.messageId))
                asks += (await workspace.readOpenAsks(ref) ?? []).filter { ids.contains($0.messageId) && $0.isFor(workspace.me) }
            }
            guard live else { return }
            // Busy again meanwhile: they wait for the next time.
            guard pending == nil, !listening, !busy else {
                held = messages + held
                return
            }
            for (ref, id) in messages where ref == model.activeBot {
                guard let message = workspace.chats[ref]?.messages.first(where: { $0.messageId == id }), OpenAsks.find(in: [message]).isEmpty, let bot = workspace.bot(ref) else { continue }
                announce(message, from: bot)
            }
            if let ask = asks.last, let bot = workspace.bot(ask.project) { present(ask, from: bot, speak: true) }
        }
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
