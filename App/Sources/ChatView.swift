import FleetdKit
import SwiftUI

/// A bot's chat with its lead: the messages, the asks waiting as cards with their options, and the composer.
struct ChatView: View {
    let workspace: Workspace
    let ref: ProjectRef
    @Environment(AppModel.self) private var model
    @State private var failure: HubError?
    @State private var answering: Set<String> = []
    @State private var answered = 0
    @FocusState private var writing: Bool

    private var log: ChatLog { workspace.chats[ref] ?? ChatLog() }
    private var bot: Bot? { workspace.bot(ref) }
    /// Everything open in the chat, oldest first, a teammate's too.
    private var allAsks: [OpenAsk] { workspace.openAsks(ref) }
    /// What the lead waits on this person for, oldest first: the first is pinned above the composer. A teammate's ask
    /// stays a record in the thread, for them to answer.
    private var asks: [OpenAsk] { allAsks.filter { $0.isFor(workspace.me) } }
    /// The lead's newest message asks this person for an answer in words.
    private var askedInWords: Bool {
        guard asks.isEmpty, let last = log.messages.last, last.asksForReply else { return false }
        return last.for.map { $0.personId == workspace.me } ?? true
    }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                if log.loading && log.messages.isEmpty {
                    ProgressView()
                        .frame(maxWidth: .infinity)
                        .padding(.top, 80)
                } else if let error = log.error, log.messages.isEmpty {
                    Problem(message: error, fix: nil)
                        .padding(20)
                } else if log.messages.isEmpty && log.outgoing.isEmpty {
                    Text("Say what you need. \(bot?.title ?? "The bot")'s lead answers here.")
                        .font(.subheadline)
                        .foregroundStyle(Theme.secondary)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: .infinity)
                        .padding(.top, 80)
                        .padding(.horizontal, 40)
                }
                let open = Dictionary(allAsks.map { ($0.id, $0.isFor(workspace.me) ? "you" : $0.for?.name ?? "a teammate") }, uniquingKeysWith: { first, _ in first })
                let answers = answers
                ForEach(Array(log.messages.enumerated()), id: \.element.messageId) { index, message in
                    if let day = dayBreak(index) {
                        DayLabel(date: day)
                    }
                    MessageRow(
                        message: message,
                        spacing: spacing(before: index),
                        workspace: workspace,
                        open: open,
                        answers: answers,
                        awaited: askedInWords && index == log.messages.count - 1
                    )
                }
                ForEach(log.outgoing) { outgoing in
                    OutgoingRow(outgoing: outgoing, workspace: workspace, ref: ref)
                        .padding(.top, 10)
                }
                if bot?.activity == .working, log.messages.last.map({ $0.isFinal || $0.author != "lead" }) ?? true {
                    WorkingBubble()
                        .padding(.top, 12)
                        .transition(.opacity)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .animation(.smooth(duration: 0.25), value: log.messages.count + log.outgoing.count)
        }
        .defaultScrollAnchor(.bottom)
        .scrollDismissesKeyboard(.interactively)
        .background(Theme.thread)
        .safeAreaInset(edge: .top, spacing: 0) {
            GlassesPane(glasses: model.glasses)
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            VStack(spacing: 8) {
                HandsFreePanel(handsFree: model.handsFree, glassesConnected: model.glasses.status.isConnected)
                    .padding(.horizontal, 12)
                if let ask = asks.first, !handsFreeBusy {
                    AskTray(ask: ask, more: asks.count - 1, compact: writing, unfold: { writing = false }, busy: answering.contains(ask.id), answer: answer, dismiss: dismiss)
                        .padding(.horizontal, 12)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                        .id(ask.id)
                }
                if let waiting = log.leadWaiting {
                    Label(waiting, systemImage: "hourglass")
                        .font(.footnote)
                        .foregroundStyle(Theme.secondary)
                        .padding(.horizontal, 20)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                Composer(workspace: workspace, ref: ref, botTitle: bot?.title ?? "lead", asked: askedInWords, focused: $writing)
            }
            .animation(.smooth(duration: 0.3), value: asks.first?.id)
            .animation(.smooth(duration: 0.25), value: writing)
        }
        .navigationTitle(bot?.title ?? "")
        .navigationSubtitle(subtitle)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                GlassesChip(glasses: model.glasses)
            }
            .sharedBackgroundVisibility(.hidden)
        }
        .task(id: ref) {
            await workspace.open(ref)
            model.handsFree.entered(ref)
        }
        .onChange(of: allAsks.map(\.id)) { model.handsFree.asksChanged() }
        .onDisappear { Task { await workspace.close(ref) } }
        .sensoryFeedback(.success, trigger: answered)
        .alert("Couldn't answer", isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } }), presenting: failure) { _ in
            Button("OK", role: .cancel) {}
        } message: { error in
            Text([error.message, error.fix].compactMap { $0 }.joined(separator: "\n\n"))
        }
    }

    /// The hands-free panel holds the bottom: listening, or a confirmation waiting.
    private var handsFreeBusy: Bool { model.handsFree.pending != nil || model.handsFree.listening || !model.handsFree.partial.isEmpty }

    private var subtitle: String {
        switch bot?.activity {
        case .needsYou: "Waiting on you"
        case .working: "Working…"
        case .asleep: "Asleep"
        default: bot?.statusLine ?? ""
        }
    }

    private func answer(_ ask: OpenAsk, _ option: String) {
        guard !answering.contains(ask.id) else { return }
        answering.insert(ask.id)
        Task {
            defer { answering.remove(ask.id) }
            do throws(HubError) {
                try await workspace.answer(ask, with: option)
                answered += 1
            } catch {
                failure = error
            }
        }
    }

    private func dismiss(_ ask: OpenAsk) {
        Task {
            do throws(HubError) { try await workspace.dismiss(ask) } catch { failure = error }
        }
    }

    /// Each answered question's reply, by the ask's id (`messageId#part`).
    private var answers: [String: String] {
        var out: [String: String] = [:]
        for message in log.messages where message.author == "human" {
            if let to = message.replyTo { out["\(to.messageId)#\(to.part)"] = message.text }
        }
        return out
    }

    /// Room above a message: tight within one author's run, wider where the speaker changes.
    private func spacing(before index: Int) -> CGFloat {
        guard index > 0 else { return 0 }
        return log.messages[index - 1].author == log.messages[index].author ? 6 : 16
    }

    /// The day a message opens, when it is the first of its day.
    private func dayBreak(_ index: Int) -> Date? {
        guard let date = log.messages[index].date else { return nil }
        if index > 0, let before = log.messages[index - 1].date, Calendar.current.isDate(before, inSameDayAs: date) { return nil }
        return date
    }
}

