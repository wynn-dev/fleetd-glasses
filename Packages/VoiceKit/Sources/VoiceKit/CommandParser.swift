import Foundation

/// Turns one final transcript into what the person meant. Pure and deterministic: fixed phrases and word matching,
/// no model. Anything that isn't a command is a message for the current bot, so nothing the person says is lost.
public enum CommandParser {
    /// `nil` when the transcript holds no words.
    public static func parse(_ transcript: String, context: VoiceContext = VoiceContext()) -> VoiceIntent? {
        let heard = Words.split(transcript)
        guard !heard.isEmpty else { return nil }
        let plain = VoiceIntent.send(transcript.trimmingCharacters(in: .whitespacesAndNewlines), to: nil)
        let words = heard.filter { !fillers.contains($0.text) }
        guard !words.isEmpty else { return plain }
        let said = words.map(\.text)
        let phrase = said.joined(separator: " ")

        // An option's number or its exact words outrank a fixed command: an option may itself read "Cancel".
        if case .choice(let options) = context.pendingAsk, let intent = pickedOption(said, options) { return intent }
        if cancelPhrases.contains(phrase) { return .cancel }
        if repeatPhrases.contains(phrase) { return .repeatLast }
        if statusPhrases.contains(phrase) { return .status }
        if let ask = context.pendingAsk, let answer = looseAnswer(said, ask) { return .answer(answer) }

        var rest = words[...]
        var bot: String?
        if let hit = addressed(rest, bots: context.bots) {
            bot = hit.bot
            rest = hit.rest
        }
        if let intent = snapshot(transcript, rest, bots: context.bots, bot: bot) { return intent }
        if let bot {
            guard let text = Words.rest(of: transcript, from: rest) else { return .switchBot(bot) }
            return .send(text, to: bot)
        }
        if let name = switchTarget(words[...], bots: context.bots) { return .switchBot(name) }
        return plain
    }

    // MARK: Fixed commands

    /// Words that carry no meaning in a command, dropped before matching.
    private static let fillers: Set<String> = ["please", "um", "uh", "er", "hmm"]

    private static let cancelPhrases: Set<String> = [
        "cancel", "cancel that", "cancel it", "never mind", "nevermind", "forget it", "forget that", "scratch that",
        "stop", "stop talking", "be quiet", "quiet", "abort",
    ]

    private static let repeatPhrases: Set<String> = [
        "repeat", "repeat that", "repeat it", "say that again", "say it again", "say again", "again", "one more time",
        "what did it say", "what did they say", "what did he say", "what did she say", "what did you say",
        "what was that", "come again", "pardon", "read that again", "read it again",
    ]

    private static let statusPhrases: Set<String> = [
        "status", "status report", "status update", "whats running", "what is running", "whats the status",
        "what is the status", "whats going on", "what is going on", "whats happening", "what is happening",
        "anything running", "is anything running", "whos running", "who is running",
    ]

    // MARK: Answers

    /// "Option two", "the second one", "2", "the last one", or an option's exact words.
    private static func pickedOption(_ said: [String], _ options: [String]) -> VoiceIntent? {
        let key = said.map(numeral).joined()
        if let index = options.firstIndex(where: { Words.texts($0).map(numeral).joined() == key }) { return .answer(.option(index)) }
        guard let number = pickedNumber(said) else { return nil }
        if number == lastOption { return options.isEmpty ? nil : .answer(.option(options.count - 1)) }
        return number <= options.count ? .answer(.option(number - 1)) : .noSuchOption(number)
    }

    private static let lastOption = 0

    /// A number as digits, said or written: a recognizer writes "three" where the option says "3", and the other way.
    private static func numeral(_ word: String) -> String { cardinals[word].map(String.init) ?? word }

    private static let cardinals: [String: Int] = [
        "one": 1, "two": 2, "three": 3, "four": 4, "five": 5, "six": 6, "seven": 7, "eight": 8, "nine": 9, "ten": 10,
    ]

    private static let ordinals: [String: Int] = [
        "first": 1, "second": 2, "third": 3, "fourth": 4, "fifth": 5, "sixth": 6, "seventh": 7, "eighth": 8,
        "ninth": 9, "tenth": 10, "1st": 1, "2nd": 2, "3rd": 3, "4th": 4, "5th": 5, "6th": 6, "7th": 7, "8th": 8,
        "9th": 9, "10th": 10, "last": lastOption, "final": lastOption,
    ]

