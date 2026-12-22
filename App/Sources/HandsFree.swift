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
/// What waits on the person is never kept: the display's ask is worked out afresh from the workspace's live state
/// (`WaitingOnMe`) whenever the person is free and whenever that state changes, and a pinch or a spoken answer acts on
/// that same view.
///
/// One per paired workspace: everything heard, waiting or shown belongs to it. Pairing another or unpairing closes it
/// and starts a new one; whatever of a closed one finishes later (a photo, a send, a transcript) drops itself.
@MainActor @Observable
final class HandsFree {
    /// Something waiting for the person's yes before it goes.
    struct Confirmation: Identifiable, Equatable {
        enum Action: Equatable {
            case answer(OpenAsk, option: String)
            case photo(Data, caption: String, to: ProjectRef)
            /// Words for a lead with a question waiting, or maybe waiting: a message answers it, so it goes only after
            /// a yes, and only while what it answers is still what the person was asked about.
            case message(String, to: ProjectRef, answering: Answered)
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

    /// The questions a message to a bot would answer: those known waiting, and whether more may wait unseen (its asks
    /// are still being read, or the read failed). An approval isn't among them: a message doesn't decide it.
    struct Answered: Equatable {
        let questions: Set<String>
        let unknown: Bool
        /// While unknown, the bot's messages as they were: a message since (a new question, maybe) changes what's
        /// answered even before the read catches up.
        let revision: Int?

        var isEmpty: Bool { questions.isEmpty && !unknown }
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
    @ObservationIgnored private var outcomeClear: Task<Void, Never>?
    /// The card of what waits that the loop last put on the display (an ask, or a bot being checked): it changes only
    /// when what waits does.
    @ObservationIgnored private var waitingCard: GlassesCard?
    /// The asks already said aloud this session: each is said once.
    @ObservationIgnored private var announced: Set<String> = []
    /// Bots' asks read from the hub, each at the chat state it was read at, and the reads on their way.
    @ObservationIgnored private var reads: [ProjectRef: WaitingOnMe.Read] = [:]
    @ObservationIgnored private var reading: Set<ProjectRef> = []
    /// The replies in the chat on screen that came while the person was busy, in order: said once they're free, if
    /// still there.
    @ObservationIgnored private var unheard: [(ref: ProjectRef, messageId: String)] = []
    /// A reply just said keeps the display a while before what waits takes it: the reply, and the wait.
    @ObservationIgnored private var reply: GlassesCard?
    @ObservationIgnored private var replyHold: Task<Void, Never>?
    /// The ask first in what waits as the person began to talk: a spoken answer is for it, not for one that took its
    /// place meanwhile.
    @ObservationIgnored private var heardFor: OpenAsk?
    @ObservationIgnored private var wasLive = false
    /// False once the workspace changed: this loop's late results are dropped.
    @ObservationIgnored private var live = true

    /// The workspace this loop belongs to, `nil` while unpaired.
    private let workspace: Workspace?

    init(model: AppModel, workspace: Workspace?) {
        self.model = model
        self.workspace = workspace
        model.glasses.onInput = { [weak self] input in self?.input(input) }
        wasLive = workspace?.phase == .live
        watch()
    }

    /// The workspace changed: nothing heard, shown or waiting goes on, and the old one's last reply is forgotten.
    func close() {
        live = false
        listener?.cancel()
        if listening { voice.stopListening() }
        listening = false
        listener = nil
        partial = ""
        pending = nil
        waitingCard = nil
        announced = []
        reads = [:]
        reading = []
        unheard = []
        reply = nil
        replyHold?.cancel()
        replyHold = nil
        heardFor = nil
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
            refresh()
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
            refresh()
        }
    }

