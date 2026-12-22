import FleetdKit
import SwiftUI

/// Changes to files: a small one with its lines, several by name. Either opens whole.
struct DiffCardView: View {
    static let lines = 14

    let diff: DiffCard
    let workspace: Workspace
    @State private var opened: DiffScreen.Source?

    var body: some View {
        Group {
            switch diff.source {
            case .files(let files) where files.count == 1: single(files[0])
            case .files(let files): several(files)
            case .pullRequest(let ref):
                Button { opened = .pullRequest(ref) } label: {
                    RowCard(title: diff.title ?? ref.title ?? "Changes in \(ref.repo.split(separator: "/").last ?? "") #\(String(ref.number))", detail: Text("See what changes")) {
                        Image(systemName: "plusminus").foregroundStyle(Theme.secondary)
                    }
                }
                .buttonStyle(CardPress())
            }
        }
        .sheet(item: $opened) { DiffScreen(title: diff.title ?? "Changes", source: $0, workspace: workspace) }
    }

    private func single(_ file: DiffFile) -> some View {
        let long = file.lines.count > Self.lines + 3
        return VStack(alignment: .leading, spacing: 0) {
            if let title = diff.title { CardTitle(words: title).padding(.horizontal, 14).padding(.bottom, 4) }
            FileLine(path: file.path, added: file.added, removed: file.removed)
                .padding(.horizontal, 14)
                .padding(.bottom, 8)
            DiffLines(lines: long ? Array(file.lines.prefix(Self.lines)) : file.lines, room: MessageLayout.width)
            if long { MoreButton(label: "Show the whole change") { opened = .files([file]) } }
        }
        .padding(.top, 13)
        .padding(.bottom, long ? 2 : 13)
        .background(Theme.bubble, in: .rect(cornerRadius: MessageLayout.cardCorner, style: .continuous))
        .clipShape(.rect(cornerRadius: MessageLayout.cardCorner, style: .continuous))
    }

    private func several(_ files: [DiffFile]) -> some View {
        Button { opened = .files(files) } label: {
            VStack(alignment: .leading, spacing: 9) {
                HStack(alignment: .firstTextBaseline) {
                    CardTitle(words: diff.title ?? "\(files.count) files changed")
                    Spacer(minLength: 8)
                    Counts(added: files.reduce(0) { $0 + $1.added }, removed: files.reduce(0) { $0 + $1.removed })
                }
                ForEach(files.prefix(5)) { FileLine(path: $0.path, added: $0.added, removed: $0.removed) }
                if files.count > 5 {
                    Text("And \(files.count - 5) more").font(.footnote).foregroundStyle(Theme.secondary)
                }
            }
            .card()
        }
        .buttonStyle(CardPress())
        .accessibilityHint("Opens the changes")
    }
}

private struct Counts: View {
    let added: Int
    let removed: Int

    var body: some View {
        HStack(spacing: 6) {
            if added > 0 { Text("+\(added)").foregroundStyle(DiffInk.added) }
            if removed > 0 { Text("−\(removed)").foregroundStyle(DiffInk.removed) }
        }
        .font(.footnote.weight(.medium).monospacedDigit())
        .accessibilityElement()
        .accessibilityLabel("\(added) added, \(removed) removed")
    }
}

/// A file's name, with its folder when there is room, and how much of it changes.
private struct FileLine: View {
    let path: String
    let added: Int
    let removed: Int

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(path)
                .font(.footnote)
                .foregroundStyle(Theme.secondary)
                .lineLimit(1)
                .truncationMode(.head)
            Spacer(minLength: 0)
            Counts(added: added, removed: removed)
        }
    }
}

enum DiffInk {
    static let added = Color(light: 0x1A7F37, dark: 0x3FB950)
    static let removed = Color(light: 0xCF222E, dark: 0xF85149)
}

/// A diff's lines, coloured across the whole width and scrolling sideways together.
struct DiffLines: View {
    let lines: [DiffLine]
    let room: CGFloat

