import Foundation

// The cards a lead puts in a message, as the workspace's contracts name them. Each is read warily: a card that breaks
// a rule, or a kind this build doesn't know, becomes `other` with the words it holds, and never fails its message.

/// A picture, with its size when the workspace knows it, so its box is right before it loads.
public struct Picture: Equatable, Hashable, Sendable, Identifiable {
    public let attachmentId: String
    public var name: String?
    public var mime: String?
    public var bytes: Int?
    public var width: Int?
    public var height: Int?
    public var caption: String?

    public var id: String { attachmentId }

    public init(attachmentId: String, name: String? = nil, mime: String? = nil, bytes: Int? = nil, width: Int? = nil, height: Int? = nil, caption: String? = nil) {
        self.attachmentId = attachmentId
        self.name = name
        self.mime = mime
        self.bytes = bytes
        self.width = width
        self.height = height
        self.caption = caption
    }

    public init(_ file: AttachmentRef) {
        self.init(attachmentId: file.attachmentId, name: file.name, mime: file.mime, bytes: file.bytes, width: file.width, height: file.height)
    }
}

public struct Chart: Equatable, Sendable {
    public enum Form: String, Sendable { case line, bar, area }

    public struct Series: Equatable, Sendable {
        public let name: String
        /// One per label of `x`; nil where there is no number.
        public let values: [Double?]

        public init(name: String, values: [Double?]) {
            self.name = name
            self.values = values
        }
    }

    public let form: Form
    public var title: String?
    public var subtitle: String?
    public let x: [String]
    public let series: [Series]
    public var unit: String?
    /// Bars or areas stacked on each other (a report's).
    public var stacked = false
    /// Bars asked for down the page, a label over each.
    public var sideways = false

    public init(form: Form, title: String? = nil, subtitle: String? = nil, x: [String], series: [Series], unit: String? = nil, stacked: Bool = false, sideways: Bool = false) {
        self.form = form
        self.title = title
        self.subtitle = subtitle
        self.x = x
        self.series = series
        self.unit = unit
        self.stacked = stacked
        self.sideways = sideways
    }

    /// Its numbers as a table: a label a row, a series a column.
    public var table: TableCard {
        TableCard(title: title, columns: [""] + series.map(\.name), rows: x.enumerated().map { i, label in
            [label] + series.map { $0.values[i].map { Self.number($0) } ?? "" }
        })
    }

    /// Every digit it was given: two numbers never read alike.
    public static func number(_ value: Double) -> String {
        value.formatted(.number.precision(.significantDigits(1...15)).locale(Locale(identifier: "en_US")))
    }
}

public struct TableCard: Equatable, Sendable {
    public var title: String?
    /// What its numbers or its parts need said, under the title.
    public var note: String?
    public let columns: [String]
    /// Each as long as `columns`.
    public let rows: [[String]]

    public init(title: String? = nil, note: String? = nil, columns: [String], rows: [[String]]) {
        self.title = title
        self.note = note
        self.columns = columns
        self.rows = rows.map { row in (0..<columns.count).map { $0 < row.count ? row[$0] : "" } }
    }
}

public struct Checklist: Equatable, Sendable {
    public struct Item: Equatable, Sendable {
        public let text: String
        public let done: Bool

        public init(text: String, done: Bool) {
            self.text = text
            self.done = done
        }
    }

    public var title: String?
    public let items: [Item]

    public init(title: String? = nil, items: [Item]) {
        self.title = title
        self.items = items
    }
}

public struct PullRequestRef: Equatable, Hashable, Sendable {
    public let repo: String
    public let number: Int
    /// What the lead called it, until its own title is known.
    public var title: String?

    public init(repo: String, number: Int, title: String? = nil) {
        self.repo = repo
        self.number = number
        self.title = title
    }

    /// What it is called: its title on GitHub now, else the one the card came with.
    public func title(now live: PullRequest?) -> String {
        if let title = live?.title, !title.isEmpty, title != "PR #\(number)" { return title }
        return title ?? "Pull request \(number)"
    }

    /// Its page on GitHub; nil when `repo` isn't an owner and a name.
    public var url: URL? {
        guard repo.wholeMatch(of: /[A-Za-z0-9_.-]+\/[A-Za-z0-9_.-]+/) != nil, number > 0 else { return nil }
        return URL(string: "https://github.com/\(repo)/pull/\(number)")
    }
}

/// One line of a file's diff.
public struct DiffLine: Equatable, Sendable, Decodable {
    public enum Kind: String, Sendable, Decodable { case context, add, del, hunk }

    public let kind: Kind
    public let text: String
    public let old: Int?
    public let new: Int?
    /// Whether the workspace sent only the start of a long line.
    public let cut: Bool

