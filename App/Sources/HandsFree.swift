import FleetdKit
import Foundation
import GlassesKit
import Observation
import VoiceKit

/// The hands-free loop, glasses first: the person talks (a Neural Band pinch or the glasses' button, the phone's mic,
/// a headset's button), the words become an intent, and the intent acts on the current or named bot. Leads' replies
/// and asks come back spoken and on the display, where the wearer can also open the bots and read (`Screens`).
///
/// Plain messages go at once. Anything that answers an ask, any photo, a code by itself, and anything said while a
/// sign-in, a code or an import is known to be open waits for one confirmation on the glasses (a pinch) or the phone
/// first, so a word the recognizer got wrong can't approve a deploy or send a picture. A code by itself isn't sent at
/// all while one of those is open. A pinch says which screen it was on, and does nothing once the display has moved on
/// to another.
///
/// What waits on the person is never kept: it is worked out afresh from the workspace's live state (`WaitingOnMe`)
/// whenever the person is free and whenever that state changes, and so is the screen shown (`render`).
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
            /// Words for a lead with something waiting, or maybe waiting: a message answers a question, and may be meant
            /// for a request, so it goes only after a yes, and only while what waits is what the person was asked about.
            /// Or a code by itself, whatever waits.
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
        /// The sign-ins, codes and imports open there: a message answers none, but may be meant for one.
        let requests: Set<String>
        let unknown: Bool
        /// While unknown, the bot's messages as they were: a message since (a new question, maybe) changes what's
        /// answered even before the read catches up.
        let revision: Int?

        var isEmpty: Bool { questions.isEmpty && requests.isEmpty && !unknown }

        /// Whether a yes to this is one to what waits `now`: a request closed since, or a read come back with nothing
        /// new, changes nothing.
        func covers(_ now: Answered) -> Bool {
            now.questions == questions && now.requests.isSubset(of: requests) && (!now.unknown || (unknown && now.revision == revision))
        }
    }

    /// Something being done or just done, on the display for a moment: "Sent" with the words.
    struct Moment: Equatable {
        let id = UUID()
        let bot: String?
        let heading: String
        let words: String
        var working = false
        var failed = false
    }

    /// Where the display is under whatever holds it for now (listening, a confirmation, a moment).
    private enum Place: Equatable {
        case home
        /// A bot's reply: the one being read, or its latest.
        case bot(ProjectRef, reply: String?, page: Int)
        case ask(OpenAsk, page: Int)
        /// The exact command of an approval.
        case command(OpenAsk, page: Int)

        var ask: OpenAsk? {
            switch self {
            case .ask(let ask, _), .command(let ask, _): ask
            case .home, .bot: nil
            }
        }

        var bot: ProjectRef? {
            if case .bot(let ref, _, _) = self { return ref }
            return ask?.project
        }
    }

    /// What may take the display from the place it is at.
    private enum Yields {
        /// Whatever waits on the person.
        case toAny
        /// An ask they haven't heard of: they opened this place themselves.
        case toNew
        /// Nothing: a reply being read, or the wearer moving about.
        case toNothing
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
    @ObservationIgnored private var place = Place.home
    @ObservationIgnored private var yields = Yields.toAny
    @ObservationIgnored private var stay: Task<Void, Never>?
    /// The wearer pressed something a moment ago: replies wait too.
    @ObservationIgnored private var browsing = false
    /// A bot opened while its asks aren't known yet: the first of them shows once they are.
    @ObservationIgnored private var opening: ProjectRef?
    /// The asks the wearer went back from, or answered: they show again only when opened.
    @ObservationIgnored private var setAside: Set<String> = []
    @ObservationIgnored private var moment: Moment?
    @ObservationIgnored private var momentEnd: Task<Void, Never>?
    @ObservationIgnored private var momentPage = 0
    /// The confirmation's page, and its command's while that is being read.
    @ObservationIgnored private var confirmPage = 0
    @ObservationIgnored private var confirmCommand: Int?
    /// The last time the display was sent a screen, and the update waiting for its turn.
    @ObservationIgnored private var sentAt = ContinuousClock.now
    @ObservationIgnored private var update: Task<Void, Never>?
    /// The bot on the display as the wearer began to talk: who the words are for, when they name no one.
    @ObservationIgnored private var addressee: ProjectRef?
    /// The asks already said aloud this session: each is said once.
    @ObservationIgnored private var announced: Set<String> = []
    /// Bots' asks read from the hub, each at the chat state it was read at, and the reads on their way.
    @ObservationIgnored private var reads: [ProjectRef: WaitingOnMe.Read] = [:]
    @ObservationIgnored private var reading: Set<ProjectRef> = []
    /// The replies in the chat on screen that came while the person was busy, in order: said once they're free, if
    /// still there.
    @ObservationIgnored private var unheard: [(ref: ProjectRef, messageId: String)] = []
    /// The ask on the display as the person began to talk, else the first in what waits: a spoken answer is for it, not
    /// for one that took its place meanwhile.
    @ObservationIgnored private var heardFor: OpenAsk?
    /// The sign-ins, codes and imports open as the person began to talk: what they say may be meant for one, though it
    /// closes meanwhile.
    @ObservationIgnored private var heardBeside: [ChatMessage] = []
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
        refresh()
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
        announced = []
        reads = [:]
        reading = []
        unheard = []
        for task in [stay, momentEnd, update] { task?.cancel() }
        heardFor = nil
        heardBeside = []
        outcomeClear?.cancel()
        outcome = nil
        voice.forget()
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
                if let said { await heard(said) }
            } catch {
                guard !Task.isCancelled, live else { return }
                end()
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
        refresh()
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
        // The ask waiting now, though a reply may hold the display: the phone shows it, and an answer still waits for a
        // confirmation that names it, so "Option two" never goes to the lead as a plain message.
        let onDisplay = glasses.hasDisplay && glasses.status.isConnected ? place : .home
        heardFor = onDisplay.ask ?? currentAsk
        addressee = onDisplay.bot
        heardBeside = waiting.requests
        listening = true
        partial = ""
        outcome = nil
        clearMoment()
        release()
        render()
    }

    private func hearing(_ words: String) {
        partial = words
        render()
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
        let addressee = addressee
        self.addressee = nil
        let beside = heardBeside
        heardBeside = []
        // The ask the person saw as they began, as it is now: `nil` once it no longer waits (or isn't known to).
        let bound = heardFor
        heardFor = nil
        let now = waiting
        let ask = bound.flatMap { bound in now.asks.first { $0.id == bound.id } }
        let context = VoiceContext(bots: bots.map(\.title), pendingAsk: bound.map(Self.pending))
        guard let intent = CommandParser.parse(said, context: context) else { return }
        switch intent {
        case .send(let text, let name):
            guard let bot = target(named: name, addressee) else { return }
            await check(bot)
            guard live else { return }
            let now = waiting
            model.go(to: bot.ref)
            if refuses(text, to: bot.ref, named: bot.title, now, beside: beside) { return }
            // Any message to a lead answers the question it has waiting: so it needs a yes, like any other answer, and
            // an option misheard or said loosely ("run one") can't close the question by accident. So do words said
            // beside a sign-in, a code or an import: they may be meant for it. And a code always does, as it may be
            // meant for a request this phone never knew of.
            let answering = answered(by: bot.ref, now, beside: beside)
            if !answering.isEmpty || isCode(text) {
                return requestConfirmation(messageConfirmation(text, to: bot.ref, bot: bot.title, answering: answering))
            }
            // A reply quicker than the send's own result comes after "Sent", not under it.
            await send(text, to: bot.ref, named: bot.title)
        case .switchBot(let name):
            guard let bot = target(named: name, addressee) else { return }
            note("Talking to \(bot.title)")
            voice.say("Talking to \(bot.title).")
            open(bot.ref)
        case .answer(let answer):
            guard let bound else { return }
            guard let ask else {
                let why = now.checking.contains(bound.project) ? "Still checking that one: try again in a moment." : "That was already answered."
                return report(why, speak: true)
            }
            choose(answer, for: ask)
        case .noSuchOption(let number):
            report("There is no option \(number).", speak: true)
        case .snapshot(let caption, let name):
            guard let bot = target(named: name, addressee) else { return }
            if let caption, refuses(caption, to: bot.ref, named: bot.title, now, beside: beside) { return }
            await snapshot(caption: caption, for: bot)
        case .repeatLast:
            if !voice.repeatLast() { report("Nothing to repeat yet.", speak: true) }
        case .status:
            let line = Self.status(of: bots)
            note(line)
            voice.say(line)
            place = .home
            hold(.seconds(8), then: .toAny)
        case .cancel:
            voice.hush()
        }
    }

    private func isCode(_ said: String) -> Bool { SpokenCode.isAll(said, bots: bots.map(\.title)) }

    /// A code by itself goes nowhere while a sign-in, a code or an import is known open at the bot, or was as the person
    /// began to talk (`beside`): it may be the secret itself. They hear where it belongs, and it isn't shown. Whether so.
    private func refuses(_ said: String, to ref: ProjectRef, named bot: String, _ now: WaitingOnMe, beside: [ChatMessage] = []) -> Bool {
        guard isCode(said) else { return false }
        func last(_ requests: [ChatMessage]) -> Handoff? { requests.last { $0.projectRef == ref }?.handoff }
        // While what waits is being read again, the one open as they began may well still be.
        if let open = last(now.requests) ?? (now.unread.contains(ref) ? last(beside) : nil) {
            report("Not sent. Finish this in the fleetd app first: \(open.title).", speak: true, on: bot)
        } else if let closed = last(beside) {
            report("Not sent. This just closed: \(closed.title).", speak: true, on: bot)
        } else {
            return false
        }
        return true
    }

    /// Sends words that answer nothing, or that the person said yes to.
    @discardableResult
    private func send(_ text: String, to ref: ProjectRef, named bot: String) async -> Bool {
        guard let workspace else { return false }
        busy = true
        show(Moment(bot: bot, heading: "Sending", words: text, working: true))
        let failed = await workspace.send(text, to: ref)
        busy = false
        guard live else { return false }
        if let failed {
            report(failed, speak: true, on: bot)
            return false
        }
        note("Sent to \(bot)")
        done("Sent", text, to: bot)
        return true
    }

    /// The bot a command is for: the one named, else the one on the display they spoke at, else the chat on screen.
    /// Says why when there is none.
    private func target(named name: String?, _ addressee: ProjectRef?) -> Bot? {
        if let name {
            if let bot = bots.first(where: { $0.title == name }) { return bot }
            report("There's no bot called \(name).", speak: true)
            return nil
        }
        if let bot = unnamed(addressee) { return bot }
        report("Say who it's for: “tell inventory …”", speak: true)
        return nil
    }

    private func unnamed(_ addressee: ProjectRef?) -> Bot? {
        addressee.flatMap { workspace?.bot($0) } ?? current ?? (bots.count == 1 ? bots[0] : nil)
    }

    // MARK: - Asks

    /// What waits on the person now, from the workspace as it is.
    private var waiting: WaitingOnMe {
        WaitingOnMe.derive(bots: bots, chats: workspace?.chats ?? [:], reads: reads, revisions: workspace?.revisions ?? [:], me: workspace?.me, watched: model.activeBot)
    }

    /// The ask the person answers by voice when the display shows none.
    private var currentAsk: OpenAsk? { waiting.top }

    private static func pending(_ ask: OpenAsk) -> PendingAsk {
        switch ask.kind {
        case .question(let options): .choice(options)
        case .approval: .approval
        }
    }

    private func answered(by ref: ProjectRef, _ now: WaitingOnMe, beside: [ChatMessage] = []) -> Answered {
        let questions = now.asks.filter { ask in
            guard ask.project == ref, case .question = ask.kind else { return false }
            return true
        }
        let unknown = now.checking.contains(ref) || now.unread.contains(ref)
        let inWords = now.inWords.filter { $0.projectRef == ref }
        return Answered(questions: Set(questions.map(\.id) + inWords.map(\.id)), requests: Set((now.requests + beside).filter { $0.projectRef == ref }.map(\.id)), unknown: unknown, revision: unknown ? workspace?.revisions[ref, default: 0] : nil)
    }

    private func messageConfirmation(_ text: String, to ref: ProjectRef, bot: String, answering: Answered) -> Confirmation {
        let count = answering.questions.count
        var lines = ["“\(text)”"]
        if count > 0 {
            lines.append(count == 1 ? "This answers its question." : "This answers its \(count) questions.")
        } else if answering.unknown {
            lines.append("It may have a question waiting: this would answer it.")
        }
        if !answering.requests.isEmpty { lines.append("This doesn't answer its request.") }
        return Confirmation(question: "Send as a message to \(bot)?", detail: lines.joined(separator: "\n"), image: nil, action: .message(text, to: ref, answering: answering), bot: bot)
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
        show(Moment(bot: bot.title, heading: "Taking a photo", words: caption ?? "", working: true))
        let photo: Data?
        do {
            photo = try await glasses.capturePhoto()
            busy = false
        } catch {
            busy = false
            guard live else { return }
            return report(error.localizedDescription, speak: true, on: bot.title)
        }
        guard live else { return }
        guard let photo else { return clearMoment() }
        requestConfirmation(Confirmation(question: "Send to \(bot.title)?", detail: caption ?? "No caption", image: photo, action: .photo(photo, caption: caption ?? "", to: bot.ref), bot: bot.title))
    }

    // MARK: - Confirming

    private func requestConfirmation(_ confirmation: Confirmation) {
        pending = confirmation
        confirmPage = 0
        confirmCommand = nil
        clearMoment()
        render()
        // A pinch confirms only what the display shows whole: with more pages to read, saying yes is the quick way.
        let byPinch = glasses.status.isConnected && (!glasses.hasDisplay || screen.pressable.contains("confirm"))
        voice.say("\(confirmation.question) \(byPinch ? "Pinch" : "Say yes") to confirm.")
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
            show(Moment(bot: confirmation.bot, heading: "Sending", words: option, working: true))
            do {
                try await workspace.answer(ask, with: option)
                guard live else { return }
                setAside.insert(ask.id)
                let done = option == "Approve" ? "Approved" : option == "Deny" ? "Denied" : "Answered “\(option)”"
                note("\(done) on \(confirmation.bot)")
                switch ask.kind {
                case .question: self.done("Answered", option, to: confirmation.bot)
                case .approval(let approval): self.done(done, approval.title, to: confirmation.bot)
                }
                voice.say("\(done).")
            } catch {
                guard live else { return }
                report(error.message, speak: true, on: confirmation.bot)
            }
        case .photo(let jpeg, let caption, let ref):
            model.go(to: ref)
            show(Moment(bot: confirmation.bot, heading: "Sending", words: "Photo", working: true))
            let failed = await workspace.send(caption, photo: Photo(jpeg: jpeg, name: "Glasses.jpg"), to: ref)
            guard live else { return }
            if let failed {
                report(failed, speak: true, on: confirmation.bot)
            } else {
                note("Photo sent to \(confirmation.bot)")
                done("Sent", "Photo", to: confirmation.bot)
                voice.say("Sent.")
            }
        case .message(let text, let ref, let answering):
            // A question or a request come, or found, since the person was asked: they say yes to what waits now.
            if let bot = workspace.bot(ref) { await check(bot) }
            guard live else { return }
            let waiting = waiting
            if refuses(text, to: ref, named: confirmation.bot, waiting) { return }
            let now = answered(by: ref, waiting)
            if !now.isEmpty, !answering.covers(now) {
                return requestConfirmation(messageConfirmation(text, to: ref, bot: confirmation.bot, answering: now))
            }
            model.go(to: ref)
            if await send(text, to: ref, named: confirmation.bot) { setAside.formUnion(now.questions) }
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
        refresh()
    }

    // MARK: - The glasses

    /// A pinch on the display, a button, a gesture on glasses without a display.
    func input(_ input: GlassesInput) {
        switch input {
        case .press(let control, let screen):
            // A pinch is for the screen it was made on: once another is up, it does nothing.
            guard let shown = glasses.shown, shown.id == screen, shown.pressable.contains(control) else { return }
            press(control)
        case .select:
            // A display takes its own pinches (`.press`). Without one, a pinch finishes the utterance, says yes to what
            // was just asked aloud, or talks.
            guard !glasses.hasDisplay else { return }
            if !listening, pending != nil { Task { await confirm() } } else { talk() }
        case .back:
            if pending != nil { cancelPending() } else if listening { cancelListening() }
        case .action:
            talk()
        }
    }

    private func press(_ control: String) {
        if listening { return control == "done" ? talk() : cancelListening() }
        if control == "talk" { return talk() }
        if let pending { return press(control, confirming: pending) }
        if let moment, control == "next" || control == "back" {
            // Why something failed is read on; each page has its time.
            show(moment, page: momentPage + (control == "next" ? 1 : -1), for: .seconds(20))
            return
        }
        clearMoment()
        // What they are doing holds the display for a while, and gives way to Home once they've clearly looked away.
        defer {
            hold(.seconds(20), then: place == .home ? .toAny : .toNew, browsing: true)
            refresh()
        }
        switch (control, place) {
        case ("next", .bot(let ref, let reply, let page)):
            // The reply being read stays, though a newer one comes.
            let log = workspace?.chats[ref]
            place = .bot(ref, reply: Screens.reply(in: log, id: reply)?.id, page: page + 1)
        case ("next", .ask(let ask, let page)): place = .ask(ask, page: page + 1)
        case ("next", .command(let ask, let page)): place = .command(ask, page: page + 1)
        case ("back", .bot(let ref, let reply, let page)) where page > 0: place = .bot(ref, reply: reply, page: page - 1)
        case ("back", .ask(let ask, let page)) where page > 0: place = .ask(ask, page: page - 1)
        case ("back", .command(let ask, let page)): place = page > 0 ? .command(ask, page: page - 1) : .ask(ask, page: 0)
        case ("command", .ask(let ask, _)): place = .command(ask, page: 0)
        case ("approve", .ask(let ask, _)): choose(.approve, for: ask)
        case ("deny", .ask(let ask, _)): choose(.deny, for: ask)
        case (_, .ask(let ask, _)) where control.hasPrefix("option."):
            if let index = Int(control.dropFirst("option.".count)) { choose(.option(index), for: ask) }
        case ("home", _), ("back", _):
            if let ask = place.ask { setAside.insert(ask.id) }
            place = .home
        default:
            if let bot = bots.first(where: { Screens.open($0.ref) == control }) { open(bot.ref) }
        }
    }

    private func press(_ control: String, confirming pending: Confirmation) {
        switch control {
        case "confirm":
            Task { await confirm() }
            return
        case "cancel": return cancelPending()
        case "command": confirmCommand = 0
        case "next": if let page = confirmCommand { confirmCommand = page + 1 } else { confirmPage += 1 }
        case "back": if let page = confirmCommand { confirmCommand = page > 0 ? page - 1 : nil } else { confirmPage = max(0, confirmPage - 1) }
        default: break
        }
        render()
    }

    /// Opens a bot, on the display and as the one spoken to: what it waits for, else its latest reply.
    private func open(_ ref: ProjectRef) {
        model.go(to: ref)
        // The phone may be in a pocket, its chat not on screen: read it here.
        if let workspace { Task { await workspace.open(ref) } }
        place = .bot(ref, reply: nil, page: 0)
        opening = ref
        let asks = waiting.asks.filter { $0.project == ref }.map(\.id)
        if setAside.isSuperset(of: asks) { setAside.subtract(asks) }
        hold(.seconds(20), then: .toNew, browsing: true)
    }

    /// The screen for where things are now.
    private var screen: GlassesScreen {
        guard let workspace else { return Screens.start(paired: false) }
        if listening { return Screens.listening(to: unnamed(addressee)?.title, words: partial) }
        if let pending {
            if let page = confirmCommand, case .answer(let ask, _) = pending.action, case .approval(let approval) = ask.kind, let command = approval.command {
                return Screens.command(command, id: "\(pending.id)", bot: pending.bot, page: page)
            }
            return Screens.confirm(pending, page: confirmPage)
        }
        if let moment { return Screens.moment(moment, page: momentPage) }
        switch place {
        case .bot(let ref, let reply, let page):
            guard let bot = workspace.bot(ref) else { break }
            return Screens.bot(bot, reply: Screens.reply(in: workspace.chats[ref], id: reply), log: workspace.chats[ref], page: page)
        case .ask(let ask, let page):
            guard let bot = workspace.bot(ask.project) else { break }
            return Screens.ask(ask, from: bot, page: page)
        case .command(let ask, let page):
            guard let bot = workspace.bot(ask.project), case .approval(let approval) = ask.kind, let command = approval.command else { break }
            return Screens.command(command, id: ask.id, bot: bot.title, page: page)
        case .home: break
        }
        guard workspace.loaded else { return Screens.start(paired: true) }
        return Screens.home(bots: bots, waiting: waiting, current: unnamed(nil), offline: workspace.phase != .live)
    }

    /// Puts the screen for now on the display. Each send redraws it all and moves the highlight back to the start, so
    /// a screen that only updates itself does it now and then: words each second, the rest more slowly.
    private func render() {
        guard live else { return }
        update?.cancel()
        let screen = screen
        guard screen != glasses.shown else { return }
        if screen.id == glasses.shown?.id {
            let turn = sentAt + (listening ? .seconds(1) : .seconds(8))
            if ContinuousClock.now < turn {
                update = Task {
                    try? await Task.sleep(until: turn)
                    if !Task.isCancelled { render() }
                }
                return
            }
        }
        sentAt = .now
        glasses.show(screen)
    }

    /// Keeps the place on the display a while. Two minutes after that nobody is looking: it goes Home.
    private func hold(_ time: Duration, then after: Yields, browsing: Bool = false) {
        stay?.cancel()
        yields = .toNothing
        self.browsing = browsing
        stay = Task {
            try? await Task.sleep(for: time)
            guard !Task.isCancelled, live else { return }
            yields = after
            self.browsing = false
            refresh()
            try? await Task.sleep(for: .seconds(120))
            guard !Task.isCancelled, live else { return }
            release()
            if case .ask = place {} else { place = .home }
            refresh()
        }
    }

    private func release() {
        stay?.cancel()
        yields = .toAny
        browsing = false
    }

    /// Shows something being done, or done, over the place the display is at.
    private func show(_ moment: Moment, page: Int = 0, for time: Duration? = nil) {
        clearMoment()
        self.moment = moment
        momentPage = page
        render()
        guard let time else { return }
        momentEnd = Task {
            try? await Task.sleep(for: time)
            guard !Task.isCancelled, live else { return }
            self.moment = nil
            refresh()
        }
    }

    private func clearMoment() {
        momentEnd?.cancel()
        moment = nil
    }

    /// Done: said for a moment, then the display goes on to what waits, or Home.
    private func done(_ heading: String, _ words: String, to bot: String) {
        place = .home
        release()
        show(Moment(bot: bot, heading: heading, words: words), for: .seconds(2.5))
    }

    /// A chat came on screen on the phone: what waits there goes on the display, unless a reply or the wearer holds it.
    func entered(_ ref: ProjectRef) {
        if place.bot != ref { opening = ref }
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

    /// Reads the asks of bots that wait on the person but whose asks aren't known at their chat state now, once at each
    /// state: one that failed waits for the connection to come back.
    private func read(_ refs: [ProjectRef]) {
        guard let workspace else { return }
        for ref in refs where !reading.contains(ref) {
            let state = workspace.bot(ref)?.chat
            let revision = workspace.revisions[ref, default: 0]
            if let done = reads[ref], done.state == state, done.revision == revision { continue }
            reading.insert(ref)
            Task {
                let messages = await workspace.readWaiting(ref)
                guard live else { return }
                reading.remove(ref)
                keep(messages, of: ref, state: state, revision: revision)
                refresh()
                // Whose they are is asked again too, if that failed.
                if workspace.me == nil { await workspace.readMe() }
            }
        }
    }

    /// What was read, at the state and revision from before the read: a change during it leaves it out of date. The
    /// requests known before stay when it failed.
    private func keep(_ messages: [ChatMessage]?, of ref: ProjectRef, state: ProjectChatState?, revision: Int) {
        // One begun earlier and finished later says nothing new.
        if let newer = reads[ref], newer.revision > revision { return }
        reads[ref] = messages.map { WaitingOnMe.Read(state: state, revision: revision, messages: $0) }
            ?? WaitingOnMe.Read(state: state, revision: revision, asks: nil, requests: reads[ref]?.requests ?? [])
    }

    /// Before words go to a bot whose sign-ins, codes and imports aren't known for sure, they are read: what was said
    /// may be meant for one. Read again when something is written there meanwhile; a failed read leaves it unknown.
    private func check(_ bot: Bot) async {
        guard let workspace, waiting.unread.contains(bot.ref) else { return }
        let wasBusy = busy
        busy = true
        defer { busy = wasBusy }
        show(Moment(bot: bot.title, heading: "Checking", words: "", working: true))
        for _ in 0..<3 where waiting.unread.contains(bot.ref) {
            let state = workspace.bot(bot.ref)?.chat
            let revision = workspace.revisions[bot.ref, default: 0]
            let messages = await workspace.readWaiting(bot.ref)
            guard live else { return }
            keep(messages, of: bot.ref, state: state, revision: revision)
            if messages == nil { return }
        }
    }

    /// Moves the display on, when the person is free: to the replies that came while they were busy, else to the first
    /// ask waiting, said aloud the first time. An ask on the display stays until it is answered or a new one comes; a
    /// place that holds the display (`hold`) stays for its time.
    private func refresh() {
        guard live else { return }
        defer { render() }
        guard let workspace else { return }
        let now = waiting
        // A request known somewhere is kept up to date, so what closes it as the person talks is noticed.
        read(now.checking + now.unread.filter { ref in now.requests.contains { $0.projectRef == ref } })
        guard pending == nil, !listening, !busy else { return }
        if !browsing {
            let replies = unheard
            unheard = []
            var said = false
            for reply in replies where reply.ref == model.activeBot {
                if let bot = workspace.bot(reply.ref), let message = workspace.chats[reply.ref]?.messages.first(where: { $0.messageId == reply.messageId }) {
                    said = say(message, from: bot) || said
                }
            }
            if said { return }
        }
        guard moment == nil else { return }
        // The ask on the display is over: answered, here or elsewhere. One being read again stays meanwhile.
        if let ask = place.ask, !now.asks.contains(where: { $0.id == ask.id }), !now.checking.contains(ask.project) {
            place = .home
            if !browsing { release() }
        }
        if let ref = opening, browsing || yields != .toNothing, !now.checking.contains(ref) {
            opening = nil
            if let ask = now.asks.first(where: { $0.project == ref && !setAside.contains($0.id) }) {
                place = .ask(ask, page: 0)
            } else if place == .bot(ref, reply: nil, page: 0), let question = now.inWords.first(where: { $0.projectRef == ref }) {
                // Asked in words: its question, though it said more since.
                place = .bot(ref, reply: question.id, page: 0)
            }
        }
        if yields != .toNothing, let top = now.asks.first(where: { !setAside.contains($0.id) }), top.id != place.ask?.id {
            if !announced.contains(top.id) || (yields == .toAny && place.ask == nil) { place = .ask(top, page: 0) }
        }
        if let ask = place.ask, announced.insert(ask.id).inserted, let bot = workspace.bot(ask.project) {
            voice.say(Self.spoken(ask, from: bot))
        }
    }

    // MARK: - From the leads

    /// A lead's message arrived live. A reply in the chat on screen is said and shown, or once the person is free if
    /// they're busy or reading something else. Asks aren't taken from it: they come from what waits (`refresh`), which
    /// the message changed.
    func announce(_ message: ChatMessage, from bot: Bot) {
        guard live, bot.ref == model.activeBot, OpenAsks.find(in: [message]).isEmpty else { return }
        let awaited = place == .bot(bot.ref, reply: nil, page: 0)
        guard pending == nil, !listening, !busy, !browsing || awaited else {
            unheard.append((bot.ref, message.messageId))
            return
        }
        if say(message, from: bot) { render() }
    }

    /// Says a reply and shows it, long enough to read its first page. `false` when it has no words.
    private func say(_ message: ChatMessage, from bot: Bot) -> Bool {
        let words = message.bubbles.compactMap { bubble in
            if case .words(let words, _) = bubble { words } else { nil }
        }
        let spoken = Self.glanceable(words.joined(separator: "\n\n"))
        guard !spoken.isEmpty else { return false }
        voice.speak(spoken)
        clearMoment()
        place = .bot(bot.ref, reply: message.messageId, page: 0)
        hold(.seconds(max(6, min(20, spoken.count / 12))), then: .toAny)
        return true
    }

    /// The first lines of a reply, without Markdown's marks: enough to say aloud. The display has the rest.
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

    private func report(_ problem: String, speak: Bool, on bot: String? = nil) {
        note(problem)
        if speak { voice.say(problem) }
        let moment = Moment(bot: bot, heading: "Not done", words: problem, failed: true)
        let isLong = Screens.moment(moment, page: 0).pressable.contains("next")
        show(moment, for: .seconds(isLong ? 20 : 6))
    }
}