    /// What a recognizer writes for a number said right after "option": "option to", "option for".
    private static let numberHomophones: [String: Int] = ["won": 1, "to": 2, "too": 2, "for": 4, "fore": 4]

    private static let optionLabels: Set<String> = ["option", "number", "choice", "answer"]

    /// Words people wrap around a pick: "I'll go with the second one".
    private static let pickWords: Set<String> = [
        "the", "a", "option", "number", "choice", "answer", "pick", "choose", "select", "take", "go", "with", "for",
        "i", "ill", "id", "want", "would", "like", "lets", "its", "is", "it", "my", "say", "think", "and", "that",
    ]

    private static func cardinal(_ word: String) -> Int? {
        if let number = cardinals[word] { return number }
        guard word.count <= 2, let number = Int(word), number >= 1 else { return nil }
        return number
    }

    /// The option number the words pick, ``lastOption`` for "the last one", or `nil` when they aren't a pick.
    private static func pickedNumber(_ said: [String]) -> Int? {
        guard said.count <= 6 else { return nil }
        func others(without skipped: Set<Int>, also extra: Set<String> = []) -> Bool {
            said.indices.allSatisfy { skipped.contains($0) || pickWords.contains(said[$0]) || extra.contains(said[$0]) }
        }
        // "Option two", "number 2", "option for".
        if let label = said.firstIndex(where: optionLabels.contains), label + 1 < said.count {
            let next = said[label + 1]
            if let number = cardinal(next) ?? ordinals[next] ?? numberHomophones[next], others(without: [label, label + 1]) {
                return number
            }
        }
        // "The second one", "last", "first option".
        let ranked = said.indices.filter { ordinals[said[$0]] != nil }
        if ranked.count == 1, others(without: [ranked[0]], also: ["one"]) { return ordinals[said[ranked[0]]] }
        guard ranked.isEmpty else { return nil }
        // "Two", "pick 3".
        let counted = said.indices.filter { cardinal(said[$0]) != nil }
        if counted.count == 1, others(without: [counted[0]]) { return cardinal(said[counted[0]]) }
        return nil
    }

    private static func looseAnswer(_ said: [String], _ ask: PendingAsk) -> AskAnswer? {
        switch ask {
        case .approval:
            return verdict(said).map { $0 ? .approve : .deny }
        case .choice(let options):
            if let index = optionByWords(said, options) { return .option(index) }
            // "Yeah" to a Yes / No question.
            guard let yes = verdict(said) else { return nil }
            let leads = yes ? affirmativeLeads : negativeLeads
            let matches = options.indices.filter { index in
                // A bare yes never means "Okay, don't ship".
                if yes, negates(options[index]) { return false }
                return Words.texts(options[index]).first.map(leads.contains) ?? false
            }
            return matches.count == 1 ? .option(matches[0]) : nil
        }
    }

    private static let approvePhrases: [[String]] = [
        "approve", "approved", "approve it", "approve that", "approve this", "yes", "yeah", "yep", "yup", "sure",
        "ok", "okay", "go", "go ahead", "go for it", "do it", "do that", "allow", "allow it", "allow that",
        "accept", "accept it", "confirm", "confirmed", "sounds good", "looks good", "fine", "thats fine",
        "affirmative",
    ].map { $0.split(separator: " ").map(String.init) }

    private static let denyPhrases: [[String]] = [
        "deny", "denied", "deny it", "deny that", "deny this", "no", "nope", "nah", "no way", "no go", "no thanks",
        "no thank you", "reject",
        "reject it", "reject that", "decline", "decline it", "dont", "do not", "dont do it", "dont do that",
        "do not do it", "do not do that", "dont allow it", "dont allow that", "negative", "not now",
    ].map { $0.split(separator: " ").map(String.init) }

    private static let affirmativeLeads: Set<String> = ["yes", "yeah", "approve", "ok", "okay", "sure", "allow", "accept", "confirm", "go"]
    private static let negativeLeads: Set<String> = ["no", "nope", "deny", "reject", "decline", "dont", "cancel", "stop"]

    /// `true` for a yes, `false` for a no, `nil` for anything else. Only an utterance made of nothing but yes
    /// phrases approves ("yes go ahead"), so "yes but run the tests first" stays a message.
    private static func verdict(_ said: [String]) -> Bool? {
        guard said.count <= 6 else { return nil }
        if isMade(said[...], of: approvePhrases) { return true }
        if isMade(said[...], of: denyPhrases) { return false }
        return nil
    }