    public init(kind: Kind, text: String, old: Int? = nil, new: Int? = nil, cut: Bool = false) {
        self.kind = kind
        self.text = text
        self.old = old
        self.new = new
        self.cut = cut
    }

    private enum Keys: String, CodingKey { case kind, text, old, new, cut }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Keys.self)
        kind = (try? c.decode(Kind.self, forKey: .kind)) ?? .context
        text = try c.decode(String.self, forKey: .text)
        old = try? c.decode(Int.self, forKey: .old)
        new = try? c.decode(Int.self, forKey: .new)
        cut = (try? c.decode(Bool.self, forKey: .cut)) ?? false
    }
}

public struct DiffFile: Equatable, Sendable, Identifiable {
    public let path: String
    public let lines: [DiffLine]

    public var id: String { path }
    public var added: Int { lines.count { $0.kind == .add } }
    public var removed: Int { lines.count { $0.kind == .del } }
    public var name: String { path.split(separator: "/").last.map(String.init) ?? path }

    public init(path: String, lines: [DiffLine]) {
        self.path = path
        self.lines = lines
    }

    /// From unified-diff hunks, each from its `@@` line.
    public init(path: String, hunks: [String]) {
        var lines: [DiffLine] = []
        for hunk in hunks {
            var old: Int?, new: Int?
            for line in hunk.trimmingCharacters(in: .newlines).components(separatedBy: "\n") {
                if let at = line.firstMatch(of: /^@@+ -(\d+)(?:,\d+)? \+(\d+)(?:,\d+)? @@+ ?(.*)/) {
                    old = Int(at.output.1)
                    new = Int(at.output.2)
                    lines.append(DiffLine(kind: .hunk, text: String(at.output.3), old: old, new: new))
                } else if line.hasPrefix("@@") {
                    lines.append(DiffLine(kind: .hunk, text: ""))
                } else if line.hasPrefix("+") {
                    lines.append(DiffLine(kind: .add, text: String(line.dropFirst()), new: new))
                    new = new.map { $0 + 1 }
                } else if line.hasPrefix("-") {
                    lines.append(DiffLine(kind: .del, text: String(line.dropFirst()), old: old))
                    old = old.map { $0 + 1 }
                } else if !line.hasPrefix("\\") {
                    lines.append(DiffLine(kind: .context, text: String(line.dropFirst()), old: old, new: new))
                    old = old.map { $0 + 1 }
                    new = new.map { $0 + 1 }
                }
            }
        }
        self.init(path: path, lines: lines)
    }
}

public struct DiffCard: Equatable, Sendable {
    public enum Source: Equatable, Sendable {
        case files([DiffFile])
        case pullRequest(PullRequestRef)
    }

    public var title: String?
    public let source: Source

    public init(title: String? = nil, source: Source) {
        self.title = title
        self.source = source
    }
}

/// A report an agent published: `artifact:[<bot>/]<name>[@<version>]`.
public struct ReportRef: Equatable, Hashable, Sendable, Identifiable {
    /// Another bot's: its id, or its title as lowercase hyphened words.
    public var bot: String?
    public let name: String
    public var version: Int?
    public var title: String?

    public init(bot: String? = nil, name: String, version: Int? = nil, title: String? = nil) {
        self.bot = bot
        self.name = name
        self.version = version
        self.title = title
    }

    public var id: Self { self }

    /// From an `artifact:` link; nil for anything else.
    public init?(link: String, title: String? = nil) {
        guard let m = link.wholeMatch(of: /artifact:(?:([A-Za-z0-9][A-Za-z0-9_.\-]{0,63})\/)?([a-z0-9]+(?:-[a-z0-9]+)*)(?:@([1-9]\d{0,8}))?/) else { return nil }
        self.init(bot: m.output.1.map(String.init), name: String(m.output.2), version: m.output.3.flatMap { Int($0) }, title: title)
    }

    /// Its title, or its name as words.
    public var heading: String {
        if let title, !title.isEmpty, !title.hasPrefix("artifact:") { return title }
        let words = name.replacingOccurrences(of: "-", with: " ")
        return words.prefix(1).uppercased() + words.dropFirst()
    }
}

/// A server an agent shares, opened through a link the workspace gives out when it is tapped.
public struct PreviewRef: Equatable, Hashable, Sendable {
    public let name: String
    public var label: String?

    public init(name: String, label: String? = nil) {
        self.name = name
        self.label = label
    }
}

/// A card in a lead's message, besides a question and a picture.
public enum Card: Equatable, Sendable {
    case chart(Chart)
    case table(TableCard)
    case checklist(Checklist)
    case diff(DiffCard)
    case pullRequest(PullRequestRef)
    /// An agent's work, by its task's id; nil for one named by its session alone.
    case agent(taskId: String?)
    case file(Picture)
    case clip(Picture)
    case preview(PreviewRef)
    /// A kind this build doesn't know, or a card that broke a rule: the words it holds, a line each.
    case other(kind: String, words: [String])

