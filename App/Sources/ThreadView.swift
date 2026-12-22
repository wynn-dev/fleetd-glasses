import FleetdKit
import SwiftUI

/// The messages of a chat, scrolling behind its bars. It opens on the newest, reads older ones as the reader nears
/// them, and follows what arrives only while the reader is at the end: anywhere else, nothing they look at moves.
struct ThreadView: View {
    let workspace: Workspace
    let ref: ProjectRef
    /// What the newest message waits for, in the line kept under it.
    let note: String?
    let reply: (Reply) -> Void

    @State private var scroller = ThreadScroller()
    /// The reader is at the newest message, and stays there as more come.
    @State private var following = true
    /// Something came below while the reader was elsewhere.
    @State private var unseen = false
    /// The reply last sent from further up, until the lead answers or the reader is at the end: the way there says it went.
    @State private var replied: String?
    @State private var far = false
    @State private var nearTop = false
    @State private var lit: ChatReplyTo?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var log: ChatLog { workspace.chats[ref] ?? ChatLog() }

    var body: some View {
        let log = log
        let rows = ThreadRow.rows(of: log, in: ref, me: workspace.me, note: note)
        let newest = rows.last { $0.message != nil && $0.sending == nil }
        let sent = replied.flatMap { id in rows.last { $0.id == id } }
        let failed = if case .failed? = sent?.sending { true } else { false }
        GeometryReader { box in
            ThreadScroll(
                rows: rows, lit: lit, insets: box.safeAreaInsets, scroller: scroller, content: content,
                moved: { place in
                    // Told while the thread is laid out: SwiftUI hears of it after.
                    Task { (following, far, nearTop) = (place.atEnd, place.far, place.nearTop); if place.atEnd { (unseen, replied) = (false, nil) } }
                }
            )
            .overlay {
                // The title and the composer stay readable over a dark bubble passing behind them.
                VStack(spacing: 0) {
                    veil(.bottom, .top, over: box.safeAreaInsets.top)
                    Spacer(minLength: 0)
                    veil(.top, .bottom, over: box.safeAreaInsets.bottom)
                }
                .allowsHitTesting(false)
            }
            .ignoresSafeArea()
        }
        .task(id: Older(near: nearTop, first: log.messages.first?.messageId, live: workspace.phase == .live, loading: log.loading)) {
            guard nearTop, workspace.phase == .live, log.moreBefore, log.olderError == nil, !log.loading else { return }
            await workspace.loadOlder(ref)
        }
        .onChange(of: newest) { old, new in
            guard let old, let new, old.id != new.id, !following, new.message?.author != "human" else { return }
            (unseen, replied) = (true, nil)
        }
        .onChange(of: log.outgoing.map(\.id)) { old, new in
            // Only what was just sent: one that failed before is the last here again once those after it went.
            guard let id = new.last, !old.contains(id), let sent = log.outgoing.last else { return }
            // A reply from further up goes in below and leaves the reader there, to answer the next one too.
            if following || sent.reply == nil { scroller.toEnd() } else { replied = id }
        }
        .overlay(alignment: .bottomTrailing) {
            if far || unseen || sent != nil {
                LatestButton(unseen: unseen || failed, sent: sent != nil && sent?.sending == nil) { scroller.toEnd() }
                    .padding(.trailing, 14)
                    .padding(.bottom, 10)
                    .transition(reduceMotion ? .opacity : .scale(scale: 0.6).combined(with: .opacity))
            }
        }
        .animation(.smooth(duration: 0.2), value: far || unseen || sent != nil)
        .overlay {
            if rows.isEmpty { Blank(log: log, bot: workspace.bot(ref)?.title ?? "The bot") }
        }
    }

    /// The thread's own colour, coming in from its edge towards the screen's.
    private func veil(_ inner: UnitPoint, _ outer: UnitPoint, over height: CGFloat) -> some View {
        LinearGradient(
            stops: [.init(color: Theme.thread.opacity(0), location: 0), .init(color: Theme.thread.opacity(0.8), location: 0.45), .init(color: Theme.thread.opacity(0.92), location: 1)],
            startPoint: inner, endPoint: outer
        )
        .frame(height: height)
    }

