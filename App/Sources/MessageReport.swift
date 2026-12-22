import FleetdKit
import SwiftUI

/// The report a system message says was published.
struct MessageReport: View {
    let message: ChatMessage
    let workspace: Workspace

    var body: some View {
        if let report = message.artifact?.ref { ReportCard(report: report, workspace: workspace, project: message.projectRef) }
    }
}

struct ReportCard: View {
    let report: ReportRef
    let workspace: Workspace
    let project: ProjectRef
    @State private var opened: ReportRef?

    var body: some View {
        Button { opened = report } label: {
            RowCard(title: report.heading, detail: Text(report.version.map { "Report, version \($0)" } ?? "Report")) {
                Image(systemName: "doc.text").foregroundStyle(Theme.secondary)
            }
        }
        .buttonStyle(CardPress())
        .accessibilityHint("Opens the report")
        .report($opened, workspace: workspace, project: project)
    }
}

extension View {
    /// Opens a report over the whole screen.
    func report(_ opened: Binding<ReportRef?>, workspace: Workspace, project: ProjectRef) -> some View {
        fullScreenCover(item: opened) { ReportSheet(report: $0, workspace: workspace, project: project) }
    }
}

/// A report whole: Markdown drawn natively, a web page shut off from everything around it (`PageReport`).
struct ReportSheet: View {
    let report: ReportRef
    let workspace: Workspace
    let project: ProjectRef
    @State private var loaded: Report?
    @State private var page: Markup?
    @State private var problem: String?
    @State private var tries = 0

    var body: some View {
        WideSheet(title: loaded?.title ?? report.heading, copies: loaded.flatMap { $0.isMarkdown ? $0.content : nil }, scrolls: loaded?.isMarkdown != false) {
            if let page {
                PageView(markup: page, workspace: workspace, project: home ?? project).padding(.horizontal, 14)
            } else if let loaded {
                PageReport(html: loaded.content).ignoresSafeArea(edges: .bottom)
            } else if let problem {
                VStack(spacing: 16) {
                    note("exclamationmark.triangle", "Couldn't open the report", problem)
                    Button("Try again") { self.problem = nil; tries += 1 }.buttonStyle(.bordered).tint(Theme.label)
                }
            } else {
                ProgressView().frame(maxWidth: .infinity).padding(.top, 120)
            }
        }
        .task(id: tries) { await load() }
    }

    private var home: ProjectRef? { workspace.project(of: report, from: project) }

    private func note(_ icon: String, _ title: String, _ words: String) -> some View {
        ContentUnavailableView(title, systemImage: icon, description: Text(words)).padding(.top, 60)
    }

    private func load() async {
        guard loaded == nil else { return }
        guard let home else { problem = "Its bot isn't in this workspace."; return }
        do throws(HubError) {
            let report = try await workspace.cards.report(report, in: home)
            // A long report is parsed away from the screen.
            if report.isMarkdown { page = await Task.detached { Markup.of(report.content) }.value }
            loaded = report
        } catch {
            problem = error.message
        }
    }
}

/// Markdown as a page: the words on the screen itself, code, tables and drawings in cards.
struct PageView: View {
    let markup: Markup
    let workspace: Workspace
    let project: ProjectRef
    @State private var linked: ReportRef?

    var body: some View {
        LazyVStack(alignment: .leading, spacing: 14) {
            ForEach(Array(MarkupBubble.sections(markup.blocks, streaming: false).enumerated()), id: \.offset) { _, section in
                switch section {
                case .prose(let blocks): ProseView(blocks: blocks).equatable()
                case .code(let language, let code):
                    if let fence = ReportFence(language: language, body: code) { FenceView(fence: fence, source: code) } else { CodeCard(language: language, code: code) }
                case .table(let header, let rows): MarkupTable(header: header, rows: rows)
                case .card(let card): CardView(card: card, workspace: workspace, project: project)
                case .arriving: EmptyView()
                }
            }
        }
        .environment(\.openURL, OpenURLAction { url in
            guard let link = ReportRef(link: url.absoluteString) else { return .systemAction }
            linked = link
            return .handled
        })
        .report($linked, workspace: workspace, project: project)
    }
}

private struct FenceView: View {
    let fence: ReportFence
    let source: String

    var body: some View {
        switch fence {
        case .chart(let chart): ChartCard(chart: chart)
        case .table(let table): TableCardView(table: table)
        case .tables(let tables): ForEach(Array(tables.enumerated()), id: \.offset) { TableCardView(table: $1) }
        case .stats(let title, let stats): StatsCard(title: title, stats: stats)
        case .checks(let title, let checks): ChecksCard(title: title, checks: checks)
        case .broken: CodeCard(language: nil, code: source)
        }
    }
}

private struct StatsCard: View {
    let title: String?
    let stats: [ReportFence.Stat]
    @Environment(\.dynamicTypeSize) private var type

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if let title { CardTitle(words: title) }
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 16, alignment: .topLeading), count: stats.count == 1 || type.isAccessibilitySize ? 1 : 2), alignment: .leading, spacing: 18) {
                ForEach(Array(stats.enumerated()), id: \.offset) { _, stat in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(stat.label).font(.footnote).foregroundStyle(Theme.secondary)
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            Text(stat.value).font(.title2.weight(.semibold)).foregroundStyle(Theme.label).lineLimit(1).minimumScaleFactor(0.6)
                            if let change = stat.change {
                                Text(change).font(.footnote.weight(.medium)).foregroundStyle(stat.tone == .good ? DiffInk.added : stat.tone == .bad ? DiffInk.removed : Theme.secondary)
                            }
                        }
                        if let note = stat.note { Text(note).font(.caption).foregroundStyle(Theme.secondary) }
                    }
                    .accessibilityElement(children: .combine)
                }
            }
        }
        .card()
    }
}

private struct ChecksCard: View {
    let title: String?
    let checks: [ReportFence.Check]

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let title { CardTitle(words: title) }
            ForEach(Array(checks.enumerated()), id: \.offset) { _, check in
                HStack(alignment: .firstTextBaseline, spacing: 9) {
                    Image(systemName: check.status == .pass ? "checkmark.circle.fill" : check.status == .fail ? "xmark.circle.fill" : "exclamationmark.triangle.fill")
                        .foregroundStyle(check.status == .pass ? Theme.success : check.status == .fail ? Theme.danger : Theme.warning)
                        .accessibilityLabel(check.status == .pass ? "Passed" : check.status == .fail ? "Failed" : "Warning")
                    VStack(alignment: .leading, spacing: 1) {
                        Text(check.label).font(.subheadline).foregroundStyle(Theme.label)
                        if let note = check.note { Text(note).font(.footnote).foregroundStyle(Theme.secondary) }
                    }
                }
                .accessibilityElement(children: .combine)
            }
        }
        .card()
    }
}
