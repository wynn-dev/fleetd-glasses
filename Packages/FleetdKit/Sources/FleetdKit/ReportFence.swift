import Foundation

/// A drawing in a report: a fenced block named `chart`, `stats`, `checks`, `heatmap` or `diagram` whose body is its data.
/// One that breaks a rule is its data as a table when it reads as one, and never breaks the report.
public enum ReportFence: Equatable, Sendable {
    public struct Stat: Equatable, Sendable {
        public enum Tone: Sendable { case good, bad, neutral }
        public let label: String
        public let value: String
        public let change: String?
        public let tone: Tone
        public let note: String?
        public let spark: [Double]
    }

    public struct Check: Equatable, Sendable {
        public enum Status: String, Sendable { case pass, fail, warn }
        public let label: String
        public let status: Status
        public let note: String?
    }

    case chart(Chart)
    case stats(title: String?, [Stat])
    case checks(title: String?, [Check])
    case table(TableCard)
    /// A diagram's parts, then its connections.
    case tables([TableCard])
    case broken

    static let kinds: Set<String> = ["chart", "stats", "checks", "heatmap", "diagram"]

    /// nil when the fence is plain code.
    public init?(language: String?, body: String) {
        guard let kind = language?.lowercased(), Self.kinds.contains(kind) else { return nil }
        guard let json = try? JSONDecoder().decode(JSONValue.self, from: Data(body.utf8)) else { self = .broken; return }
        let drawn: ReportFence? = switch kind {
        case "chart": Self.chart(json)
        case "stats": Self.stats(json)
        case "checks": Self.checks(json)
        case "heatmap": Self.heatmap(json)
        default: Self.diagram(json)
        }
        self = drawn ?? Self.table(json) ?? .broken
    }

    private static func chart(_ json: JSONValue) -> ReportFence? {
        let x = json["x"].list.map(\.words)
        let series = json["series"].list.compactMap { one -> Chart.Series? in
            let values = one["values"].list.map(\.double)
            return values.count == x.count && !values.contains(nil) ? Chart.Series(name: one["name"].words, values: values) : nil
        }
        guard let form = Chart.Form(rawValue: (json["chart"] ?? json["type"])?.string ?? "line"), !x.isEmpty, !series.isEmpty, series.count == json["series"].list.count else { return nil }
        return .chart(Chart(form: form, title: json["title"].filled, subtitle: json["subtitle"].filled, x: x, series: series, unit: json["unit"].filled, stacked: json["stacked"] == .bool(true) && form != .line, sideways: json["horizontal"] == .bool(true)))
    }

    private static func stats(_ json: JSONValue) -> ReportFence? {
        let tiles = tiles(json, "tiles")
        let stats = tiles.compactMap { tile -> Stat? in
            guard let label = tile["label"].filled, let value = tile["value"].filled else { return nil }
            var change = tile["delta"].filled
            if let number = tile["delta"]?.double { change = number > 0 ? "+\(Chart.number(number))" : Chart.number(number) }
            let rising = change.flatMap(\.first).map { "+▲↑".contains($0) ? 1 : "-−–▼↓".contains($0) ? -1 : 0 } ?? 0
            let better = tile["good"]?.string ?? "up"
            let tone: Stat.Tone = rising == 0 || better == "none" ? .neutral : (rising > 0) == (better == "up") ? .good : .bad
            return Stat(label: label, value: value, change: change, tone: tone, note: tile["note"].filled, spark: tile["spark"].list.compactMap(\.double))
        }
        return stats.isEmpty || stats.count != tiles.count ? nil : .stats(title: json["title"].filled, stats)
    }

    private static func checks(_ json: JSONValue) -> ReportFence? {
        let items = tiles(json, "items")
        let checks = items.compactMap { item -> Check? in
            guard let label = item["label"].filled, let status = item["status"]?.string.flatMap(Check.Status.init) else { return nil }
            return Check(label: label, status: status, note: item["note"].filled)
        }
        return checks.isEmpty || checks.count != items.count ? nil : .checks(title: json["title"].filled, checks)
    }