    private struct Older: Equatable {
        let near: Bool, first: String?, live: Bool, loading: Bool
    }

    private func content(_ row: ThreadRow, _ lit: ChatReplyTo?) -> AnyView {
        switch row.content {
        case .time(let date): AnyView(TimeRow(date: date))
        case .message(let message):
            AnyView(MessageRow(row: row, message: message, workspace: workspace, lit: lit?.messageId == message.messageId ? lit?.part : nil, actions: actions))
        case .older(let loading, let error):
            AnyView(OlderSlot(loading: loading, error: error) { Task { await workspace.loadOlder(ref) } })
        case .note(let words): AnyView(NoteLine(words: words))
        }
    }

    private var actions: ThreadActions {
        ThreadActions(
            reply: reply,
            show: show,
            placed: { [scroller] row, part, frame in scroller.placed(part, of: row, at: frame) },
            retry: { id in Task { await workspace.retry(id, to: ref) } },
            discard: { id in workspace.discard(id, from: ref) }
        )
    }

    /// Goes to the message a quote is of, reading back to it, and lights it for a moment.
    private func show(_ to: ChatReplyTo) {
        Task {
            guard await workspace.loadBack(to: to.messageId, in: ref), let row = log.messages.first(where: { $0.messageId == to.messageId })?.rowId else { return }
            // The rows just read are drawn first.
            await Task.yield()
            scroller.show(row, part: to.part)
            try? await Task.sleep(for: .milliseconds(250))
            lit = to
            try? await Task.sleep(for: .milliseconds(900))
            lit = nil
        }
    }
}

private struct OlderSlot: View {
    let loading: Bool
    let error: String?
    let retry: () -> Void

    var body: some View {
        ZStack {
            if let error {
                HStack(spacing: 10) {
                    Text(error)
                        .foregroundStyle(Theme.secondary)
                        .lineLimit(1)
                    Button("Retry", action: retry)
                        .fontWeight(.semibold)
                }
                .font(.footnote)
            } else if loading {
                ProgressView()
            }
        }
        .frame(maxWidth: .infinity)
        .frame(height: 48)
    }
}

private struct NoteLine: View {
    let words: String?

    var body: some View {
        Text(words ?? " ")
            .font(.caption)
            .foregroundStyle(Theme.secondary)
            .multilineTextAlignment(.trailing)
            .opacity(words == nil ? 0 : 1)
            .animation(.smooth(duration: 0.2), value: words)
            .frame(maxWidth: .infinity, alignment: .trailing)
            .padding(.top, 5)
            .padding(.bottom, 5)
            .padding(.horizontal, 4)
            .accessibilityHidden(words == nil)
    }
}

/// Back to the newest message, marked when there is something new there, or a reply just sent.
private struct LatestButton: View {
    let unseen: Bool
    let sent: Bool
    let go: () -> Void

    var body: some View {
        Button(action: go) {
            Image(systemName: sent && !unseen ? "checkmark" : "chevron.down")
                .contentTransition(.symbolEffect(.replace))
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(Theme.label)
                .frame(width: 44, height: 44)
                .glassEffect(.regular.interactive(), in: .circle)
                .overlay(alignment: .topTrailing) {
                    if unseen {
                        Circle()
                            .fill(Theme.danger)
                            .frame(width: 12, height: 12)
                            .transition(.scale.combined(with: .opacity))
                    }
                }
                .animation(.snappy(duration: 0.2), value: unseen)
                .animation(.snappy(duration: 0.2), value: sent)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(unseen ? "New messages. Go to the latest" : sent ? "Reply sent. Go to the latest" : "Go to the latest")
    }
}

/// A chat with nothing in it: being read for the first time, unreadable, or new.
private struct Blank: View {
    let log: ChatLog
    let bot: String

    var body: some View {
        if let error = log.error {
            Problem(message: error, fix: nil)
                .padding(20)
        } else if log.loading {
            ProgressView()
        } else {
            Text("Say what you need. \(bot)'s lead answers here.")
                .font(.subheadline)
                .foregroundStyle(Theme.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 40)
        }
    }
}
