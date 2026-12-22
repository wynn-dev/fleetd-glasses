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

/// A diff's lines, coloured across the whole width and scrolling sideways together. Drawn a stretch at a time: every line
/// is as tall as the next, so one text and the bands behind it do for many.
struct DiffLines: View {
    private static let stretch = 40

    let lines: [DiffLine]
    let room: CGFloat
    @Environment(\.dynamicTypeSize) private var size

    var body: some View {
        let _ = size
        // A change that starts at its first line needs no gap before it.
        let shown = lines.first.map { $0.kind == .hunk && $0.text.isEmpty } == true ? Array(lines.dropFirst()) : lines
        let wide = CGFloat((shown.map { DiffStretch.words($0).count }.max() ?? 0) + 4) * Mono.letter(.caption1) + 14
        Sideways(fits: wide <= room && shown.allSatisfy { $0.text.utf8.allSatisfy { $0 < 127 } }) {
            Group {
                if shown.count <= Self.stretch {
                    DiffStretch(lines: shown)
                } else {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(Array(stride(from: 0, to: shown.count, by: Self.stretch)), id: \.self) { from in
                            DiffStretch(lines: Array(shown[from..<min(from + Self.stretch, shown.count)]))
                        }
                    }
                }
            }
            .frame(width: max(room, wide))
        }
    }
}

struct DiffStretch: View {
    let lines: [DiffLine]

    var body: some View {
        let tall = (Mono.font(.caption1).lineHeight + 3).rounded(.up)
        Text(text)
            .font(.caption.monospaced())
            .lineHeight(.exact(points: tall))
            .fixedSize()
            .frame(maxWidth: .infinity, alignment: .leading)
            .frame(height: tall * CGFloat(lines.count), alignment: .top)
            .background {
                Canvas { canvas, size in
                    for (at, line) in lines.enumerated() where line.kind == .add || line.kind == .del {
                        let band = CGRect(x: 0, y: tall * CGFloat(at), width: size.width, height: tall)
                        canvas.fill(Path(band), with: .color(line.kind == .add ? DiffInk.added.opacity(0.13) : DiffInk.removed.opacity(0.12)))
                    }
                }
            }
            .accessibilityRepresentation {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(lines.indices, id: \.self) { at in
                        Text((lines[at].kind == .add ? "Added: " : lines[at].kind == .del ? "Removed: " : "") + Self.words(lines[at])).frame(height: tall)
                    }
                }
            }
    }

    /// A line the workspace cut says so where it stops.
    static func words(_ line: DiffLine) -> String { line.text.replacingOccurrences(of: "\t", with: "    ") + (line.cut ? " … more on GitHub" : "") }

    /// Each line after its sign. Where a stretch starts there is only what function it is in, or a gap.
    private var text: AttributedString {
        var all = AttributedString()
        for (at, line) in lines.enumerated() {
            var sign = AttributedString(line.kind == .add ? " +  " : line.kind == .del ? " −  " : "    ")
            sign.foregroundColor = line.kind == .add ? DiffInk.added : DiffInk.removed
            var words = AttributedString(Self.words(line) + (at + 1 < lines.count ? "\n" : ""))
            words.foregroundColor = line.kind == .hunk ? Theme.tertiary : line.kind == .context ? Theme.secondary : Theme.label
            all += sign + words
        }
        return all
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