    /// What it is in a few words, for where it can't be drawn (the glasses, VoiceOver, a preview line).
    public var summary: String {
        func named(_ what: String, _ title: String?) -> String { title.flatMap { $0.isEmpty ? nil : "\(what): \($0)" } ?? what }
        switch self {
        case .chart(let chart): return named("Chart", chart.title)
        case .table(let table): return named("Table", table.title)
        case .checklist(let list): return named("Checklist", list.title) + ", \(list.items.count { $0.done }) of \(list.items.count) done"
        case .diff(let diff):
            if case .files(let files) = diff.source { return named("Changes", diff.title ?? files.first?.name) }
            return named("Changes", diff.title)
        case .pullRequest(let pr): return named("Pull request \(pr.number)", pr.title)
        case .agent: return "An agent's work"
        case .file(let file): return named("File", file.name)
        case .clip(let clip): return named("Clip", clip.caption ?? clip.name)
        case .preview(let preview): return named("Preview", preview.label ?? preview.name)
        case .other(_, let words): return words.first ?? "A card"
        }
    }
}

/// A block of a lead's message.
public enum ChatBlock: Decodable, Sendable, Equatable {
    /// A question with buttons: `options`, or Approve and Deny without them. Answered by a chat reply whose text is
    /// the button's label.
    case ask(question: String, options: [String])
    case image(Picture)
    case card(Card)

    public init(from decoder: Decoder) throws {
        if let block = try? Wire(from: decoder).block { self = block; return }
        self = Self.words(of: try JSONValue(from: decoder))
    }

    /// From a block's own JSON; nil when it isn't an object.
    public init?(json: String) {
        let data = Data(json.utf8)
        guard case .object? = try? JSONDecoder().decode(JSONValue.self, from: data),
              let block = try? JSONDecoder().decode(ChatBlock.self, from: data) else { return nil }
        self = block
    }

    private static func words(of value: JSONValue) -> ChatBlock {
        .card(.other(kind: value["kind"]?.string ?? "", words: BlockWords.lines(value)))
    }
}

/// A block as it comes. `block` is nil when it isn't one this build draws, or lacks what its kind needs.
private struct Wire: Decodable {
    let block: ChatBlock?

    private enum Keys: String, CodingKey {
        case v, kind, question, options, attachmentId, name, mime, bytes, width, height, caption, chart, title, unit, x, series
        case columns, rows, items, files, pr, repo, number, taskId, threadRef, label
    }

    private struct Series: Decodable {
        let name: String?
        let values: [Double?]
    }

    private struct Item: Decodable {
        let text: String
        let done: Bool?
    }

    private struct File: Decodable {
        let path: String
        let hunks: [String]
    }

    private struct PR: Decodable {
        let repo: String
        let number: Int
        let title: String?
        var ref: PullRequestRef? { PullRequestRef(repo: repo, number: number, title: title).url == nil ? nil : PullRequestRef(repo: repo, number: number, title: title) }
    }

