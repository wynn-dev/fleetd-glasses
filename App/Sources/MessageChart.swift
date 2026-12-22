import Charts
import FleetdKit
import SwiftUI

/// A chart card: its title, what its marks are, and the marks. A tap reads a point's numbers where the unit stands.
/// Lab only.
enum LabVariant {
    nonisolated(unsafe) static var on: Set<String> = Set((ProcessInfo.processInfo.environment["LAB_VARIANT"] ?? "").split(separator: ",").map(String.init))
    static func has(_ w: String) -> Bool { on.contains(w) }
}
extension View {
    @ViewBuilder func lab<V: View>(unless w: String, _ make: (Self) -> V) -> some View { if LabVariant.has(w) { self } else { make(self) } }
}

struct ChartCard: View {
    let chart: FleetdKit.Chart
    @State private var picked: Int?
    @State private var numbers = false
    @State private var drawn = !LabVariant.has("later")
    @ScaledMetric(relativeTo: .caption2) private var scale = 1.0

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 8) {
                VStack(alignment: .leading, spacing: 3) {
                    if let title = chart.title { CardTitle(words: title) }
                    reading
                }
                Spacer(minLength: 0)
                CardButton(icon: "tablecells", label: "Show the numbers") { numbers = true }
            }
            if chart.runsDown(at: scale) {
                ChartRows(chart: chart)
            } else {
                Group {
                    if drawn, !LabVariant.has("noplot") { ChartPlot(chart: chart, ticks: chart.ticks(at: scale), picked: $picked) } else { Color.clear }
                }
                .frame(height: 190)
                .onAppear { if !drawn { Task { drawn = true } } }
            }
            if chart.series.count > 1 { ChartLegend(chart: chart, picked: picked) }
        }
        .card()
        .sheet(isPresented: $numbers) {
            WideSheet(title: chart.title ?? "Numbers", copies: chart.table.copied) {
                TableGrid(header: chart.table.columns.map { AttributedString($0) }, rows: chart.table.rows.map { $0.map { AttributedString($0) } }, room: MessageLayout.screen - 32, inset: 16)
            }
        }
    }

    /// One line, always there: the unit, or the picked label and, for a single series, its number.
    private var reading: some View {
        Text(words)
            .font(.footnote.monospacedDigit())
            .foregroundStyle(Theme.secondary)
            .lineLimit(1)
            .contentTransition(.numericText())
    }

    private var words: String {
        guard let picked else { return chart.subtitle ?? chart.unit.map(Self.unitWords) ?? " " }
        guard chart.series.count == 1 else { return chart.x[picked] }
        return "\(chart.x[picked]): \(chart.reading(chart.series[0].values[picked]))"
    }

    private static func unitWords(_ unit: String) -> String {
        ["%": "Percent", "$": "US dollars", "€": "Euros", "ms": "Milliseconds", "s": "Seconds", "min": "Minutes"][unit] ?? unit.prefix(1).uppercased() + unit.dropFirst()
    }
}

extension TableCard {
    var copied: String { ([columns] + rows).map { $0.joined(separator: "\t") }.joined(separator: "\n") }
}

extension FleetdKit.Chart {
    /// A value with its unit: "$12", "4%", "18 orders".
    func reading(_ value: Double?) -> String {
        guard let value else { return "none" }
        let number = Self.number(value)
        switch unit {
        case nil, ""?: return number
        case "$"?, "€"?, "£"?: return value < 0 ? "-\(unit!)\(Self.number(-value))" : "\(unit!)\(number)"
        case "%"?, "×"?: return number + unit!
        default: return "\(number) \(unit!)"
        }
    }

    /// Bars whose labels an axis has no room for (names, not dates) run down the page instead, each under its label.
    /// `scale` is how much larger than usual the person reads.
    func runsDown(at scale: Double = 1) -> Bool {
        guard form == .bar, !stacked, x.count <= 12, series.allSatisfy({ $0.values.allSatisfy { ($0 ?? 0) >= 0 } }) else { return false }
        return sideways || (!labelsFit(scale) && longest > 3 && !x.contains { $0.contains(where: \.isNumber) })
    }

    private var longest: Int { x.map(\.count).max() ?? 0 }

    /// Five full weekdays, or seven short ones, are about as much as a phone fits side by side.
    private func labelsFit(_ scale: Double) -> Bool { Double(x.count * (longest + 3)) * scale <= 60 }