    private static func isMade(_ said: ArraySlice<String>, of phrases: [[String]]) -> Bool {
        if said.isEmpty { return true }
        return phrases.contains { said.starts(with: $0) && isMade(said.dropFirst($0.count), of: phrases) }
    }

    /// Words people wrap around an option's own words: "I think we should skip the flaky test".
    private static let optionLeadIns: Set<String> = pickWords.union([
        "we", "us", "let", "should", "do", "definitely", "probably", "just", "to", "this", "one", "an", "of",
    ])

    /// The one option whose words hold everything the person said, lead-ins aside: "skip it" picks "Skip the flaky
    /// test". `nil` when none does, or more than one ("merge" with "Merge now" and "Merge after review").
    private static func optionByWords(_ said: [String], _ options: [String]) -> Int? {
        guard said.count <= 12 else { return nil }
        // "With" is a lead-in ("go with the review"), except beside an option that says "without": then "ship with
        // tests" must not read as "ship without tests".
        let leadIns = options.contains { Words.texts($0).contains("without") } ? optionLeadIns.subtracting(["with"]) : optionLeadIns
        // A "not" turns words around, and which ones is beyond matching words: "don't ship" is neither "Yes, ship
        // without tests" nor "Ship, don't wait". So with a "not" from the person nothing is picked here, and an
        // option that says not to do something is never picked here: only its exact words, its number or a plain
        // "no" choose it.
        guard !said.contains(where: negators.contains) else { return nil }
        func pick(_ spoken: [String], numberless: Bool) -> Int? {
            guard !spoken.isEmpty else { return nil }
            let matches = options.indices.filter { index in
                if negates(options[index]) { return false }
                let words = Words.texts(options[index]).map { singular(numeral($0)) }
                if numberless, words.contains(where: { Int($0) != nil }) { return false }
                return spoken.allSatisfy { word in words.contains { Words.soundsLike(singular(numeral(word)), $0, minimumLength: 5) } }
            }
            return matches.count == 1 ? matches[0] : nil
        }
        // Beside an option with a number in it, "one" is first heard as the number: "run one" picks "Full, run 1 at
        // a time". Failing that it's a lead-in ("the lean one"), but then an option with a number is picked only when
        // a number was said: "run one" must not read as "Full, run 3 at a time".
        let numbered = options.contains { Words.texts($0).contains { Int(numeral($0)) != nil } }
        if numbered, said.contains("one"), let index = pick(said.filter { $0 == "one" || !leadIns.contains($0) }, numberless: false) {
            return index
        }
        let spoken = said.filter { !leadIns.contains($0) }
        let saysNumber = spoken.contains { Int(numeral($0)) != nil }
        return pick(spoken, numberless: said.contains("one") && !saysNumber)
    }

    private static let negators: Set<String> = [
        "not", "dont", "never", "wont", "cant", "doesnt", "shouldnt", "isnt", "no", "nope",
    ]

    /// Whether the option says not to do something: "Do not approve", "No deploy today". A "no" standing by itself
    /// ("No, hold off") is an answer, not a "not" for the words after it.
    private static func negates(_ option: String) -> Bool {
        let words = Words.split(option)
        return words.indices.contains { index in
            let word = words[index].text
            guard word == "no" || word == "nope" else { return negators.contains(word) }
            guard index + 1 < words.count else { return false }
            return option[words[index].range.upperBound..<words[index + 1].range.lowerBound].allSatisfy(\.isWhitespace)
        }
    }

    /// "Tests" for "test": a plural is the same word to the ear.
    private static func singular(_ word: String) -> String {
        word.count > 3 && word.hasSuffix("s") && !word.hasSuffix("ss") ? String(word.dropLast()) : word
    }

    // MARK: Bots

    private static let addressVerbs: Set<String> = ["tell", "ask", "to", "hey", "message", "ping"]
    private static let pronouns: Set<String> = [
        "me", "us", "him", "her", "them", "it", "you", "everyone", "everybody", "someone", "somebody",
    ]

