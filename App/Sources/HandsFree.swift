import FleetdKit
import Foundation
import GlassesKit
import Observation
import VoiceKit

/// The hands-free loop, glasses first: the person talks (a Neural Band pinch or the glasses' button, the phone's mic,
/// a headset's button), the words become an intent, and the intent acts on the current or named bot. Leads' replies
/// and asks come back spoken and on the display, where the wearer can also open the bots and read (`Screens`).
///
/// Talking to a bot is one screen that stays (`Conversation`): the words as they are said, sent, the lead at work, then
/// its reply as it is written, each sentence said aloud as soon as it is whole. What another bot says meanwhile only
/// marks it.
///
/// Plain messages go at once. Anything that answers an ask, any photo, a message with numbers in it, and anything
/// said to a bot known to wait for a sign-in, a code or an import waits for one confirmation on the glasses (a pinch) or
/// the phone first, so a word the recognizer got wrong can't approve a deploy or send a picture. A pinch says which
/// screen it was on, and does nothing once the display has moved on to another.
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
            /// Something said for a lead: a message answers a question waiting there, and may be meant for a request, so it
            /// goes only while what waits is what the person was asked about.
            case send(Said, to: ProjectRef, answering: Answered)
        }

        /// What goes to a lead from the glasses.
        enum Said: Equatable {
            case words(String)
            case photo(Data, caption: String)
            /// A message that didn't go, once more, by its id.
            case again(String)
        }

        let id = UUID()
        /// "Approve inventory on factory-a?"
        let question: String
        /// What it is: the approval's command, the option's words, the photo's caption.
        let words: String
        /// What to know before a yes, shown apart from the words so it doesn't look like part of them.
        var notes: [String] = []
        let image: Data?
        let action: Action
        /// The bot it goes to.
        let bot: String

        var detail: String { ([words] + notes).joined(separator: "\n") }
    }

    /// The questions a message to a bot would answer: those known waiting, and whether more may wait unseen (its asks
    /// are still being read, or the read failed). An approval isn't among them: a message doesn't decide it.
    struct Answered: Equatable {
        /// A sign-in, a code or an import: a message doesn't answer it, but may be meant for it.
        struct Request: Equatable {
            let id: String
            /// `nil` when its message wasn't read.
            let title: String?
            /// False once it closed as the person talked.
            let isOpen: Bool
        }

        let questions: Set<String>
        let requests: [Request]
        let unknown: Bool
        /// While unknown, the bot's messages as they were: a message since (a new question, maybe) changes what's
        /// answered even before the read catches up.
        let revision: Int?

        static let nothing = Answered(questions: [], requests: [], unknown: false, revision: nil)

        var isEmpty: Bool { questions.isEmpty && requests.isEmpty && !unknown }
        /// The messages with them.
        var ids: Set<String> { questions.union(requests.map(\.id)) }

        /// Whether a yes to this is one to what waits `now`: a request closed since, or a read come back with nothing
        /// new, changes nothing.
        func covers(_ now: Answered) -> Bool {
            now.isEmpty || now.questions == questions && Set(now.requests.map(\.id)).isSubset(of: requests.map(\.id)) && (!now.unknown || (unknown && now.revision == revision))
        }

        /// What the person is told of it before they say yes.
        var lines: [String] {
            let question: String? = switch questions.count {
            case 0: unknown ? "It may have a question waiting: this would answer it." : nil
            case 1: "This answers its question."
            case let count: "This answers its \(count) questions."
            }
            var lines = [question].compactMap(\.self)
            for request in requests {
                let name = request.title.map { "“\($0)”" } ?? "a waiting sign-in or code"
                let line = "This doesn't answer \(name)\(request.isOpen ? ". \(Handoff.place)" : ", which just closed.")"
                if !lines.contains(line) { lines.append(line) }
            }
            return lines
        }
    }

    /// Something being done or just done, on the display for a moment: "Approved" with what was.
    struct Moment: Equatable {
        let id = UUID()
        let bot: String?
        let heading: String
        let words: String
        /// What the person said, when nothing came of it: they needn't remember it.
        var said: String?
        var working = false
        var failed = false
    }

    /// Where the display is under whatever holds it for now (listening, a confirmation, a moment).
    private enum Place: Equatable {
        case home
        /// The conversation with a bot, and where in it.
        case bot(ProjectRef, Conversation.Spot)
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
            if case .bot(let ref, _) = self { return ref }
            return ask?.project
        }
    }

    /// A bot that said something the person hasn't seen, and whether they had asked it.
    private struct News {
        let ref: ProjectRef
        let asked: Bool
    }

    /// How often the display is sent the same screen again without the wearer asking: each send redraws it all and
    /// moves the highlight back to its start.
    struct Pace {
        /// Words being heard.
        var heard = Duration.seconds(1)
        /// A reply being written.
        var written = Duration.milliseconds(1200)
        /// Anything else.
        var rest = Duration.seconds(8)
        /// How long after such a redraw a pinch may still be meant for what was highlighted before it.
        var stale = Duration.milliseconds(600)
    }

    /// What may take the display from the place it is at.
    private enum Yields {
        /// Whatever waits on the person.
        case toAny
        /// An ask they haven't heard of: this place is theirs, opened or talked in.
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
    /// The wearer opened the conversation or talked in it, rather than a reply that took an idle display.
    @ObservationIgnored private var conversing = false
    /// The button pinched last in a conversation, so the next pinch reads on: highlighted while it is there.
    @ObservationIgnored private var pinched: String?
    /// The wearer cut a reply off without saying anything: the display waits for them, with all its buttons there.
    @ObservationIgnored private var paused = false
    /// The messages before those held, being read.
    @ObservationIgnored private var readingOlder: Task<Void, Never>?
    /// A few words in place of a conversation's status, for a moment: "Didn't catch that".
    @ObservationIgnored private var notice: String?
    @ObservationIgnored private var noticeEnd: Task<Void, Never>?
    /// The bots the person talked to that haven't replied yet.
    @ObservationIgnored private var awaited: Set<ProjectRef> = []
    /// The bots that said something not seen yet, newest last.
    @ObservationIgnored private var news: [News] = []
    /// The replies begun to be said, by id.
    @ObservationIgnored private var told: Set<String> = []
    /// What waited at the bot as the person last let a message go, for those that haven't gone yet, by id.
    @ObservationIgnored private var agreed: [String: Answered] = [:]
    /// What was said, while it is being acted on.
    @ObservationIgnored private var utterance: String?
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
    /// The last time a screen was redrawn without the wearer asking, and how it was before.
    @ObservationIgnored private var redrawn: (at: ContinuousClock.Instant, before: GlassesScreen)?
    /// The bot on the display as the wearer began to talk: who the words are for, when they name no one.
    @ObservationIgnored private var addressee: ProjectRef?
    /// The asks already said aloud this session: each is said once.
    @ObservationIgnored private var announced: Set<String> = []
    /// Bots' asks read from the hub, each at the chat state it was read at, and the reads on their way.
    @ObservationIgnored private var reads: [ProjectRef: WaitingOnMe.Read] = [:]
    @ObservationIgnored private var reading: Set<ProjectRef> = []
    /// The replies that came while the person was busy, in order: said once they're free, if still there.
    @ObservationIgnored private var unheard: [(ref: ProjectRef, messageId: String)] = []
    /// The ask on the display as the person began to talk, else the first in what waits: a spoken answer is for it, not
    /// for one that took its place meanwhile.
    @ObservationIgnored private var heardFor: OpenAsk?
    /// The sign-ins, codes and imports open as the person began to talk: what they say may be meant for one, though it
    /// closes meanwhile.
    @ObservationIgnored private var heardBeside: [WaitingOnMe.Request] = []
    @ObservationIgnored private var wasLive = false
    /// False once the workspace changed: this loop's late results are dropped.
    @ObservationIgnored private var live = true

    /// The workspace this loop belongs to, `nil` while unpaired.
    private let workspace: Workspace?

    private let pace: Pace

    init(model: AppModel, workspace: Workspace?, pace: Pace = Pace()) {
        self.model = model
        self.workspace = workspace
        self.pace = pace
        model.glasses.onInput = { [weak self] input in self?.input(input) }
        model.voice.onSpeech = { [weak self] sentence, reply in self?.speaking(sentence, of: reply) }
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
        for task in [stay, momentEnd, noticeEnd, update] { task?.cancel() }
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
            guard live, !Task.isCancelled else { return }
            do {
                let said = try await voice.listen(hints: bots.map(\.title)) { words in self.hearing(words) }
                guard !Task.isCancelled, live else { return }
                end()
                if let said { await heard(said) } else { missed() }
            } catch {
                guard !Task.isCancelled, live else { return }
                // Half a sentence is never sent, but it isn't lost either.
                utterance = partial.isEmpty ? nil : partial
                end()
                report(error.localizedDescription, speak: true)
                utterance = nil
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
        if case .bot(let ref, _) = place, isGoing(ref) {
            paused = true
            hold(.seconds(20), then: .toNew, browsing: true)
        }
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
        let here = glasses.status.isConnected ? place : .home
        addressee = here.bot
        // In a conversation only its own bot's ask is answered: "Yes" there is for that lead, whoever else waits. The
        // reply may hold the display while its ask waits, and an answer still takes a confirmation that names it.
        if case .bot(let ref, _) = here {
            heardFor = waiting.asks.first { $0.project == ref }
        } else {
            heardFor = here.ask ?? currentAsk
        }
        heardBeside = waiting.requests
        listening = true
        partial = ""
        outcome = nil
        pinched = nil
        paused = false
        clearNotice()
        clearMoment()
        stay?.cancel()
        browsing = false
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
        // Back where they were, for a while.
        if place == .home { release() } else { hold(.seconds(20), then: .toNew) }
    }

    /// Nothing was heard: said, and shown where they are.
    private func missed() {
        note("Didn't catch that")
        voice.say("Didn't catch that.")
        if case .bot = place { return remark("Didn't catch that") }
        show(Moment(bot: nil, heading: "Didn't catch that", words: "Pinch Talk and say it again", failed: true), for: .seconds(6))
    }

    // MARK: - What was said

    /// Acts on a finished utterance.
    func heard(_ said: String) async {
        guard let workspace else { return }
        partial = said
        utterance = said
        defer {
            partial = ""
            utterance = nil
        }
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
        // The ask the person saw as they began, as it is now: `nil` once it no longer waits (or isn't known to).
        let bound = heardFor
        heardFor = nil
        let beside = heardBeside
        heardBeside = []
        let now = waiting
        let ask = bound.flatMap { bound in now.asks.first { $0.id == bound.id } }
        let context = VoiceContext(bots: bots.map(\.title), pendingAsk: bound.map(Self.pending))
        guard let intent = CommandParser.parse(said, context: context) else { return }
        // Beside a sign-in, a code or an import, "42" or "2" may be meant for that: it isn't taken for one of a
        // question's options, but waits like all else said there.
        let isPick = switch intent {
        case .answer, .noSuchOption: true
        default: false
        }
        if case .choice? = context.pendingAsk, let bound, isPick,
           let ref = [unnamed(addressee)?.ref, bound.project].compactMap({ $0 }).first(where: { ref in (beside + now.requests).contains { $0.project == ref } }),
           let bot = workspace.bot(ref) {
            model.go(to: ref)
            return await pass(.words(said.trimmingCharacters(in: .whitespacesAndNewlines)), to: ref, named: bot.title, answering: answered(by: ref, now, beside: beside))
        }
        switch intent {
        case .send(let text, let name):
            guard let bot = target(named: name, addressee) else { return }
            model.go(to: bot.ref)
            // Any message to a lead answers the question it has waiting: so it needs a yes, like any other answer, and
            // an option misheard or said loosely ("run one") can't close the question by accident. So do words said
            // beside a sign-in, a code or an import, and any with numbers: they may be a code.
            await pass(.words(text), to: bot.ref, named: bot.title, answering: answered(by: bot.ref, now, beside: beside))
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
            await snapshot(caption: caption, for: bot, beside: beside)
        case .repeatLast:
            if !voice.repeatLast() { report("Nothing to repeat yet.", speak: true) }
        case .status:
            let line = Self.status(of: bots)
            note(line)
            voice.say(line)
            goHome()
            hold(.seconds(8), then: .toAny)
        case .cancel:
            voice.hush()
        }
    }

    /// The one way to a lead for all that is said: first words, a yes, a photo and Retry. It goes at once, or waits for
    /// a yes that is told what it answers and what it doesn't. `agreed`: what waited as the person last let it go, for
    /// what they have; only what came since asks again. New words with numbers in them always wait, and so does a photo.
    private func pass(_ said: Confirmation.Said, to ref: ProjectRef, named bot: String, answering now: Answered, agreed: Answered? = nil) async {
        let mayGo = if let agreed { agreed.covers(now) } else if case .words(let words) = said { now.isEmpty && !SpokenNumbers.matter(in: words) } else { false }
        guard mayGo else { return requestConfirmation(confirmation(of: said, to: ref, named: bot, answering: now)) }
        model.go(to: ref)
        let went = switch said {
        case .words(let words): await send(words, to: ref, named: bot, answering: now)
        case .photo(let jpeg, let caption): await send(caption, photo: Photo(jpeg: jpeg, name: "Glasses.jpg"), to: ref, named: bot, answering: now)
        case .again(let id): await retry(id, to: ref, named: bot, answering: now)
        }
        if went { setAside.formUnion(now.questions) }
    }

    private func confirmation(of said: Confirmation.Said, to ref: ProjectRef, named bot: String, answering: Answered) -> Confirmation {
        var photo: Data?
        let words: String
        switch said {
        case .words(let text): words = "“\(text)”"
        case .photo(let jpeg, let caption): (photo, words) = (jpeg, caption.isEmpty ? "No caption" : caption)
        case .again(let id):
            let text = workspace?.chats[ref]?.outgoing.first { $0.id == id }?.text ?? ""
            words = text.isEmpty ? "Photo" : "“\(text)”"
        }
        return Confirmation(question: photo == nil ? "Send as a message to \(bot)?" : "Send to \(bot)?", words: words, notes: answering.lines, image: photo, action: .send(said, to: ref, answering: answering), bot: bot)
    }

    /// Sends what may go. The conversation shows it at once, then what comes of it. `false` when it didn't go.
    private func send(_ text: String, photo: Photo? = nil, to ref: ProjectRef, named bot: String, answering: Answered) async -> Bool {
        guard let workspace else { return false }
        // It runs up to the hub's answer now: the message is in the chat when this goes on.
        let sending = Task.immediate { await workspace.send(text, photo: photo, to: ref, agreed: answering.ids) }
        let id = workspace.chats[ref]?.outgoing.last?.id
        if let id { agreed[id] = answering }
        converse(with: ref, from: id)
        awaited.insert(ref)
        return came(of: await sending.value, id: id, photo: photo != nil, on: bot)
    }

    /// Sends a message that didn't go once more.
    private func retry(_ id: String, to ref: ProjectRef, named bot: String, answering: Answered) async -> Bool {
        guard let workspace else { return false }
        agreed[id] = answering
        let sending = Task.immediate { await workspace.retry(id, to: ref, agreed: answering.ids) }
        converse(with: ref, from: id)
        awaited.insert(ref)
        await sending.value
        let left = workspace.chats[ref]?.outgoing.first { $0.id == id }
        return came(of: left?.failure ?? (left?.waiting == true ? "Not connected. It sends when the workspace is back." : nil), id: id, photo: false, on: bot)
    }

    /// How a send went, said back. The conversation shows it, and what didn't go stays there to try again.
    private func came(of failed: String?, id: String?, photo: Bool, on bot: String) -> Bool {
        if failed == nil, let id { agreed[id] = nil }
        guard live else { return false }
        if let failed {
            note(failed)
            voice.say(failed)
        } else {
            note(photo ? "Photo sent to \(bot)" : "Sent to \(bot)")
            // Glasses without a display have no other way to say it.
            if glasses.status.isConnected, !glasses.hasDisplay { voice.say("Sent to \(bot).") } else if photo { voice.say("Sent.") }
        }
        return failed == nil
    }

    /// The conversation with a bot comes on the display, from a turn or its newest words, and stays while it goes on.
    private func converse(with ref: ProjectRef, from: String? = nil) {
        guard let workspace else { return }
        // Its words arrive as they are written only while its chat is open; the phone may be in a pocket.
        if workspace.watched != ref { Task { await workspace.open(ref) } }
        clearMoment()
        clearNotice()
        pinched = nil
        paused = false
        conversing = true
        place = .bot(ref, spot(from, in: ref))
        news.removeAll { $0.ref == ref }
        hold(.seconds(30), then: .toNew)
        render(asked: true)
    }

    private func chat(_ ref: ProjectRef) -> Conversation {
        Conversation(workspace?.chats[ref], me: workspace?.me) { [cards = workspace?.cards] in cards?.known($0) }
    }

    /// The newest place in a chat, kept at the turn it starts at now: what comes later goes under it.
    private func spot(_ from: String? = nil, in ref: ProjectRef) -> Conversation.Spot {
        if let from { return Conversation.Spot(from: from) }
        return Conversation.Spot(from: chat(ref).opening())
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

    private func answered(by ref: ProjectRef, _ now: WaitingOnMe, beside: [WaitingOnMe.Request] = []) -> Answered {
        let questions = now.asks.filter { ask in
            guard ask.project == ref, case .question = ask.kind else { return false }
            return true
        }
        let unknown = now.checking.contains(ref)
        let inWords = now.inWords.filter { $0.projectRef == ref }
        func requests(_ known: [WaitingOnMe.Request], isOpen: Bool) -> [Answered.Request] {
            known.filter { $0.project == ref }.map { Answered.Request(id: $0.id, title: $0.title, isOpen: isOpen) }
        }
        let closed = beside.filter { old in !now.requests.contains { $0.id == old.id } }
        return Answered(questions: Set(questions.map(\.id) + inWords.map(\.id)), requests: requests(now.requests, isOpen: true) + requests(closed, isOpen: false), unknown: unknown, revision: unknown ? workspace?.revisions[ref, default: 0] : nil)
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
            requestConfirmation(Confirmation(question: "Approve \(place)?", words: approval.command ?? approval.title, image: nil, action: .answer(ask, option: "Approve"), bot: bot))
        case (.approval(let approval), .deny):
            requestConfirmation(Confirmation(question: "Deny on \(bot)?", words: approval.title, image: nil, action: .answer(ask, option: "Deny"), bot: bot))
        case (.question(let options), .option(let index)) where options.indices.contains(index):
            requestConfirmation(Confirmation(question: "Answer \(bot)?", words: options[index], image: nil, action: .answer(ask, option: options[index]), bot: bot))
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

    private func snapshot(caption: String?, for bot: Bot, beside: [WaitingOnMe.Request]) async {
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
            utterance = caption
            return report(error.localizedDescription, speak: true, on: bot.title)
        }
        guard live else { return }
        guard let photo else { return clearMoment() }
        await pass(.photo(photo, caption: caption ?? ""), to: bot.ref, named: bot.title, answering: answered(by: bot.ref, waiting, beside: beside))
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
        // What goes to a lead is said as it will be sent, and what it doesn't answer.
        let words = if case .answer = confirmation.action { "" } else { "\n\(confirmation.detail)\n" }
        voice.say("\(confirmation.question)\(words) \(byPinch ? "Pinch" : "Say yes") to confirm.")
    }

    /// The person said yes: what waited goes.
    func confirm() async {
        guard let confirmation = pending, let workspace else { return }
        // It counts at once: nobody has to hear the question out.
        voice.hush()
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
                // The lead goes on from the answer: so does the conversation.
                case .question:
                    awaited.insert(ask.project)
                    converse(with: ask.project)
                case .approval(let approval): self.done(done, approval.title, to: confirmation.bot)
                }
                voice.say("\(done).")
            } catch {
                guard live else { return }
                report(error.message, speak: true, on: confirmation.bot)
            }
        case .send(let said, let ref, let answering):
            // A question or a request come, or found, since the person was asked: they say yes to what waits now.
            await pass(said, to: ref, named: confirmation.bot, answering: answered(by: ref, waiting), agreed: answering)
        }
    }

    /// The person said no, or looked away: nothing goes.
    func cancelPending(quietly: Bool = false) {
        guard pending != nil else { return }
        pending = nil
        voice.hush()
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
            // Nor does one made just as the screen was redrawn by itself: the highlight went back to its start under it,
            // from another button maybe. (Listening ends by itself, so there a pinch is taken as Done.)
            if !listening, let redrawn, .now < redrawn.at + pace.stale, control == shown.focused, redrawn.before.pressable.count > 1 { return }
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
        // A reply goes on being said while the wearer reads on in it, and stops for anything else.
        if control != "next" { voice.hush() }
        if case .bot(let ref, let spot) = place, press(control, in: ref, at: spot) { return }
        // What they are doing holds the display for a while, and gives way to Home once they've clearly looked away.
        defer {
            hold(.seconds(20), then: place == .home ? .toAny : .toNew, browsing: true)
            refresh(asked: true)
        }
        switch (control, place) {
        case ("next", .ask(let ask, let page)): place = .ask(ask, page: page + 1)
        case ("next", .command(let ask, let page)): place = .command(ask, page: page + 1)
        case ("back", .ask(let ask, let page)) where page > 0: place = .ask(ask, page: page - 1)
        case ("back", .command(let ask, let page)): place = page > 0 ? .command(ask, page: page - 1) : .ask(ask, page: 0)
        case ("command", .ask(let ask, _)): place = .command(ask, page: 0)
        case ("approve", .ask(let ask, _)): choose(.approve, for: ask)
        case ("deny", .ask(let ask, _)): choose(.deny, for: ask)
        case (_, .ask(let ask, _)) where control.hasPrefix("option."):
            if let index = Int(control.dropFirst("option.".count)) { choose(.option(index), for: ask) }
        case ("home", _), ("back", _):
            let ask = place.ask
            if let ask { setAside.insert(ask.id) }
            // Words that didn't go wait behind the question that came first.
            if control == "back", let ref = ask?.project, workspace?.chats[ref]?.outgoing.contains(where: { $0.failure != nil }) == true {
                converse(with: ref)
            } else {
                goHome()
            }
        default:
            if let bot = bots.first(where: { Screens.open($0.ref) == control }) { open(bot.ref) }
        }
    }

    /// A pinch that moves about a conversation, or sends again what didn't go. `false` for any other.
    private func press(_ control: String, in ref: ProjectRef, at spot: Conversation.Spot) -> Bool {
        var spot = spot
        let chat = chat(ref)
        pinched = control
        paused = false
        clearNotice()
        switch control {
        case "next":
            let pages = pages(of: chat, at: spot, in: ref)
            spot.page = min(spot.page + 1, pages.count - 1)
            // At its end again, it goes on with what comes.
            if spot.page == pages.count - 1, pages.count < Self.ahead(of: spot) { spot.following = true }
        case "earlier":
            spot.following = false
            let start = chat.start(of: spot) ?? 0
            if spot.page > 0 {
                spot.page -= 1
            } else if let earlier = chat.earlier(than: start) {
                spot = Conversation.Spot(from: chat.turns[earlier].id, following: false, whole: true)
                // The page before is read ahead, so the next pinch finds it there.
                if earlier < 5 { readOlder(ref) }
            } else if chat.turns.indices.contains(start), chat.isCut(at: start, spot) {
                // Nothing before it: their own words, only begun over the reply, are read whole.
                spot = Conversation.Spot(from: chat.turns[start].id, following: false, whole: true)
            } else {
                readOlder(ref, from: spot)
            }
        case "newest": spot = self.spot(in: ref)
        case let retry where retry.hasPrefix("retry."):
            // What the person let go before, here or on the phone, asks again only for what came since.
            let id = String(retry.dropFirst("retry.".count))
            guard workspace?.chats[ref]?.outgoing.contains(where: { $0.id == id }) == true else { return true }
            Task.immediate { await pass(.again(id), to: ref, named: workspace?.bot(ref)?.title ?? "the lead", answering: answered(by: ref, waiting), agreed: agreed[id] ?? .nothing) }
            return true
        default: return false
        }
        place = .bot(ref, spot)
        conversing = true
        // A page read back to takes longer to read than the newest one, which is said too.
        hold(.seconds(spot.following ? 20 : 45), then: .toNew, browsing: true)
        refresh(asked: true)
        return true
    }

    /// Reads the messages before those held; `from` where the wearer stands, waiting for them.
    private func readOlder(_ ref: ProjectRef, from spot: Conversation.Spot? = nil) {
        guard let workspace, workspace.chats[ref]?.moreBefore == true else { return }
        if spot != nil { notice = "Loading" }
        func isThere() -> Bool { chat(ref).earlier(than: spot.flatMap(chat(ref).start) ?? 0) != nil }
        let before = readingOlder
        readingOlder = Task {
            // The page read ahead may be on its way already.
            await before?.value
            guard live, !isThere() else { return came(older: ref, for: spot) }
            await workspace.loadOlder(ref)
            came(older: ref, for: spot)
        }
    }

    /// The messages before are there, or can't be read: on to them, if the wearer still waits for them.
    private func came(older ref: ProjectRef, for spot: Conversation.Spot?) {
        guard live, let workspace, let spot, notice == "Loading", place == .bot(ref, spot) else { return }
        clearNotice()
        if chat(ref).earlier(than: chat(ref).start(of: spot) ?? 0) != nil {
            _ = press("earlier", in: ref, at: spot)
        } else if let why = workspace.chats[ref]?.olderError {
            remark("Couldn't load more")
            note(why)
        } else {
            render(asked: true)
        }
    }

    /// The pages of a conversation worth laying out: to the one it is at, and what is read out next.
    private func pages(of chat: Conversation, at spot: Conversation.Spot, in ref: ProjectRef) -> [Conversation.Page] {
        chat.pages(from: chat.start(of: spot), whole: spot.whole, status: chat.now(workspace?.bot(ref), workspace?.chats[ref]).status, upTo: Self.ahead(of: spot))
    }

    private static func ahead(of spot: Conversation.Spot) -> Int { spot.page + 6 }

    private func goHome() {
        place = .home
        conversing = false
        paused = false
        pinched = nil
        clearNotice()
    }

    /// A few words in a conversation's own bar, for a moment.
    private func remark(_ words: String) {
        clearNotice()
        notice = words
        render(asked: true)
        noticeEnd = Task {
            try? await Task.sleep(for: .seconds(6))
            guard !Task.isCancelled, live else { return }
            notice = nil
            render()
        }
    }

    private func clearNotice() {
        noticeEnd?.cancel()
        notice = nil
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
        render(asked: true)
    }

    /// Opens a bot, on the display and as the one spoken to: what it waits for, else where the conversation is.
    private func open(_ ref: ProjectRef) {
        model.go(to: ref)
        // The phone may be in a pocket, its chat not on screen: read it here.
        if let workspace, workspace.watched != ref || workspace.chats[ref] == nil { Task { await workspace.open(ref) } }
        converse(with: ref)
        opening = ref
        let asks = waiting.asks.filter { $0.project == ref }.map(\.id)
        if setAside.isSuperset(of: asks) { setAside.subtract(asks) }
        hold(.seconds(20), then: .toNew, browsing: true)
    }

    /// The screen for where things are now.
    private var screen: GlassesScreen {
        guard let workspace else { return Screens.start(paired: false) }
        if listening { return Screens.listening(to: unnamed(addressee)?.title, answering: heardFor.flatMap { $0.project == addressee ? $0.question : nil }, words: partial) }
        if let pending {
            if let page = confirmCommand, case .answer(let ask, _) = pending.action, case .approval(let approval) = ask.kind, let command = approval.command {
                return Screens.command(command, id: "\(pending.id)", bot: pending.bot, page: page)
            }
            return Screens.confirm(pending, page: confirmPage)
        }
        if let moment { return Screens.moment(moment, page: momentPage) }
        switch place {
        case .bot(let ref, let spot):
            guard let bot = workspace.bot(ref) else { break }
            let chat = chat(ref)
            let now = chat.now(bot, workspace.chats[ref])
            let pages = pages(of: chat, at: spot, in: ref)
            let page = pages[min(spot.page, pages.count - 1)]
            let start = chat.start(of: spot)
            let isEarlier = spot.page > 0 || workspace.chats[ref]?.moreBefore == true || start.flatMap(chat.earlier) != nil || start.map { chat.isCut(at: $0, spot) } == true
            // Being written or said, it turns its own pages: nothing to move the highlight to, so nothing moves it.
            let goesOn = spot.following && !paused && (now.isGoing || voice.isSpeaking && pages.count > spot.page + 1)
            return Screens.conversation(bot, pages: pages, at: spot, status: mark(ref, now, page, unsent: chat.turns.dropLast().count { $0.failure != nil && !page.unsent.contains($0.id) }, following: spot.following),
                                        retry: page.unsent.last, isNewest: page.unsent.last == chat.turns.last?.id, isEarlier: isEarlier, goesOn: goesOn, pinched: pinched)
        case .ask(let ask, let page):
            guard let bot = workspace.bot(ask.project) else { break }
            return Screens.ask(ask, from: bot, page: page)
        case .command(let ask, let page):
            guard let bot = workspace.bot(ask.project), case .approval(let approval) = ask.kind, let command = approval.command else { break }
            return Screens.command(command, id: ask.id, bot: bot.title, page: page)
        case .home: break
        }
        guard workspace.loaded else { return Screens.start(paired: true) }
        let unsent = bots.filter { workspace.chats[$0.ref]?.outgoing.contains { $0.failure != nil } == true }.map(\.ref)
        return Screens.home(bots: bots, waiting: waiting, unsent: unsent, news: news.map(\.ref).reversed(), current: unnamed(nil), offline: workspace.phase != .live)
    }

    /// What stands beside a conversation's name: the most pressing of what there is to know, in a few words.
    private func mark(_ ref: ProjectRef, _ now: Conversation.Now, _ page: Conversation.Page, unsent: Int, following: Bool) -> String? {
        if let notice { return notice }
        if workspace?.phase != .live { return "Reconnecting" }
        if !following {
            if unheard.contains(where: { $0.ref == ref }) { return "New reply" }
            return page.date.map { Screens.when($0) }
        }
        let others = news.filter { $0.asked && $0.ref != ref }.compactMap { workspace?.bot($0.ref)?.title }
        if let one = others.first { return Screens.replied(others.count == 1 ? one : nil, count: others.count) }
        if now.isWorking { return "Working" }
        return unsent > 0 ? "\(unsent) not sent" : nil
    }

    /// Puts the screen for now on the display. Each send redraws it all and moves the highlight back to the start: what
    /// the wearer asked for goes at once, and a screen that only updates itself waits its turn (`Pace`). One they are
    /// reading back in doesn't change under them at all.
    private func render(asked: Bool = false) {
        guard live else { return }
        update?.cancel()
        let screen = screen
        guard screen != glasses.shown else { return }
        if !asked, let shown = glasses.shown, screen.id == shown.id {
            if browsing, notice == nil, case .bot(_, let spot) = place, !spot.following || paused, shown.thread?.status != "Loading" { return }
            let words = screen.thread?.bubbles != shown.thread?.bubbles || screen.controls != shown.controls
            // Whom Talk speaks to is right at once: another chat was opened on the phone.
            let wait = screen.aside != shown.aside ? .zero : listening ? pace.heard : screen.thread != nil && words ? pace.written : pace.rest
            let turn = sentAt + wait
            if ContinuousClock.now < turn {
                update = Task {
                    try? await Task.sleep(until: turn)
                    if !Task.isCancelled { render() }
                }
                return
            }
            redrawn = (.now, shown)
        } else {
            redrawn = nil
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
            paused = false
            refresh()
            try? await Task.sleep(for: .seconds(120))
            guard !Task.isCancelled, live else { return }
            release()
            if case .ask = place {} else { goHome() }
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
        goHome()
        release()
        show(Moment(bot: bot, heading: heading, words: words), for: .seconds(2.5))
    }

    /// A chat came on screen on the phone: what waits there goes on the display, unless a reply or the wearer holds it.
    func entered(_ ref: ProjectRef) {
        news.removeAll { $0.ref == ref }
        if place.bot != ref {
            opening = ref
            // What another bot was saying stops: they opened something else.
            if case .bot = place { voice.hush() }
        }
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
        // The requests known count until then.
        if isLive, !wasLive { reads = reads.mapValues { WaitingOnMe.Read(state: nil, revision: -1, asks: nil, requests: $0.requests) } }
        wasLive = isLive
        follow()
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
                // At the state and revision from before the read: a change during it leaves it out of date. The requests
                // known before stay when it failed.
                reads[ref] = messages.map { WaitingOnMe.Read(state: state, revision: revision, messages: $0) }
                    ?? WaitingOnMe.Read(state: state, revision: revision, asks: nil, requests: reads[ref]?.requests ?? [])
                refresh()
                // Whose they are is asked again too, if that failed.
                if workspace.me == nil { await workspace.readMe() }
            }
        }
    }

    /// Moves the display on, when the person is free: to the replies that came while they were busy, else to the first
    /// ask waiting, said aloud the first time. An ask on the display stays until it is answered or a new one comes; a
    /// place that holds the display (`hold`) stays for its time.
    private func refresh(asked: Bool = false) {
        guard live else { return }
        defer { render(asked: asked) }
        guard let workspace else { return }
        let now = waiting
        // A request known somewhere is kept up to date, so what closes it as the person talks is noticed.
        read(now.checking + reads.filter { !$0.value.requests.isEmpty }.map(\.key))
        guard pending == nil, !listening, !busy else { return }
        let waited = unheard
        unheard = waited.filter { !isFree(for: $0.ref) && isLater($0.ref) }
        var said = false
        for reply in waited where isFree(for: reply.ref) {
            if let bot = workspace.bot(reply.ref), let message = workspace.chats[reply.ref]?.messages.first(where: { $0.messageId == reply.messageId }) {
                said = tell(message, from: bot) || said
            }
        }
        if said { return }
        guard moment == nil else { return }
        // The ask on the display is over: answered, here or elsewhere. One being read again stays meanwhile.
        if let ask = place.ask, !now.asks.contains(where: { $0.id == ask.id }), !now.checking.contains(ask.project) {
            goHome()
            if !browsing { release() }
        }
        if let ref = opening, place.bot == ref || yields != .toNothing, !now.checking.contains(ref) {
            opening = nil
            if let ask = now.asks.first(where: { $0.project == ref && !setAside.contains($0.id) }) {
                place = .ask(ask, page: 0)
            } else if case .bot(ref, let spot) = place, spot.following, let question = now.inWords.first(where: { $0.projectRef == ref }) {
                // Asked in words: from its question, though it said more since.
                place = .bot(ref, Conversation.Spot(from: question.id))
            }
        }
        // The lead they are talking with asks: once what it said is said, that is what comes next.
        if case .bot(let ref, let spot) = place, spot.following, !browsing, !isGoing(ref), let ask = now.asks.first(where: { $0.project == ref && !announced.contains($0.id) && !setAside.contains($0.id) }) {
            place = .ask(ask, page: 0)
            hold(.seconds(20), then: .toNew)
        }
        if yields != .toNothing, !isGoing(place.bot), let top = now.asks.first(where: { !setAside.contains($0.id) }), top.id != place.ask?.id {
            if !announced.contains(top.id) || (yields == .toAny && place.ask == nil) { place = .ask(top, page: 0) }
        }
        if let ask = place.ask, announced.insert(ask.id).inserted, let bot = workspace.bot(ask.project) {
            voice.say(Self.spoken(ask, from: bot))
        }
    }

    // MARK: - From the leads

    /// Whether a bot's reply may be said now, and shown: in its own conversation at its newest words, or when the person
    /// is idle and it is the one they talk to, or talked to and still wait for.
    private func isFree(for ref: ProjectRef) -> Bool {
        // Why something didn't go, with the words it was about, is read first.
        if moment?.failed == true { return false }
        if case .bot(let at, let spot) = place { return at == ref && spot.following }
        return !browsing && yields == .toAny && isLater(ref)
    }

    /// Whether a reply that can't be said now is still worth saying once the person is free: not one from another bot
    /// than the one they are talking with, which only marks it.
    private func isLater(_ ref: ProjectRef) -> Bool {
        if case .bot(let at, _) = place { return at == ref }
        return ref == model.activeBot || awaited.contains(ref)
    }

    /// Whether a bot's reply is being written or said in its conversation.
    private func isGoing(_ ref: ProjectRef?) -> Bool {
        guard let ref, case .bot(ref, _) = place else { return false }
        return voice.isSpeaking || chat(ref).turns.last?.isLive == true
    }

    /// The reply being written in the open chat, as far as it is: shown, and said sentence by sentence.
    private func follow() {
        guard let workspace, pending == nil, !listening, let ref = workspace.watched, isFree(for: ref), let bot = workspace.bot(ref),
              let message = workspace.chats[ref]?.messages.last(where: { $0.author == "lead" }), !message.isFinal else { return }
        tell(message, from: bot)
    }

    /// A lead's message arrived live, whole. It is said and shown, or once the person is free if they're busy or reading
    /// something else; in the middle of another conversation it only marks its bot. An ask in it isn't taken from here:
    /// asks come from what waits (`refresh`), which the message changed.
    func announce(_ message: ChatMessage, from bot: Bot) {
        guard live else { return }
        // A sign-in, code or import told in a chat never opened, which so doesn't hold it, is known until it is read again.
        if message.handoff?.isOpen == true, workspace?.chats[bot.ref] == nil {
            reads[bot.ref] = WaitingOnMe.Read(state: nil, revision: -1, asks: nil, requests: (reads[bot.ref]?.requests ?? []) + [message])
        }
        let words = !Conversation.spoken(message).isEmpty
        if place.bot != bot.ref, words, model.activeBot != bot.ref || place != .home {
            let asked = awaited.contains(bot.ref) || news.contains { $0.ref == bot.ref && $0.asked }
            news.removeAll { $0.ref == bot.ref }
            news.append(News(ref: bot.ref, asked: asked))
        }
        guard words else { return }
        if pending == nil, !listening, !busy, isFree(for: bot.ref) {
            tell(message, from: bot)
        } else if isLater(bot.ref) {
            unheard.append((bot.ref, message.messageId))
        }
        if case .bot(let at, _) = place, at != bot.ref { awaited.remove(bot.ref) }
        render()
    }

    /// Says a reply, or what is new of one being written, and shows it. `false` when it has no words yet.
    @discardableResult
    private func tell(_ message: ChatMessage, from bot: Bot) -> Bool {
        let words = Conversation.spoken(message)
        guard words.contains(where: { !$0.isWhitespace }) else { return false }
        let ref = bot.ref
        let isNew = told.insert(message.messageId).inserted
        if isNew {
            clearMoment()
            if place.bot != ref, ref != model.activeBot { voice.say("\(bot.title) replied.") }
            awaited.remove(ref)
            news.removeAll { $0.ref == ref }
            // A reply to an idle person starts with what it answers. One in the middle of things goes on under them.
            if case .bot(ref, _) = place, yields == .toNothing {} else {
                if place.bot != ref { conversing = false }
                place = .bot(ref, Conversation.Spot(from: chat(ref).opening(message.messageId)))
                pinched = nil
            }
        }
        voice.speak(words, id: message.messageId, finished: message.isFinal, onDisplay: glasses.status.isConnected && glasses.hasDisplay)
        keep(message.isFinal ? .seconds(max(8, min(20, words.count / 12))) : .seconds(20))
        render()
        // The wearer may have closed the display meanwhile: a reply opens it.
        if isNew { glasses.reopen() }
        return true
    }

    /// Keeps a conversation that goes on where it is.
    private func keep(_ time: Duration) {
        hold(time, then: conversing ? .toNew : .toAny, browsing: browsing)
    }

    /// The voice started a sentence, or is done. The display turns to the page the sentence is on.
    private func speaking(_ sentence: String?, of reply: String?) {
        guard live else { return }
        guard let sentence else { return refresh() }
        guard let reply, case .bot(let ref, var spot) = place, spot.following, !listening, pending == nil, workspace?.chats[ref]?.messages.contains(where: { $0.messageId == reply }) == true else { return }
        let pages = pages(of: chat(ref), at: spot, in: ref)
        if let page = Conversation.page(of: sentence, after: spot.page, in: pages) {
            spot.page = page
            place = .bot(ref, spot)
        }
        keep(.seconds(20))
        render()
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
        let moment = Moment(bot: bot, heading: "Not done", words: problem, said: utterance, failed: true)
        let isLong = Screens.moment(moment, page: 0).pressable.contains("next")
        show(moment, for: .seconds(isLong ? 20 : 6))
    }
}