    /// The labels an axis has room for, evenly apart, the first always one of them.
    func ticks(at scale: Double = 1) -> [Int] {
        guard !labelsFit(scale) else { return Array(x.indices) }
        // Long labels need more room each.
        let usual = longest > 24 ? 1 : longest > 15 ? 2 : longest > 9 ? 3 : longest > 6 ? 4 : 5
        let count = max(1, Int(Double(usual) / max(1, scale)))
        let step = Int((Double(x.count) / Double(count)).rounded(.up))
        return Array(stride(from: 0, to: x.count, by: step))
    }
}

/// The marks' colours: one fixed order, checked for colour blindness on the card's own greys by day and at night.
enum ChartPalette {
    static let colors: [Color] = [
        Color(light: 0x2A78D6, dark: 0x3987E5), Color(light: 0xEB6834, dark: 0xD95926), Color(light: 0x1BAF7A, dark: 0x199E70), Color(light: 0xEDA100, dark: 0xC98500),
        Color(light: 0xE87BA4, dark: 0xD55181), Color(light: 0x008300, dark: 0x008300), Color(light: 0x4A3AA7, dark: 0x9085E9), Color(light: 0xE34948, dark: 0xE66767),
    ]
    /// Past the last colour a series is grey: its name and the numbers tell it apart.
    static func color(_ series: Int) -> Color { series < colors.count ? colors[series] : Theme.tertiary }
}

private struct LabScale: ViewModifier {
    let chart: FleetdKit.Chart
    static func step(_ c: FleetdKit.Chart) -> Double {
        let v = c.series.flatMap(\.values).compactMap(\.self); let top = max(v.max() ?? 1, 0.0001), low = c.form == .line ? (v.min() ?? 0) : 0
        let raw = (top - low) / 4, p = pow(10, floor(log10(max(raw, 1e-9)))), n = raw / p
        return (n <= 1 ? 1 : n <= 2 ? 2 : n <= 5 ? 5 : 10) * p
    }
    func body(content: Content) -> some View {
        if LabVariant.has("fixed") {
            let v = chart.series.flatMap(\.values).compactMap(\.self), s = Self.step(chart), low = chart.form == .line ? floor((v.min() ?? 0) / s) * s : 0
            content.chartYScale(domain: low...max(low + s, ceil((v.max() ?? 1) / s) * s))
        } else {
            content.chartYScale(domain: .automatic(includesZero: chart.form != .line))
        }
    }
}

private struct ChartPlot: View {
    let chart: FleetdKit.Chart
    let ticks: [Int]
    @Binding var picked: Int?

    private struct Mark: Identifiable {
        let id: Int
        let series: Int
        /// A line is broken where a number is missing: each stretch is a line of its own.
        let stretch: String
        let x: Int
        let value: Double
    }

    private var marks: [Mark] {
        var out: [Mark] = []
        for (at, series) in chart.series.enumerated() {
            var stretch = 0
            for (x, value) in series.values.enumerated() {
                guard let value else { stretch += 1; continue }
                out.append(Mark(id: out.count, series: at, stretch: "\(at).\(stretch)", x: x, value: value))
            }
        }
        return out
    }