    /// "Tell Atlas to ship it", "to Atlas: ship it", "ask Atlas …": the bot, and the words meant for it.
    private static func addressed(_ words: ArraySlice<Word>, bots: [String]) -> (bot: String, rest: ArraySlice<Word>)? {
        guard let verb = words.first?.text, addressVerbs.contains(verb) else { return nil }
        let after = words.dropFirst()
        // "To" starts plenty of plain sentences ("to be fair …"), and "ask me to …" is about the person, not a
        // bot: after either, only a name said exactly counts.
        let loose = verb != "to" && !(after.first.map { pronouns.contains($0.text) } ?? false)
        guard let hit = BotNames.match(after, in: bots, loose: loose) else { return nil }
        var rest = after.dropFirst(hit.count)
        if verb != "to", let next = rest.first?.text, next == "to" || next == "that" { rest = rest.dropFirst() }
        return (hit.name, rest)
    }

    /// "Switch to Atlas", "talk to Atlas".
    private static func switchTarget(_ words: ArraySlice<Word>, bots: [String]) -> String? {
        let said = words.map(\.text)
        guard said.count >= 3, ["switch", "talk", "change"].contains(said[0]), said[1] == "to" else { return nil }
        let after = words.dropFirst(2)
        guard let hit = BotNames.match(after, in: bots, loose: true), hit.count == after.count else { return nil }
        return hit.name
    }

    // MARK: Snapshots

    private static let lookQuestions: Set<String> = [
        "what am i looking at", "what do you see", "whats this", "what is this", "whats that", "what is that",
    ]

    private static let lookPhrases: [[String]] = [
        ["take", "a", "look", "at", "this"], ["take", "a", "look", "at", "that"], ["look", "at", "this"],
        ["look", "at", "that"], ["see", "this"], ["check", "this", "out"],
    ]

    private static let shutterVerbs: Set<String> = ["take", "snap", "grab", "send", "shoot", "capture"]
    private static let shots: Set<String> = ["picture", "photo", "pic", "snapshot", "shot", "image"]

    /// "Take a picture", "look at this", with the person's words about it as the caption. `nil` when it is no
    /// request for a picture, or when it names someone to send it to and no one bot answers to the name: a picture
    /// never goes to a lead the person didn't mean.
    private static func snapshot(_ transcript: String, _ words: ArraySlice<Word>, bots: [String], bot: String?) -> VoiceIntent? {
        var rest = words
        let opening = rest.prefix(2).map(\.text)
        if opening == ["can", "you"] || opening == ["could", "you"] { rest = rest.dropFirst(2) }
        let said = rest.map(\.text)

        // A question about what's in view is its own caption.
        if lookQuestions.contains(said.joined(separator: " ")) {
            return .snapshot(caption: Words.rest(of: transcript, from: rest), to: bot)
        }
        // "Look at this failing test" keeps its words: they read well beside the picture.
        if let look = lookPhrases.first(where: { said.starts(with: $0) }) {
            let extra = rest.dropFirst(look.count)
            // A lead already addressed ("tell Atlas to look at this …") gets it, whoever else is named after.
            guard bot == nil, let place = destination(transcript, in: extra, subject: false, sent: false, bots: bots) else {
                return .snapshot(caption: extra.isEmpty ? nil : Words.rest(of: transcript, from: rest), to: bot)
            }
            guard let name = place.bot else { return nil }
            let shown = rest[..<place.range.lowerBound]
            let kept = shown.count > look.count ? shown : []
            return .snapshot(caption: caption(transcript, kept, rest[place.range.upperBound...]), to: name)
        }
        if said == ["snapshot"] { return .snapshot(caption: nil, to: bot) }

        guard let verb = said.first, shutterVerbs.contains(verb) else { return nil }
        var taken = 1
        if taken < said.count, ["a", "another"].contains(said[taken]) { taken += 1 }
        guard taken < said.count, shots.contains(said[taken]) else { return nil }
        var tail = rest.dropFirst(taken + 1)
        func next(_ offset: Int = 0) -> String? { tail.dropFirst(offset).first?.text }
        // "Take a shot at fixing the tests" asks for no photograph: a "shot" is one only when it is "of" something.
        if said[taken] == "shot", next() != "of" { return nil }

        // "… of this" is the picture itself; "… of the whiteboard" says what it shows, and is kept as the caption.
        var subject = false
        if next() == "of" {
            let pointsAtIt = ["this", "that", "it"].contains(next(1) ?? "")
            let ends = next(2).map { ["and", "then", "to", "for"].contains($0) } ?? true
            subject = !(pointsAtIt && ends)
            tail = tail.dropFirst(subject ? 1 : 2)
        }
        // "… to Atlas", "… and send it to Atlas". A lead already addressed ("tell Atlas to take a picture …") gets
        // it, whoever else is named after.
        var target = bot
        var shown: ArraySlice<Word> = []
        if bot == nil, let place = destination(transcript, in: tail, subject: subject, sent: verb == "send", bots: bots) {
            guard let name = place.bot else { return nil }
            target = name
            shown = tail[..<place.range.lowerBound]
            tail = tail[place.range.upperBound...]
        }
        return .snapshot(caption: caption(transcript, captioned(shown), tail), to: target)
    }