    var body: some View {
        ScrollView(.horizontal) {
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(Array(lines.enumerated()), id: \.offset) { index, line in
                    row(line, first: index == 0)
                }
            }
            .frame(width: max(room, width))
        }
        .scrollIndicators(.hidden)
        .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
    }

    /// As wide as its longest line: every letter of this font is as wide as the next.
    private var width: CGFloat {
        let font = UIFont.monospacedSystemFont(ofSize: UIFont.preferredFont(forTextStyle: .caption1).pointSize, weight: .regular)
        let letter = ("0" as NSString).size(withAttributes: [.font: font]).width
        return CGFloat(lines.map { $0.text.replacingOccurrences(of: "\t", with: "    ").count }.max() ?? 0) * letter + 48
    }

    @ViewBuilder private func row(_ line: DiffLine, first: Bool) -> some View {
        if line.kind == .hunk {
            // Where a stretch starts: only a gap, and what function it is in.
            Text(line.text.isEmpty ? " " : line.text)
                .font(.caption2.monospaced())
                .foregroundStyle(Theme.tertiary)
                .padding(.leading, 30)
                .frame(height: first && line.text.isEmpty ? 0 : nil)
                .clipped()
                .padding(.vertical, first && line.text.isEmpty ? 0 : 3)
                .accessibilityHidden(true)
        } else {
            HStack(spacing: 0) {
                Text(line.kind == .add ? "+" : line.kind == .del ? "−" : " ")
                    .foregroundStyle(line.kind == .add ? DiffInk.added : DiffInk.removed)
                    .frame(width: 30)
                Text(line.text.isEmpty ? " " : line.text.replacingOccurrences(of: "\t", with: "    "))
                    .foregroundStyle(line.kind == .context ? Theme.secondary : Theme.label)
                    .fixedSize()
                Spacer(minLength: 14)
            }
            .font(.caption.monospaced())
            .padding(.vertical, 1.5)
            .background(line.kind == .add ? DiffInk.added.opacity(0.13) : line.kind == .del ? DiffInk.removed.opacity(0.12) : .clear, in: Rectangle())
            .accessibilityElement(children: .ignore)
            .accessibilityLabel((line.kind == .add ? "Added: " : line.kind == .del ? "Removed: " : "") + line.text)
        }
    }
}

/// Every file of a change, whole. A pull request's are read as they are opened.
struct DiffScreen: View {
    enum Source: Identifiable {
        case files([DiffFile])
        case pullRequest(PullRequestRef)

        var id: String {
            switch self {
            case .files: "files"
            case .pullRequest(let ref): "\(ref.repo)#\(ref.number)"
            }
        }
    }

    let title: String
    let source: Source
    let workspace: Workspace
    @State private var changed: (files: [ChangedFile], total: Int)?
    @State private var problem: String?

    var body: some View {
        WideSheet(title: title) {
            LazyVStack(alignment: .leading, spacing: 22) {
                switch source {
                case .files(let files):
                    ForEach(files) { file in
                        VStack(alignment: .leading, spacing: 8) {
                            FileLine(path: file.path, added: file.added, removed: file.removed).padding(.horizontal, 16)
                            DiffLines(lines: file.lines, room: MessageLayout.screen)
                        }
                    }
                case .pullRequest(let ref):
                    if let changed {
                        ForEach(changed.files) { RemoteDiff(ref: ref, file: $0, workspace: workspace, open: changed.files.count <= 3) }
                        if changed.total > changed.files.count {
                            Text("And \(changed.total - changed.files.count) more files on GitHub").font(.footnote).foregroundStyle(Theme.secondary).padding(.horizontal, 16)
                        }
                    } else if let problem {
                        Text(problem).font(.subheadline).foregroundStyle(Theme.secondary).padding(16)
                    } else {
                        ProgressView().frame(maxWidth: .infinity).padding(.top, 80)
                    }
                }
            }
            .task {
                guard case .pullRequest(let ref) = source, changed == nil else { return }
                do throws(HubError) { changed = try await workspace.cards.files(of: ref) } catch { problem = "Couldn't read the changes. \(error.message)" }
            }
        }
    }
}

private struct RemoteDiff: View {
    let ref: PullRequestRef
    let file: ChangedFile
    let workspace: Workspace
    @State var open: Bool
    @State private var lines: [DiffLine] = []
    @State private var next: Int? = 0
    @State private var loading = false
    @State private var problem: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button { withAnimation(.snappy) { open.toggle() } } label: {
                HStack(spacing: 8) {
                    Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(Theme.tertiary).rotationEffect(.degrees(open ? 90 : 0))
                    FileLine(path: file.path, added: file.additions, removed: file.deletions)
                }
                .padding(.horizontal, 16)
                .contentShape(.rect)
            }
            .buttonStyle(CardPress())
            .accessibilityValue(open ? "Open" : "Closed")
            if open {
                if !lines.isEmpty { DiffLines(lines: lines, room: MessageLayout.screen) }
                if let problem {
                    Text(problem).font(.footnote).foregroundStyle(Theme.secondary).padding(.horizontal, 16)
                } else if loading {
                    ProgressView().frame(maxWidth: .infinity)
                } else if next == nil, lines.isEmpty {
                    Text("GitHub shows no lines for this file.").font(.footnote).foregroundStyle(Theme.secondary).padding(.horizontal, 16)
                } else if next != nil, !lines.isEmpty {
                    MoreButton(label: "Show more") { Task { await read() } }
                }
            }
        }
        .task(id: open) { if open, lines.isEmpty { await read() } }
    }

    private func read() async {
        guard let from = next, !loading else { return }
        loading = true
        defer { loading = false }
        do throws(HubError) {
            let page = try await workspace.cards.diff(of: file.path, in: ref, from: from)
            lines += page.lines
            next = page.next
        } catch {
            problem = "Couldn't read this file. \(error.message)"
        }
    }
}