private struct DayLabel: View {
    let date: Date

    var body: some View {
        Text(words)
            .font(.caption.weight(.semibold))
            .foregroundStyle(Theme.tertiary)
            .frame(maxWidth: .infinity)
            .padding(.top, 18)
            .padding(.bottom, 6)
    }

    private var words: String {
        if Calendar.current.isDateInToday(date) { return "Today" }
        if Calendar.current.isDateInYesterday(date) { return "Yesterday" }
        return date.formatted(.dateTime.weekday(.wide).day().month(.wide))
    }
}

// MARK: - Messages

private struct MessageRow: View {
    let message: ChatMessage
    let spacing: CGFloat
    let workspace: Workspace
    /// The asks still open (`messageId#part`), each with who it waits on: "you", or the teammate it is for.
    let open: [String: String]
    /// The person's replies to asks, by the ask's id.
    let answers: [String: String]
    /// The lead's newest message, a question it waits on an answer to.
    var awaited = false

    var body: some View {
        VStack(alignment: mine ? .trailing : .leading, spacing: 6) {
            if case .approval(let approval)? = message.item {
                AskRecord(approval: approval, waitingOn: open["\(message.messageId)#0"])
            } else if message.author == "system" {
                Text(message.text)
                    .font(.footnote)
                    .foregroundStyle(Theme.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity)
                    .padding(.horizontal, 24)
            } else {
                ForEach(Array(message.bubbles.enumerated()), id: \.offset) { _, bubble in
                    view(bubble)
                }
                if awaited {
                    Label("Waiting on your answer", systemImage: "arrowshape.turn.up.left")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Theme.secondary)
                        .padding(.leading, 6)
                        .accessibilityElement(children: .combine)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: mine ? .trailing : .leading)
        .padding(.top, spacing)
    }

    private var mine: Bool { message.author == "human" }

    @ViewBuilder private func view(_ bubble: Bubble) -> some View {
        switch bubble {
        case .words(let words, _):
            WordsBubble(words: words, mine: mine, streaming: !message.isFinal)
        case .ask(let question, let options, let part, let dismissed):
            AskRecord(question: question, options: options, waitingOn: open["\(message.messageId)#\(part)"], dismissed: dismissed, answer: answers["\(message.messageId)#\(part)"])
        case .image(let attachmentId):
            RemoteImage(workspace: workspace, ref: message.projectRef, attachmentId: attachmentId)
        case .file(let attachment):
            Label(attachment.name, systemImage: "doc")
                .font(.subheadline)
                .foregroundStyle(Theme.secondary)
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .background(Theme.bubble, in: .rect(cornerRadius: 18, style: .continuous))
        case .unshown(let kind):
            Label("A \(kind) card: open it on the desktop", systemImage: "rectangle.on.rectangle")
                .font(.footnote)
                .foregroundStyle(Theme.tertiary)
                .padding(.vertical, 4)
        }
    }
}

struct WordsBubble: View {
    let words: String
    let mine: Bool
    var streaming = false