    private func begin() {
        // The ask waiting now, whatever the display shows (a reply held there, say): the phone shows it, and an answer
        // still waits for a confirmation that names it, so "Option two" never goes to the lead as a plain message.
        heardFor = currentAsk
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
        // The ask the person saw as they began, as it is now: `nil` once it no longer waits (or isn't known to).
        let bound = heardFor
        heardFor = nil
        let now = waiting
        let ask = bound.flatMap { bound in now.asks.first { $0.id == bound.id } }
        let context = VoiceContext(bots: bots.map(\.title), pendingAsk: bound.map(Self.pending))
        guard let intent = CommandParser.parse(said, context: context) else { return restoreDisplay() }
        switch intent {
        case .send(let text, let name):
            guard let bot = target(named: name) else { return }
            model.go(to: bot.ref)
            // Any message to a lead answers the question it has waiting: so it needs a yes, like any other answer, and
            // an option misheard or said loosely ("run one") can't close the question by accident.
            let answering = answered(by: bot.ref, now)
            if !answering.isEmpty {
                return requestConfirmation(messageConfirmation(text, to: bot.ref, bot: bot.title, answering: answering))
            }
            // A reply quicker than the send's own result comes after "Sent", not under it.
            busy = true
            let failed = await workspace.send(text, to: bot.ref)
            busy = false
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
            restoreDisplay()
        case .answer(let answer):
            guard let bound else { return restoreDisplay() }
            guard let ask else {
                let why = now.checking.contains(bound.project) ? "Still checking that one: try again in a moment." : "That was already answered."
                return report(why, speak: true)
            }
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

    /// What waits on the person now, from the workspace as it is.
    private var waiting: WaitingOnMe {
        WaitingOnMe.derive(bots: bots, chats: workspace?.chats ?? [:], reads: reads, revisions: workspace?.revisions ?? [:], me: workspace?.me, watched: model.activeBot)
    }

    /// The ask the person answers by voice: the one first in what waits, which the display shows.
    private var currentAsk: OpenAsk? { waiting.top }

    private static func pending(_ ask: OpenAsk) -> PendingAsk {
        switch ask.kind {
        case .question(let options): .choice(options)
        case .approval: .approval
        }
    }

    private func answered(by ref: ProjectRef, _ now: WaitingOnMe) -> Answered {
        let questions = now.asks.filter { ask in
            guard ask.project == ref, case .question = ask.kind else { return false }
            return true
        }
        let unknown = now.checking.contains(ref)
        return Answered(questions: Set(questions.map(\.id)), unknown: unknown, revision: unknown ? workspace?.revisions[ref, default: 0] : nil)
    }

    private func messageConfirmation(_ text: String, to ref: ProjectRef, bot: String, answering: Answered) -> Confirmation {
        let count = answering.questions.count
        let why = count == 0 ? "It may have a question waiting: this would answer it." : count == 1 ? "This answers its question." : "This answers its \(count) questions."
        return Confirmation(question: "Send as a message to \(bot)?", detail: "“\(text)”\n\(why)", image: nil, action: .message(text, to: ref, answering: answering), bot: bot)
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

    /// An ask on the display, its answers as buttons, with how many more wait after it.
    static func card(for ask: OpenAsk, from bot: Bot, more: Int = 0) -> GlassesCard {
        let more = more > 0 ? " · +\(more) more" : ""
        switch ask.kind {
        case .question(let options):
            return GlassesCard(title: bot.title + more, body: ask.question, options: options)
        case .approval(let approval):
            let what = [approval.title, approval.command].compactMap { $0 }.joined(separator: "\n")
            return GlassesCard(title: "\(bot.title) · approval\(more)", body: what, options: approval.approvableHere ? ["Approve", "Deny"] : ["Deny"])
        }
    }

    /// A bot waits on the person but its asks can't be read yet (loading, or offline): nothing to press until they are.
    static func checking(_ bot: Bot) -> GlassesCard {
        GlassesCard(title: bot.title, body: "Checking what waits on you…")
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
        glasses.show(GlassesCard(title: "Camera", body: "Taking a picture…"))
        let photo: Data?
        do {
            photo = try await glasses.capturePhoto()
            busy = false
        } catch {
            busy = false
            guard live else { return }
            restoreDisplay()
            return report(error.localizedDescription, speak: true)
        }
        guard live else { return }
        guard let photo else { return restoreDisplay() }
        requestConfirmation(Confirmation(question: "Send to \(bot.title)?", detail: caption ?? "No caption", image: photo, action: .photo(photo, caption: caption ?? "", to: bot.ref), bot: bot.title))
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
            refresh()
        }
        switch confirmation.action {
        case .answer(let ask, let option):
            // Only an ask still waiting, as known now: one answered or dismissed meanwhile, here or elsewhere, isn't.
            let now = waiting
            guard now.asks.contains(where: { $0.id == ask.id }) else {
                let why = now.checking.contains(ask.project) ? "Still checking that one: try again in a moment." : "That was already answered."
                return report(why, speak: true)
            }
            glasses.show(GlassesCard(title: confirmation.bot, body: "Sending “\(option)”…"))
            do {
                try await workspace.answer(ask, with: option)
                guard live else { return }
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
        case .message(let text, let ref, let answering):
            // A question come, or found, since the person was asked: they say yes to what it answers now.
            let now = answered(by: ref, waiting)
            if now != answering, !now.isEmpty {
                return requestConfirmation(messageConfirmation(text, to: ref, bot: confirmation.bot, answering: now))
            }
            model.go(to: ref)
            let failed = await workspace.send(text, to: ref)
            guard live else { return }
            if let failed {
                report(failed, speak: true)
            } else {
                note("Sent to \(confirmation.bot)")
                glasses.show(GlassesCard(title: confirmation.bot, body: "Sent: \(text)"))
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
            // Listening: the display's buttons aren't there.
            guard !listening else { return }
            if pending != nil {
                guard showingConfirmation else { return restoreDisplay() }
                if index == 0 { Task { await confirm() } } else { cancelPending() }
            } else if let ask = askShown {
                switch ask.kind {
                case .question: choose(.option(index), for: ask)
                case .approval(let approval):
                    // The display's buttons: Approve and Deny, or Deny alone.
                    let approve = approval.approvableHere && index == 0
                    choose(approve ? .approve : .deny, for: ask)
                }
            } else {
                // Buttons of an ask that no longer waits, or not first: the display catches up instead.
                restoreDisplay()
            }
        case .select:
            // While listening a pinch finishes the utterance. On a display a pinch presses the focused button, which
            // arrives as `.option`; buttons of an ask closed elsewhere are cleared. Without buttons, a pinch confirms
            // what the glasses show waiting, else talks.
            if listening { return talk() }
            if glasses.hasDisplay, glasses.shown?.options.isEmpty == false {
                if pending == nil, askShown == nil { restoreDisplay() }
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

    /// The ask whose buttons the display shows, if it is the one first in what waits now: what a pinch answers.
    private var askShown: OpenAsk? {
        let now = waiting
        guard let top = now.top, let bot = workspace?.bot(top.project), glasses.shown == Self.card(for: top, from: bot, more: now.more) else { return nil }
        return top
    }

    /// What the display shows when the person is free: the confirmation waiting, else what waits on them, else
    /// "Pinch to talk".
    private func restoreDisplay() {
        if let pending {
            glasses.show(Self.card(for: pending))
        } else {
            refresh(force: true)
        }
    }

    /// A chat came on screen: what waits there goes on the display, unless a reply or an outcome shows.
    func entered(_ ref: ProjectRef) {
        refresh()
    }

    // MARK: - What waits

    /// Follows the workspace: whenever its bots, chats or connection change, or another chat comes on screen, what
    /// waits is worked out again.
    private func watch() {
        guard live, let workspace else { return }
        withObservationTracking {
            _ = workspace.bots
            _ = workspace.chats
            _ = workspace.revisions
            _ = workspace.me
            _ = workspace.phase
            _ = model.activeBot
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self, self.live else { return }
                self.changed()
                self.watch()
            }
        }
    }

    private func changed() {
        let isLive = workspace?.phase == .live
        // Back online: every bot is read again, failed or not, as messages may have changed unseen while offline.
        if isLive, !wasLive { reads = [:] }
        wasLive = isLive
        refresh()
    }

    /// Reads the asks of bots that wait on the person but whose asks aren't known at their chat state now. One that
    /// failed at this state waits for the connection to come back.
    private func read(_ refs: [ProjectRef]) {
        guard let workspace else { return }
        for ref in refs where !reading.contains(ref) {
            let state = workspace.bot(ref)?.chat
            let revision = workspace.revisions[ref, default: 0]
            if let done = reads[ref], done.state == state, done.revision == revision, done.asks == nil { continue }
            reading.insert(ref)
            Task {
                let asks = await workspace.readOpenAsks(ref)
                guard live else { return }
                reading.remove(ref)
                // At the state and revision from before the read: a change during it leaves it out of date.
                reads[ref] = WaitingOnMe.Read(state: state, revision: revision, asks: asks)
                refresh()
            }
        }
    }

    /// Puts what waits on the person on the display, when they're free: the first ask with its answers (said aloud the
    /// first time), or a bot being checked, read-only. Replies heard while busy are said first, and a reply keeps the
    /// display a few seconds before what waits follows it. Unless `force`, it replaces only "Pinch to talk", its own
    /// earlier card or a reply that has had its time, or comes as an ask not said yet.
    private func refresh(force: Bool = false) {
        guard live, let workspace else { return }
        let now = waiting
        read(now.checking)
        guard pending == nil, !listening, !busy else { return }
        // Replies heard while busy go first, each in turn; what waits comes once the last has had its time.
        let replies = unheard
        unheard = []
        var said: GlassesCard?
        for reply in replies where reply.ref == model.activeBot {
            if let bot = workspace.bot(reply.ref), let message = workspace.chats[reply.ref]?.messages.first(where: { $0.messageId == reply.messageId }) {
                said = say(message, from: bot) ?? said
            }
        }
        if let said { return hold(said) }
        if force {
            replyHold?.cancel()
            replyHold = nil
        } else if replyHold != nil {
            return
        }
        var card: GlassesCard?
        var fresh = false
        if let top = now.top, let bot = workspace.bot(top.project) {
            card = Self.card(for: top, from: bot, more: now.more)
            fresh = announced.insert(top.id).inserted
            if fresh { voice.say(Self.spoken(top, from: bot)) }
        } else if let ref = now.checking.first, let bot = workspace.bot(ref) {
            card = Self.checking(bot)
        }
        let idle = GlassesCard(title: current?.title ?? "fleetd", body: "Pinch to talk")
        let mine = glasses.shown == nil || glasses.shown?.body == idle.body || (waitingCard != nil && glasses.shown == waitingCard)
        // A reply that has had its time gives way to what waits, but not to "Pinch to talk".
        let replyDone = reply != nil && glasses.shown == reply
        waitingCard = card
        if let card {
            if force || mine || fresh || replyDone { glasses.show(card) }
        } else if force || mine {
            glasses.show(idle)
        }
    }

    /// A reply is on the display: it stays there a few seconds before what waits may take its place.
    private func hold(_ card: GlassesCard) {
        reply = card
        replyHold?.cancel()
        replyHold = Task {
            try? await Task.sleep(for: .seconds(6))
            guard !Task.isCancelled, live else { return }
            replyHold = nil
            refresh()
        }
    }

    // MARK: - From the leads

    /// A lead's message arrived live. A reply in the chat on screen is said and shown, or once the person is free if
    /// they're busy. Asks aren't taken from it: they come from what waits (`refresh`), which the message changed.
    func announce(_ message: ChatMessage, from bot: Bot) {
        guard live, bot.ref == model.activeBot, OpenAsks.find(in: [message]).isEmpty else { return }
        guard pending == nil, !listening, !busy else {
            unheard.append((bot.ref, message.messageId))
            return
        }
        if let card = say(message, from: bot) { hold(card) }
    }

    /// Says a reply and shows it: the card shown, `nil` when it has no words.
    private func say(_ message: ChatMessage, from bot: Bot) -> GlassesCard? {
        let card = Self.card(for: message, from: bot)
        guard !card.body.isEmpty else { return nil }
        voice.speak(card.body)
        glasses.show(card)
        return card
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