    /// A cell as text, a number written as one.
    private struct Cell: Decodable {
        let text: String
        init(from decoder: Decoder) throws {
            let c = try decoder.singleValueContainer()
            if let s = try? c.decode(String.self) { text = s } else if let n = try? c.decode(Double.self) { text = Chart.number(n) } else { text = "" }
        }
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Keys.self)
        func text(_ key: Keys) -> String? { (try? c.decode(String.self, forKey: key)).flatMap { $0.isEmpty ? nil : $0 } }
        func count(_ key: Keys) -> Int? { (try? c.decode(Int.self, forKey: key)).flatMap { $0 > 0 ? $0 : nil } }
        // A newer version of a kind may mean something else by the same fields.
        guard (try? c.decode(Int.self, forKey: .v)) ?? 1 == 1 else { block = nil; return }
        var file: Picture? {
            text(.attachmentId).map { Picture(attachmentId: $0, name: text(.name), mime: text(.mime), bytes: count(.bytes), width: count(.width), height: count(.height), caption: text(.caption)) }
        }
        switch text(.kind) {
        case "ask":
            guard let question = text(.question) else { block = nil; return }
            // Options it can't read aren't Approve and Deny: only a card without any is.
            if c.contains(.options), (try? c.decodeNil(forKey: .options)) != true {
                guard let options = try? c.decode([String].self, forKey: .options) else { block = nil; return }
                block = .ask(question: question, options: options)
            } else {
                block = .ask(question: question, options: ["Approve", "Deny"])
            }
        case "image":
            block = file.map { .image($0) }
        case "clip":
            block = file.map { .card(.clip($0)) }
        case "file":
            block = file.map { .card(.file($0)) }
        case "chart":
            guard let x = try? c.decode([Cell].self, forKey: .x).map(\.text), !x.isEmpty,
                  let form = text(.chart).flatMap(Chart.Form.init),
                  let series = try? c.decode([Series].self, forKey: .series), !series.isEmpty,
                  series.contains(where: { $0.values.contains { $0 != nil } }) else { block = nil; return }
            block = .card(.chart(Chart(form: form, title: text(.title), x: x, series: series.enumerated().map { at, one in
                Chart.Series(name: one.name.flatMap { $0.isEmpty ? nil : $0 } ?? "Series \(at + 1)", values: x.indices.map { $0 < one.values.count ? one.values[$0] : nil })
            }, unit: text(.unit))))
        case "table":
            guard let columns = try? c.decode([Cell].self, forKey: .columns).map(\.text), !columns.isEmpty,
                  let rows = try? c.decode([[Cell]].self, forKey: .rows) else { block = nil; return }
            block = .card(.table(TableCard(title: text(.title), columns: columns, rows: rows.map { $0.map(\.text) })))
        case "checklist":
            guard let items = try? c.decode([Item].self, forKey: .items), !items.isEmpty else { block = nil; return }
            block = .card(.checklist(Checklist(title: text(.title), items: items.map { .init(text: $0.text, done: $0.done == true) })))
        case "pr":
            block = (try? PR(from: decoder))?.ref.map { .card(.pullRequest($0)) }
        case "diff":
            if let files = try? c.decode([File].self, forKey: .files), !files.isEmpty {
                block = .card(.diff(DiffCard(title: text(.title), source: .files(files.map { DiffFile(path: $0.path, hunks: $0.hunks) }))))
            } else {
                block = (try? c.decode(PR.self, forKey: .pr))?.ref.map { .card(.diff(DiffCard(title: text(.title), source: .pullRequest($0)))) }
            }
        case "agent":
            block = text(.taskId) != nil || c.contains(.threadRef) ? .card(.agent(taskId: text(.taskId))) : nil
        case "preview":
            block = text(.name).map { .card(.preview(PreviewRef(name: $0, label: text(.label)))) }
        default:
            block = nil
        }
    }
}

/// The words in a block that can't be drawn, a line each: never its JSON, never its ids.
enum BlockWords {
    static func lines(_ block: JSONValue) -> [String] {
        guard case .object(let fields) = block else { return [] }
        var out = [text(fields["title"])]
        switch fields["kind"]?.string {
        case "table":
            out.append(row(fields["columns"]))
            out += list(fields["rows"]).map(row)
        case "checklist":
            out += list(fields["items"]).map { text($0["text"] ?? $0) }
        case "chart":
            let series = list(fields["series"])
            for (at, label) in list(fields["x"]).enumerated() {
                let values = series.compactMap { one -> String? in
                    let values = list(one["values"])
                    guard at < values.count, !text(values[at]).isEmpty else { return nil }
                    return series.count > 1 ? "\(text(one["name"])) \(text(values[at]))".trimmingCharacters(in: .whitespaces) : text(values[at])
                }
                out.append([text(label), values.joined(separator: ", ")].filter { !$0.isEmpty }.joined(separator: ": "))
            }
        default:
            // In a steady order, what reads as a sentence first.
            let first = ["question", "text", "caption", "label", "name", "summary", "body"]
            let hidden = fields.keys.filter { ["v", "kind", "title"].contains($0) || $0.hasSuffix("Id") || $0.hasSuffix("Ref") }
            let keys = first.filter { fields[$0] != nil } + fields.keys.filter { !first.contains($0) && !hidden.contains($0) }.sorted()
            for key in keys {
                if case .array(let values)? = fields[key] {
                    out += values.map { value in
                        if case .object(let item) = value { return text(item["text"] ?? item["title"] ?? item["name"] ?? item["label"]) }
                        if case .array = value { return row(value) }
                        return text(value)
                    }
                } else {
                    out.append(text(fields[key]))
                }
            }
        }
        out = out.filter { !$0.isEmpty }
        return out.count > 40 ? Array(out.prefix(39)) + ["…"] : out
    }

    private static func list(_ value: JSONValue?) -> [JSONValue] {
        if case .array(let values)? = value { values } else { [] }
    }

    private static func row(_ value: JSONValue?) -> String {
        list(value).map { text($0) }.filter { !$0.isEmpty }.joined(separator: ", ")
    }

    private static func text(_ value: JSONValue?) -> String {
        switch value {
        case .string(let s)?:
            let line = s.split(whereSeparator: \.isWhitespace).joined(separator: " ")
            return line.count > 300 ? line.prefix(299) + "…" : line
        case .number(let n)?: return Chart.number(n)
        default: return ""
        }
    }
}
