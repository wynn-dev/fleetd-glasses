import FleetdKit
import SwiftUI

/// A bot's chat with its lead: the thread, and floating over it what waits for an answer and the composer.
struct ChatView: View {
    let workspace: Workspace
    let ref: ProjectRef
    @Environment(AppModel.self) private var model
    @Environment(\.colorScheme) private var scheme
    @State private var failure: HubError?
    @State private var answering: Set<String> = []
    @State private var answered = 0
    @State private var writing = false

    private var log: ChatLog { workspace.chats[ref] ?? ChatLog() }
    private var bot: Bot? { workspace.bot(ref) }
    /// What the lead waits on this person for, oldest first: the first is pinned above the composer. A teammate's ask
    /// stays a record in the thread, for them to answer. What this phone kept may be answered since: until the chat is
    /// read again it is shown only when the workspace still says something waits.
    private var asks: [OpenAsk] {
        guard !log.loading || bot?.activity == .needsYou else { return [] }
        return workspace.openAsks(ref).filter { $0.isFor(workspace.me) }
    }
    /// The lead's newest message asks this person for an answer in words.
    private var askedInWords: Bool {
        guard asks.isEmpty, let last = log.messages.last, last.asksForReply else { return false }
        return last.for.map { $0.personId == workspace.me } ?? true
    }

    var body: some View {
        ThreadView(workspace: workspace, ref: ref, note: note, reply: reply)
            .background(Theme.thread)
            .safeAreaBar(edge: .top, spacing: 0) {
                GlassesPane(glasses: model.glasses)
            }
            .safeAreaBar(edge: .bottom, spacing: 0) { bar }
            .navigationTitle(bot?.title ?? "")
            .navigationSubtitle(subtitle)
            .navigationBarTitleDisplayMode(.inline)
            // iOS 26 otherwise turns the title and the clock white over a dark picture, though the thread's veil lies between.
            .toolbarColorScheme(scheme, for: .navigationBar)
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
            .onDisappear { Task { await workspace.close(ref) } }
            .sensoryFeedback(.success, trigger: answered)
            .alert("Couldn't answer", isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } }), presenting: failure) { _ in
                Button("OK", role: .cancel) {}
            } message: { error in
                Text([error.message, error.fix].compactMap { $0 }.joined(separator: "\n\n"))
            }
    }

    private var bar: some View {
        VStack(spacing: 8) {
            if handsFreeBusy {
                handsFree
            } else if let ask = asks.first {
                AskTray(ask: ask, more: asks.count - 1, compact: writing, unfold: { writing = false }, busy: answering.contains(ask.id), answer: answer, dismiss: dismiss)
                    .padding(.horizontal, 12)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                    .id(ask.id)
            }
            Composer(workspace: workspace, ref: ref, botTitle: bot?.title ?? "lead", asked: askedInWords, writing: $writing)
        }
        .padding(.top, 8)
        // What was just done floats over the thread for a moment: it makes no room for itself.
        .overlay(alignment: .top) {
            if !handsFreeBusy { handsFree.fixedSize(horizontal: false, vertical: true).frame(height: 0, alignment: .bottom).allowsHitTesting(false) }
        }
        .animation(.smooth(duration: 0.3), value: asks.first?.id)
        .animation(.smooth(duration: 0.3), value: handsFreeBusy)
        .animation(.smooth(duration: 0.25), value: writing)
    }

    private var handsFree: some View {
        HandsFreePanel(handsFree: model.handsFree, glassesConnected: model.glasses.status.isConnected)
            .padding(.horizontal, 12)
    }

    /// The hands-free panel holds the bottom: listening, or a confirmation waiting.
    private var handsFreeBusy: Bool { model.handsFree.pending != nil || model.handsFree.listening || !model.handsFree.partial.isEmpty }

    private var subtitle: String {
        if model.away { return "Connecting…" }
        return switch bot?.activity {
        case .needsYou: "Waiting on you"
        case .working: "Working…"
        case .asleep: "Asleep"
        default: bot?.statusLine ?? ""
        }
    }

    /// Why the newest message isn't with the lead yet.
    private var note: String? {
        if log.outgoing.contains(where: \.waiting) { return "Sends when you're back online" }
        return log.outgoing.isEmpty ? log.leadWaiting : nil
    }

    private func reply(_ to: Reply) {
        var draft = workspace.drafts[ref] ?? Draft()
        draft.reply = to
        withAnimation(.smooth(duration: 0.25)) { workspace.write(draft, to: ref) }
        writing = true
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
}
