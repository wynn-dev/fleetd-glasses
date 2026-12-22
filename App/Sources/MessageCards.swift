import FleetdKit
import QuickLook
import SwiftUI

/// What's done and what isn't, as the lead last wrote it.
struct ChecklistCard: View {
    let list: Checklist

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                CardTitle(words: list.title ?? "Checklist")
                Spacer(minLength: 0)
                Text("\(list.items.count { $0.done }) of \(list.items.count)")
                    .font(.footnote.monospacedDigit())
                    .foregroundStyle(Theme.secondary)
            }
            ForEach(Array(list.items.enumerated()), id: \.offset) { _, item in
                HStack(alignment: .firstTextBaseline, spacing: 9) {
                    CheckMark(done: item.done)
                    Text(Markdown.inline(item.text))
                        .font(.subheadline)
                        .foregroundStyle(item.done ? Theme.secondary : Theme.label)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .accessibilityElement(children: .combine)
            }
        }
        .tint(Theme.link)
        .card()
    }
}

/// A card this app can't draw, as the words it holds.
struct WordsCard: View {
    let words: [String]

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if words.isEmpty {
                Text("This card can't be shown here.")
                    .foregroundStyle(Theme.secondary)
            }
            ForEach(Array(words.enumerated()), id: \.offset) { index, line in
                Text(line)
                    .fontWeight(index == 0 && words.count > 1 ? .semibold : .regular)
                    .foregroundStyle(Theme.label)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .font(.subheadline)
        .card()
    }
}

/// What a lead asks for that only the fleetd app may take: what and why, and where to finish it. Nothing here takes it.
struct HandoffCard: View {
    let handoff: Handoff

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            CardTitle(words: handoff.title)
            if let why = handoff.why {
                Text(why).font(.subheadline).foregroundStyle(Theme.secondary)
            }
            ForEach(Array(handoff.things.enumerated()), id: \.offset) { _, thing in
                VStack(alignment: .leading, spacing: 1) {
                    Text(thing.title).font(.subheadline).foregroundStyle(Theme.label)
                    if let detail = thing.detail { Text(detail).font(.footnote).foregroundStyle(Theme.secondary) }
                }
                .padding(.top, 2)
            }
            Label(Handoff.place, systemImage: "lock.fill")
                .font(.footnote.weight(.medium))
                .foregroundStyle(Theme.label)
                .padding(.top, 4)
        }
        .fixedSize(horizontal: false, vertical: true)
        .card()
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Live state

/// A pull request: how it stands now, when the workspace can say. A tap opens it on GitHub.
struct PullRequestCard: View {
    let ref: PullRequestRef
    let workspace: Workspace
    @State private var live: PullRequest?
    @Environment(\.openURL) private var openURL

    init(ref: PullRequestRef, workspace: Workspace) {
        self.ref = ref
        self.workspace = workspace
        _live = State(initialValue: workspace.cards.known(ref))
    }

    var body: some View {
        Button {
            if let url = live?.url ?? ref.url { openURL(url) }
        } label: {
            RowCard(title: ref.title(now: live), detail: detail, titleLines: ref.title == nil ? 1 : 2, before: ref.title) {
                Image(systemName: live?.state == .merged ? "arrow.triangle.merge" : "arrow.triangle.pull")
                    .foregroundStyle(tint)
            }
        }
        .buttonStyle(CardPress())
        .accessibilityHint("Opens it on GitHub")
        .task(id: ref) { await follow($live) { await workspace.cards.read(ref) } while: { $0?.state == .open || $0?.state == .draft || $0 == nil } }
    }

    private var place: String { "\(ref.repo.split(separator: "/").last.map(String.init) ?? ref.repo) #\(String(ref.number))" }

    private var detail: Text {
        guard let live, let state = live.state else { return Text(place) }
        var words = AttributedString(state.words)
        words.foregroundColor = tint
        if state == .open || state == .draft, let checks = live.checks {
            var part = AttributedString(checks == .passing ? ", checks pass" : checks == .failing ? ", checks fail" : ", checks running")
            part.foregroundColor = checks == .failing ? Theme.danger : Theme.secondary
            words += part
        }
        return Text(words + AttributedString("  \(place)"))
    }

    private var tint: Color {
        switch live?.state {
        case .open: Theme.success
        case .merged: Color(light: 0x8250DF, dark: 0xA371F7)
        case .closed: Theme.danger
        case .draft, nil: Theme.secondary
        }
    }
}