    var body: some View {
        Charts.Chart {
            if let picked {
                RuleMark(x: .value("", Double(picked)))
                    .foregroundStyle(Theme.tertiary)
                    .lineStyle(StrokeStyle(lineWidth: 1))
            }
            ForEach(marks) { mark in
                let color = ChartPalette.color(mark.series)
                switch chart.form {
                case .bar:
                    bar(mark).foregroundStyle(color.opacity(picked == nil || picked == mark.x ? 1 : 0.4))
                case .line, .area:
                    if chart.form == .area {
                        AreaMark(x: .value("", Double(mark.x)), y: .value("", mark.value), series: .value("", mark.stretch), stacking: chart.stacked ? .standard : .unstacked)
                            .foregroundStyle(color.opacity(chart.stacked ? 0.35 : 0.12))
                    }
                    LineMark(x: .value("", Double(mark.x)), y: .value("", mark.value), series: .value("", mark.stretch))
                        .foregroundStyle(color)
                        .lineStyle(StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
                        .opacity(chart.form == .area && chart.stacked ? 0 : 1)
                    if picked == mark.x || alone(mark) {
                        PointMark(x: .value("", Double(mark.x)), y: .value("", mark.value))
                            .foregroundStyle(color)
                            .symbolSize(70)
                    }
                }
            }
        }
        .chartLegend(.hidden)
        .chartXScale(domain: domain)
        .modifier(LabScale(chart: chart))
        .lab(unless: "nox") { v in v
        .chartXAxis {
            AxisMarks(values: ticks.map(Double.init)) { value in
                // Plain words: a view in each label costs more than all the marks.
                AxisValueLabel(value.as(Double.self).flatMap { chart.x.indices.contains(Int($0)) ? chart.x[Int($0)] : nil } ?? "", anchor: anchor(value.index, of: ticks), collisionResolution: .disabled)
                    .font(.caption2)
                    .foregroundStyle(Theme.secondary)
            }
        }
        }
        .lab(unless: "noy") { v in v
        .chartYAxis {
            AxisMarks(position: .trailing, values: LabVariant.has("fixed") ? .stride(by: LabScale.step(chart)) : .automatic(desiredCount: 4)) { value in
                AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5)).foregroundStyle(Theme.separator)
                AxisValueLabel(value.as(Double.self).map { $0.formatted(.number.notation(.compactName).locale(Locale(identifier: "en_US"))) } ?? "")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(Theme.secondary)
            }
        }
        }
        .lab(unless: "nooverlay") { v in v
        .chartOverlay { proxy in
            GeometryReader { space in
                Color.clear
                    .contentShape(.rect)
                    .onTapGesture { at in pick(at, proxy, space) }
            }
        }
        }
        .lab(unless: "noextra") { v in v
        .sensoryFeedback(.selection, trigger: picked)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(spoken)
        }
    }

    @ChartContentBuilder private func bar(_ mark: Mark) -> some ChartContent {
        // Side by side in their label's room, 2 points apart, none over 24 wide.
        let groups = chart.stacked ? 1 : chart.series.count
        let room = (MessageLayout.width - 70) / CGFloat(chart.x.count)
        let width = max(1.5, min(24, (room * 0.72 - CGFloat(groups - 1) * 2) / CGFloat(groups)))
        let shift = chart.stacked ? 0 : (CGFloat(mark.series) - CGFloat(groups - 1) / 2) * (width + 2)
        let round = min(4, width / 2)
        if LabVariant.has("noclip") {
            BarMark(x: .value("", Double(mark.x)), y: .value("", mark.value), width: .fixed(width), stacking: chart.stacked ? .standard : .unstacked)
                .offset(x: shift)
        } else {
        BarMark(x: .value("", Double(mark.x)), y: .value("", mark.value), width: .fixed(width), stacking: chart.stacked ? .standard : .unstacked)
            .offset(x: shift)
            .clipShape(UnevenRoundedRectangle(cornerRadii: mark.value < 0 ? .init(bottomLeading: round, bottomTrailing: round) : .init(topLeading: round, topTrailing: round), style: .continuous))
        }
    }

    /// A number with none beside it draws no line: it needs a point.
    private func alone(_ mark: Mark) -> Bool {
        let values = chart.series[mark.series].values
        return (mark.x == 0 || values[mark.x - 1] == nil) && (mark.x + 1 == values.count || values[mark.x + 1] == nil)
    }

    private var domain: ClosedRange<Double> {
        let last = Double(max(0, chart.x.count - 1))
        return chart.form == .bar || last == 0 ? -0.5...(last + 0.5) : 0...last
    }

    private func anchor(_ index: Int, of ticks: [Int]) -> UnitPoint {
        guard chart.form != .bar, ticks.count > 1 else { return .top }
        return index == 0 ? .topLeading : ticks[index] == chart.x.count - 1 ? .topTrailing : .top
    }

    private func pick(_ at: CGPoint, _ proxy: ChartProxy, _ space: GeometryProxy) {
        guard let frame = proxy.plotFrame, let x = proxy.value(atX: at.x - space[frame].minX, as: Double.self) else { return }
        let nearest = min(max(0, Int(x.rounded())), chart.x.count - 1)
        withAnimation(.snappy(duration: 0.2)) { picked = picked == nearest ? nil : nearest }
    }

    /// Each series' first, highest and last: what a glance at it tells.
    private var spoken: String {
        let what = chart.form == .bar ? "Bar chart" : chart.form == .line ? "Line chart" : "Area chart"
        let told = chart.series.map { series in
            let known = series.values.enumerated().compactMap { at, value in value.map { (at, $0) } }
            guard let first = known.first, let last = known.last, let top = known.max(by: { $0.1 < $1.1 }) else { return "\(series.name), no numbers" }
            return "\(series.name) from \(chart.reading(first.1)) at \(chart.x[first.0]) to \(chart.reading(last.1)) at \(chart.x[last.0]), highest \(chart.reading(top.1)) at \(chart.x[top.0])"
        }
        return ([what] + told).joined(separator: ". ")
    }
}