    var body: some View {
        Text(Markdown.inline(words))
            .font(.body)
            .foregroundStyle(mine ? Theme.onMine : Theme.label)
            .tint(mine ? Theme.onMine : Color(light: 0x1D5FD3, dark: 0x74A6FF))
            .textSelection(.enabled)
            .padding(.horizontal, 14)
            .padding(.vertical, 9)
            .background(mine ? Theme.mine : Theme.bubble, in: .rect(cornerRadius: 20, style: .continuous))
            .padding(mine ? .leading : .trailing, mine ? 56 : 32)
            .frame(maxWidth: .infinity, alignment: mine ? .trailing : .leading)
            .opacity(streaming ? 0.85 : 1)
    }
}

enum Markdown {
    /// Bold, italics, code and links, with the text's own line breaks.
    static func inline(_ text: String) -> AttributedString {
        (try? AttributedString(markdown: text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(text)
    }
}

// MARK: - Pictures, sending, working

private struct RemoteImage: View {
    let workspace: Workspace
    let ref: ProjectRef
    let attachmentId: String
    @State private var image: UIImage?
    @State private var failed = false

    var body: some View {
        Group {
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFit()
            } else {
                Theme.bubble
                    .aspectRatio(4 / 3, contentMode: .fit)
                    .overlay {
                        if failed {
                            Image(systemName: "photo").foregroundStyle(Theme.tertiary)
                        } else {
                            ProgressView()
                        }
                    }
            }
        }
        .frame(maxWidth: 240, maxHeight: 320)
        .clipShape(.rect(cornerRadius: 18, style: .continuous))
        .task(id: attachmentId) {
            if let data = await workspace.image(attachmentId, in: ref, maxSide: 720), let image = UIImage(data: data) {
                self.image = image
            } else {
                failed = true
            }
        }
    }
}

private struct OutgoingRow: View {
    let outgoing: OutgoingMessage
    let workspace: Workspace
    let ref: ProjectRef

    var body: some View {
        VStack(alignment: .trailing, spacing: 6) {
            if let photo = outgoing.photo, let image = UIImage(data: photo.data) {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFit()
                    .frame(maxWidth: 240, maxHeight: 320)
                    .clipShape(.rect(cornerRadius: 18, style: .continuous))
            }
            if !outgoing.text.isEmpty {
                WordsBubble(words: outgoing.text, mine: true)
            }
            if let failure = outgoing.failure {
                HStack(spacing: 12) {
                    Text(failure)
                        .font(.caption)
                        .foregroundStyle(Theme.danger)
                        .lineLimit(2)
                    Button("Retry") { Task { await workspace.retry(outgoing.id, to: ref) } }
                        .font(.caption.weight(.semibold))
                    Button("Delete", role: .destructive) { workspace.discard(outgoing.id, from: ref) }
                        .font(.caption.weight(.semibold))
                }
            } else {
                Text("Sending…")
                    .font(.caption)
                    .foregroundStyle(Theme.tertiary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .trailing)
        .opacity(outgoing.failure == nil ? 0.7 : 1)
    }
}

private struct WorkingBubble: View {
    var body: some View {
        Image(systemName: "ellipsis")
            .font(.title3.weight(.bold))
            .foregroundStyle(Theme.secondary)
            .symbolEffect(.variableColor.iterative, options: .repeat(.continuous))
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .background(Theme.bubble, in: .rect(cornerRadius: 20, style: .continuous))
            .accessibilityLabel("The lead is working")
    }
}