extension PullRequest.State {
    var words: String {
        switch self {
        case .open: "Open"
        case .draft: "Draft"
        case .merged: "Merged"
        case .closed: "Closed"
        }
    }
}

/// Reads something live into `held` now, and again each half minute while its card is on screen and it can change.
@MainActor private func follow<Value: Equatable>(_ held: Binding<Value?>, _ read: () async -> Value?, while changes: (Value?) -> Bool) async {
    repeat {
        let now = await read()
        guard !Task.isCancelled else { return }
        if let now, now != held.wrappedValue { withAnimation(.smooth(duration: 0.2)) { held.wrappedValue = now } }
        guard changes(now), (try? await Task.sleep(for: .seconds(CardReads.fresh + 1))) != nil else { return }
    } while !Task.isCancelled
}

/// An agent's work: what it does and how it stands. A tap reads its result.
struct AgentCard: View {
    let taskId: String?
    let workspace: Workspace
    let project: ProjectRef
    @State private var live: AgentWork?
    @State private var result = false

    init(taskId: String?, workspace: Workspace, project: ProjectRef) {
        self.taskId = taskId
        self.workspace = workspace
        self.project = project
        _live = State(initialValue: taskId.flatMap { workspace.cards.known(agent: $0) })
    }

    var body: some View {
        Button {
            result = true
        } label: {
            RowCard(title: live?.title ?? "An agent's work", detail: detail, titleLines: 1) { icon }
        }
        .buttonStyle(CardPress())
        .disabled(live?.result?.isEmpty != false)
        .task(id: taskId) {
            guard let taskId else { return }
            await follow($live) { await workspace.cards.read(agent: taskId) } while: { $0?.state?.isOver != true }
        }
        .sheet(isPresented: $result) {
            WideSheet(title: live?.title ?? "Result", copies: live?.result) {
                PageView(markup: Markup.of(live?.result ?? ""), workspace: workspace, project: project)
                    .padding(.horizontal, 14)
            }
        }
    }

    @ViewBuilder private var icon: some View {
        switch live?.state {
        case .running: ProgressView().controlSize(.small)
        case .done: Image(systemName: "checkmark").foregroundStyle(Theme.success).fontWeight(.semibold)
        case .failed: Image(systemName: "exclamationmark").foregroundStyle(Theme.danger).fontWeight(.semibold)
        case .cancelled: Image(systemName: "stop").foregroundStyle(Theme.secondary)
        case .queued: Image(systemName: "hourglass").foregroundStyle(Theme.secondary)
        case .idle, nil: Image(systemName: "person").foregroundStyle(Theme.secondary)
        }
    }

    private var detail: Text {
        guard let live else { return Text(taskId == nil ? "See it in the fleetd app" : "Agent") }
        switch live.state {
        case .running: return live.startedAt.map { Text("Working since \($0, format: .dateTime.hour().minute())") } ?? Text("Working")
        case .queued: return Text(live.queuedReason ?? "Waiting to start")
        case .idle: return Text("Idle")
        case .done: return Text(took.map { "Done in \($0)" } ?? "Done")
        case .failed: return Text("Failed").foregroundStyle(Theme.danger)
        case .cancelled: return Text("Stopped")
        case nil: return Text("Agent")
        }
    }

    private var took: String? {
        guard let from = live?.startedAt, let to = live?.endedAt, to > from else { return nil }
        return Duration.seconds(to.timeIntervalSince(from)).formatted(.units(allowed: [.hours, .minutes, .seconds], width: .abbreviated, maximumUnitCount: 1))
    }
}

/// A server an agent shares: a tap asks the workspace for a link, good once, and opens it in the browser.
struct PreviewCard: View {
    let preview: PreviewRef
    let workspace: Workspace
    @State private var opening = false
    @State private var stopped: PreviewAnswer?
    @State private var problem: String?
    @Environment(\.openURL) private var openURL

    var body: some View {
        Button {
            Task { await open() }
        } label: {
            RowCard(title: preview.label ?? preview.name, detail: Text(opening ? "Opening" : "Live preview")) {
                if opening { ProgressView().controlSize(.small) } else { Image(systemName: "globe").foregroundStyle(Theme.secondary) }
            }
        }
        .buttonStyle(CardPress())
        .disabled(opening)
        .accessibilityHint("Opens it in the browser")
        .alert("This preview has stopped", isPresented: Binding(get: { stopped != nil }, set: { if !$0 { stopped = nil } }), presenting: stopped) { answer in
            if case .stopped(_, true) = answer {
                Button("Start it again") { Task { await open(restart: true) } }
                Button("Not now", role: .cancel) {}
            } else {
                Button("OK", role: .cancel) {}
            }
        } message: { answer in
            if case .stopped(let why?, _) = answer { Text(why) }
        }
        .problem("Couldn't open the preview", $problem)
    }