/// Bars down the page: a label, its bars at their share of the longest, and their numbers.
private struct ChartRows: View {
    let chart: FleetdKit.Chart
    @ScaledMetric(relativeTo: .caption) private var number = 64.0

    var body: some View {
        let top = max(chart.series.flatMap(\.values).compactMap(\.self).max() ?? 0, .leastNonzeroMagnitude)
        VStack(alignment: .leading, spacing: 12) {
            ForEach(chart.x.indices, id: \.self) { x in
                VStack(alignment: .leading, spacing: 5) {
                    HStack(alignment: .firstTextBaseline) {
                        Text(chart.x[x]).foregroundStyle(Theme.label).lineLimit(2)
                        Spacer(minLength: 8)
                        if chart.series.count == 1 { Text(chart.reading(chart.series[0].values[x])).foregroundStyle(Theme.secondary).monospacedDigit() }
                    }
                    .font(.footnote)
                    ForEach(chart.series.indices, id: \.self) { at in
                        HStack(spacing: 8) {
                            Share(of: (chart.series[at].values[x] ?? 0) / top, color: ChartPalette.color(at))
                            if chart.series.count > 1 {
                                Text(chart.reading(chart.series[at].values[x])).font(.caption.monospacedDigit()).foregroundStyle(Theme.secondary)
                                    .frame(width: number, alignment: .trailing)
                            }
                        }
                    }
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("\(chart.x[x]): " + chart.series.map { (chart.series.count > 1 ? "\($0.name) " : "") + chart.reading($0.values[x]) }.joined(separator: ", "))
            }
        }
    }

    private struct Share: View {
        let share: Double
        let color: Color

        init(of share: Double, color: Color) {
            self.share = share
            self.color = color
        }

        var body: some View {
            Color.clear.frame(height: 8).overlay(alignment: .leading) {
                GeometryReader { room in
                    UnevenRoundedRectangle(bottomTrailingRadius: 4, topTrailingRadius: 4, style: .continuous).fill(color)
                        .frame(width: share > 0 ? max(2, room.size.width * share) : 0)
                }
            }
        }
    }
}

/// The series' names beside their colours, and their numbers at the picked label.
private struct ChartLegend: View {
    let chart: FleetdKit.Chart
    let picked: Int?

    var body: some View {
        FlowLayout(gap: 14, lead: 6) {
            ForEach(chart.series.indices, id: \.self) { at in
                HStack(spacing: 6) {
                    RoundedRectangle(cornerRadius: 2.5, style: .continuous).fill(ChartPalette.color(at)).frame(width: 9, height: 9)
                    Text(chart.series[at].name).foregroundStyle(Theme.secondary)
                    // Room for its number is kept, so a tap moves nothing.
                    ZStack(alignment: .leading) {
                        Text(widest(at)).hidden()
                        if let picked { Text(chart.reading(chart.series[at].values[picked])).foregroundStyle(Theme.label) }
                    }
                    .monospacedDigit()
                }
                .font(.caption)
                .accessibilityElement(children: .combine)
            }
        }
    }

    private func widest(_ series: Int) -> String {
        chart.series[series].values.map { chart.reading($0) }.max { $0.count < $1.count } ?? ""
    }
}

/// One after another, onto a new line when the room ends.
struct FlowLayout: Layout {
    var gap: CGFloat = 8
    var lead: CGFloat = 8

    private func rows(_ width: CGFloat, _ subviews: Subviews) -> (places: [CGPoint], size: CGSize) {
        var places: [CGPoint] = []
        var x: CGFloat = 0, y: CGFloat = 0, tall: CGFloat = 0, wide: CGFloat = 0
        for view in subviews {
            let size = view.sizeThatFits(.unspecified)
            if x > 0, x + size.width > width { x = 0; y += tall + lead; tall = 0 }
            places.append(CGPoint(x: x, y: y))
            x += size.width + gap
            wide = max(wide, x - gap)
            tall = max(tall, size.height)
        }
        return (places, CGSize(width: wide, height: y + tall))
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize { rows(proposal.width ?? .infinity, subviews).size }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (view, at) in zip(subviews, rows(bounds.width, subviews).places) {
            view.place(at: CGPoint(x: bounds.minX + at.x, y: bounds.minY + at.y), proposal: ProposedViewSize(width: min(bounds.width, view.sizeThatFits(.unspecified).width), height: nil))
        }
    }
}