    private static func heatmap(_ json: JSONValue) -> ReportFence? {
        let rows = json["rows"].list.map(\.words), columns = json["columns"].list.map(\.words), values = json["values"].list
        guard !rows.isEmpty, !columns.isEmpty, values.count == rows.count else { return nil }
        let scale = [json["low"].filled.map { "Low: \($0)" }, json["high"].filled.map { "High: \($0)" }].compactMap(\.self).joined(separator: ", ")
        let note = [json["subtitle"].filled, json["unit"].filled.map { "In \($0)" }, scale.isEmpty ? nil : scale].compactMap(\.self)
        return .table(TableCard(title: json["title"].filled, note: note.isEmpty ? nil : note.joined(separator: "\n"), columns: [""] + columns, rows: zip(rows, values).map { [$0] + Optional($1).list.map(\.words) }))
    }

    /// Its connections in words, a row each; before them its parts, when they say more than the connections do.
    private static func diagram(_ json: JSONValue) -> ReportFence? {
        func id(_ one: JSONValue) -> String { one.string ?? (one["id"] ?? one["label"]).words }
        let groups = Dictionary(json["groups"].list.map { (id($0), $0["label"].filled ?? id($0)) }) { first, _ in first }
        let parts = json["nodes"].list.map { node in
            let group = node["group"].filled
            return (id: id(node), name: node["label"].filled ?? id(node), what: node["sub"].words, group: group.map { groups[$0] ?? $0 } ?? "")
        }
        guard !parts.isEmpty else { return nil }
        let names = Dictionary(parts.map { ($0.id, $0.name) }) { _, last in last }
        let edges = json["edges"].list.compactMap { edge -> (from: String, to: String, what: String)? in
            guard let from = edge["from"]?.string, let to = edge["to"]?.string else { return nil }
            return (from, to, edge["label"].words)
        }
        let title = json["title"].filled, note = json["subtitle"].filled
        var tables: [TableCard] = []
        let joined = Set(edges.flatMap { [$0.from, $0.to] })
        if parts.contains(where: { !joined.contains($0.id) || !$0.what.isEmpty || !$0.group.isEmpty }) {
            let told = parts.contains { !$0.what.isEmpty }, grouped = parts.contains { !$0.group.isEmpty }
            tables.append(TableCard(title: title, note: note, columns: ["Part"] + (told ? ["What it is"] : []) + (grouped ? ["Group"] : []), rows: parts.map { [$0.name] + (told ? [$0.what] : []) + (grouped ? [$0.group] : []) }))
        }
        if !edges.isEmpty {
            let labelled = edges.contains { !$0.what.isEmpty }, first = tables.isEmpty
            tables.append(TableCard(title: first ? title : nil, note: first ? note : nil, columns: ["From", "To"] + (labelled ? ["What"] : []), rows: edges.map { [names[$0.from] ?? $0.from, names[$0.to] ?? $0.to, $0.what] }))
        }
        return tables.count == 1 ? .table(tables[0]) : .tables(tables)
    }

    private static func tiles(_ json: JSONValue, _ key: String) -> [JSONValue] {
        if case .array(let items) = json { items } else { json[key].list }
    }

    /// The data of a drawing that broke a rule, when a table holds it.
    private static func table(_ json: JSONValue) -> ReportFence? {
        let title = json["title"].filled
        let x = json["x"].list.map(\.words)
        let series = json["series"].list
        if !x.isEmpty, !series.isEmpty {
            return .table(TableCard(title: title, columns: [""] + series.map { $0["name"].words }, rows: x.enumerated().map { at, label in
                [label] + series.map { let values = $0["values"].list; return at < values.count ? values[at].words : "" }
            }))
        }
        let items = [tiles(json, "tiles"), tiles(json, "items"), json["nodes"].list].first { !$0.isEmpty } ?? []
        var columns: [String] = []
        for case .object(let fields) in items { for key in fields.keys.sorted() where !columns.contains(key) { columns.append(key) } }
        guard !columns.isEmpty else { return nil }
        // What names a row comes first.
        columns.sort { ($0 == "label" ? 0 : 1, $0) < ($1 == "label" ? 0 : 1, $1) }
        return .table(TableCard(title: title, columns: columns.map { $0.prefix(1).uppercased() + $0.dropFirst() }, rows: items.map { item in columns.map { item[$0].words } }))
    }
}

private extension JSONValue {
    var double: Double? { if case .number(let n) = self { n } else { nil } }

    var words: String {
        switch self {
        case .string(let s): s.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        case .number(let n): Chart.number(n)
        default: ""
        }
    }
}

private extension JSONValue? {
    var list: [JSONValue] { if case .array(let values)? = self { values } else { [] } }
    var words: String { self?.words ?? "" }
    var filled: String? { words.isEmpty ? nil : words }
}