    /// Words after which the rest is the caption for sure: "… and ask what it costs".
    private static let captionOpeners: Set<String> = ["ask", "tell", "say", "saying", "caption", "captioned"]

    /// Words that may start a question about the picture: "… of this cable, is it right for Atlas?".
    private static let questionWords: Set<String> = [
        "is", "are", "does", "do", "did", "can", "could", "should", "would", "will", "what", "whats", "why", "how",
        "who", "whos", "where", "when", "which", "if", "whether",
    ]

    /// Where in `words`, the words after the command, the person says who gets the picture, in this order:
    /// - "send it to Atlas" as a part of its own (first, after "and" or "then", after a comma, or before any caption
    ///   or question). It outranks a name before it: "… of the report for Engineering and send it to Atlas".
    /// - "to Atlas" or "for Atlas" right after the command, or anywhere in what the picture is of when `subject`
    ///   ("… of the invoice and receipt to Atlas"), up to where the caption starts ("… and ask what it costs").
    ///
    /// A bot named inside the caption is only a word of it. `bot` is `nil` when who gets the picture is unclear, and
    /// then none is taken: a name two bots share ("to Tern"), anyone after "send" who is no bot, two names, a name
    /// inside a question, or a name anywhere after a "not". `sent` when the command itself was "send a …".
    private static func destination(
        _ transcript: String, in words: ArraySlice<Word>, subject: Bool, sent: Bool, bots: [String]
    ) -> (range: Range<Int>, bot: String?)? {
        func text(_ index: Int) -> String? { index < words.endIndex ? words[index].text : nil }
        /// Whether the person paused before this word: a comma or a full stop sits in front of it.
        func opensPart(_ index: Int) -> Bool {
            guard index > words.startIndex else { return false }
            return transcript[words[index - 1].range.upperBound..<words[index].range.lowerBound].contains { ",.;:?!".contains($0) }
        }
        /// Whether the person said a "not" anywhere before this word: "… but don't send it to Atlas", "…, not for
        /// Atlas", "… without sending it to Atlas". No pause and no "and" after it makes the name safe again
        /// ("don't, um, send it to Atlas", "don't go ahead and send it to Atlas").
        func refused(before index: Int) -> Bool {
            words[..<index].contains { negators.contains($0.text) || $0.text == "without" || $0.text == "except" }
        }

        var caption = words.endIndex
        var question = words.endIndex
        for index in words.indices {
            let word = words[index].text
            let named = ["the", "a"].contains(text(index + 1) ?? "") ? 2 : 1
            if captionOpeners.contains(word) || (word == "with" && text(index + named) == "caption") {
                caption = index
                break
            }
            if question == words.endIndex, questionWords.contains(word) { question = index }
        }

        for start in words.indices {
            var index = start
            while let joiner = text(index), joiner == "and" || joiner == "then" { index += 1 }
            guard text(index) == "send", ["it", "this", "that"].contains(text(index + 1) ?? ""),
                  let marker = text(index + 2), marker == "to" || marker == "for" else { continue }
            // "Don't send it to Atlas" and "I don't want to send it to Atlas" name who must not get it.
            guard !refused(before: index) else { return (start..<words.endIndex, nil) }
            // "… and ask if I should send it to Atlas" is a question for the lead, not an order.
            guard index > start || start <= min(caption, question) || opensPart(start) else { continue }
            guard let hit = BotNames.match(words[(index + 3)...], in: bots, loose: true) else { return (start..<words.endIndex, nil) }
            return (start..<(index + 3 + hit.count), hit.name)
        }

        var found: (range: Range<Int>, bot: String?)?
        var index = words.startIndex
        let end = subject ? caption : min(index + 1, words.endIndex)
        while index < end {
            let word = words[index].text
            let name = words[(index + 1)...]
            let hit = word == "to" || word == "for" ? BotNames.match(name, in: bots, loose: true) : nil
            // "Send a photo of the bill to Olympus" names someone; "take a picture of the door to the garage"
            // does not.
            let names = hit != nil || (sent && word == "to")
                || ((word == "to" || word == "for") && BotNames.resembles(name.first, in: bots))
            guard names else {
                index += 1
                continue
            }
            guard let hit, found == nil, index < question, !refused(before: index) else { return (index..<words.endIndex, nil) }
            found = (index..<(index + 1 + hit.count), hit.name)
            index += 1 + hit.count
        }
        return found
    }