    private func open(restart: Bool = false) async {
        opening = true
        defer { opening = false }
        do throws(HubError) {
            switch try await workspace.cards.open(preview, restart: restart) {
            case .open(let url): openURL(url)
            case let answer: stopped = answer
            }
        } catch {
            problem = error.message
        }
    }
}

extension View {
    /// What went wrong, in plain words.
    func problem(_ title: String, _ words: Binding<String?>) -> some View {
        alert(title, isPresented: Binding(get: { words.wrappedValue != nil }, set: { if !$0 { words.wrappedValue = nil } }), presenting: words.wrappedValue) { _ in
            Button("OK", role: .cancel) {}
        } message: { Text($0) }
    }
}

// MARK: - Files

/// A file: its name, kind and size. A tap brings it to this phone and previews it, or offers to share one the phone
/// can't preview.
struct FileCard: View {
    let file: Picture
    let workspace: Workspace
    let project: ProjectRef
    @State private var opening: Task<Void, Never>?
    @State private var progress = 0.0
    @State private var shown: URL?
    @State private var shared: URL?
    @State private var problem: String?

    var body: some View {
        Button {
            if let opening { opening.cancel(); self.opening = nil } else { open() }
        } label: {
            RowCard(title: file.name ?? "File", detail: detail) {
                if opening != nil {
                    ProgressRing(value: progress)
                } else {
                    Image(systemName: Self.icon(file)).foregroundStyle(Theme.secondary)
                }
            }
        }
        .buttonStyle(CardPress())
        .accessibilityHint(opening == nil ? "Opens the file" : "Stops")
        .quickLookPreview($shown)
        .sheet(item: Binding(get: { shared.map(SharedFile.init) }, set: { shared = $0?.url })) { ShareSheet(items: [$0.url]).presentationDetents([.medium, .large]) }
        .problem("Couldn't open the file", $problem)
        .onDisappear { opening?.cancel(); opening = nil }
    }

    private var detail: Text {
        if let caption = file.caption, !caption.isEmpty { return Text(caption) }
        return Text([Self.kind(file), file.bytes.map { Int64($0).formatted(.byteCount(style: .file)) }].compactMap(\.self).joined(separator: ", "))
    }

    private func open() {
        progress = 0
        opening = Task {
            do throws(HubError) {
                let url = try await workspace.cards.file(file, in: project) { progress = $0 }
                guard !Task.isCancelled else { return }
                if QLPreviewController.canPreview(url as NSURL) { shown = url } else { shared = url }
            } catch {
                if !Task.isCancelled { problem = error.message }
            }
            if !Task.isCancelled { opening = nil }
        }
    }

    static func kind(_ file: Picture) -> String {
        let type = file.name.flatMap { name in name.contains(".") ? name.split(separator: ".").last : nil }.map(String.init) ?? file.mime?.split(separator: "/").last.map(String.init)
        guard let type, type.count <= 5 else { return "File" }
        return type.uppercased()
    }

    static func icon(_ file: Picture) -> String {
        switch kind(file) {
        case "PDF", "DOCX": "doc.richtext"
        case "CSV", "XLSX": "tablecells"
        case "PPTX": "rectangle.on.rectangle.angled"
        case "ZIP": "doc.zipper"
        case "PNG", "JPG", "JPEG", "WEBP", "GIF", "HEIC": "photo"
        default: "doc.text"
        }
    }
}

struct SharedFile: Identifiable {
    let url: URL
    var id: URL { url }
}

private struct ProgressRing: View {
    let value: Double

    var body: some View {
        ZStack {
            Circle().stroke(Theme.fill, lineWidth: 2.5)
            Circle().trim(from: 0, to: max(0.05, value)).stroke(Theme.label, style: StrokeStyle(lineWidth: 2.5, lineCap: .round)).rotationEffect(.degrees(-90))
            Image(systemName: "stop.fill").font(.system(size: 7)).foregroundStyle(Theme.label)
        }
        .frame(width: 22, height: 22)
        .animation(.smooth, value: value)
        .accessibilityLabel("Loading")
    }
}

/// The system's share sheet.
struct ShareSheet: UIViewControllerRepresentable {
    let items: [Any]

    func makeUIViewController(context: Context) -> UIActivityViewController { UIActivityViewController(activityItems: items, applicationActivities: nil) }
    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}