    /// The words to keep as a caption: without the "and ask …", "saying …" or "with the caption …" in front.
    private static func captioned(_ words: ArraySlice<Word>) -> ArraySlice<Word> {
        var tail = words
        func next(_ offset: Int = 0) -> String? { tail.dropFirst(offset).first?.text }
        func skip(_ words: Set<String>) { if let word = next(), words.contains(word) { tail = tail.dropFirst() } }
        skip(["and", "then"])
        switch next() {
        case "ask", "tell":
            tail = tail.dropFirst()
            skip(["them", "it", "him", "her"])
            skip(["to", "that"])
        case "say", "saying", "caption", "captioned":
            tail = tail.dropFirst()
        case "with":
            let named = ["the", "a"].contains(next(1) ?? "") ? 2 : 1
            if next(named) == "caption" { tail = tail.dropFirst(named + 1) }
        default:
            break
        }
        return tail
    }

    /// The caption from the words before the part that says who gets the picture, and the words after it.
    private static func caption(_ transcript: String, _ before: ArraySlice<Word>, _ after: ArraySlice<Word>) -> String? {
        let parts = [Words.span(of: transcript, before), Words.rest(of: transcript, from: captioned(after))].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: ". ")
    }
}

/// Matches what a recognizer heard against the bots' names.
enum BotNames {
    /// The bot named by the first words, and how many words its name took. Exact first ("fleet d" is "Fleetd"), then,
    /// when `loose`, the leading words of one bot's name ("tern" for "Tern Money") or a near miss ("turn" for "Tern").
    static func match(_ words: ArraySlice<Word>, in bots: [String], loose: Bool) -> (name: String, count: Int)? {
        let names = bots.map { (name: $0, key: Words.key($0), words: Words.texts($0)) }.filter { !$0.key.isEmpty }
        // A recognizer may split one name in two ("fleet d"), so look one word past the longest name.
        let limit = min((names.map(\.words.count).max() ?? 0) + 1, words.count)
        guard limit > 0 else { return nil }
        let counts = stride(from: limit, through: 1, by: -1)

        for count in counts {
            let heard = words.prefix(count).map(\.text).joined()
            if let hit = names.first(where: { $0.key == heard }) { return (hit.name, count) }
        }
        guard loose else { return nil }

        for count in counts {
            let heard = words.prefix(count).map(\.text)
            let hits = names.filter { $0.words.count > count && Array($0.words.prefix(count)) == heard }
            if hits.count == 1 { return (hits[0].name, count) }
        }

        // The closest near miss, by the share of the name that was misheard; the shorter run of words on a tie.
        var best: (name: String, count: Int, miss: Double)?
        var tied = false
        for count in 1...limit {
            let heard = words.prefix(count).map(\.text).joined()
            // A near miss takes no more words than the name has: "me to" is not a mishearing of "Meta".
            for candidate in names where count <= candidate.words.count && Words.soundsLike(heard, candidate.key, minimumLength: 4) {
                let miss = Double(Words.editDistance(heard, candidate.key)) / Double(candidate.key.count)
                if let current = best, miss >= current.miss {
                    if miss == current.miss, count == current.count, candidate.name != current.name { tied = true }
                    continue
                }
                best = (candidate.name, count, miss)
                tied = false
            }
        }
        guard let best, !tied else { return nil }
        return (best.name, best.count)
    }

    /// Whether `word` could be a try at a bot's name, even one that settles on no one bot ("tern" with Tern Money and
    /// Tern Travel).
    static func resembles(_ word: Word?, in bots: [String]) -> Bool {
        guard let word else { return false }
        return bots.contains { bot in
            Words.texts(bot).first.map { Words.soundsLike(word.text, $0, minimumLength: 4) } ?? false
        }
    }
}
