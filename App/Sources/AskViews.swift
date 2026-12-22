import FleetdKit
import SwiftUI

/// What the lead waits on, pinned above the composer so it is never lost up the scroll: the question or the step to
/// approve, and its answers as buttons. One at a time, oldest first.
struct AskTray: View {
    let ask: OpenAsk
    /// How many more wait behind it.
    let more: Int
    /// While the person writes: one line, which taps back open.
    let compact: Bool
    let unfold: () -> Void
    let busy: Bool
    let answer: (OpenAsk, String) -> Void
    let dismiss: (OpenAsk) -> Void
    @State private var seen = false

    var body: some View {
        Group {
            if compact { folded } else { whole }
        }
        .glassEffect(.regular, in: .rect(cornerRadius: 26, style: .continuous))
        // It may come under a finger on its way to a message: a tap counts once it has been there to see.
        .allowsHitTesting(seen)
        .task {
            try? await Task.sleep(for: .milliseconds(500))
            seen = true
        }
    }

    private var folded: some View {
        Button(action: unfold) {
            HStack(spacing: 10) {
                Image(systemName: isApproval ? "exclamationmark.shield.fill" : "questionmark.bubble.fill")
                    .foregroundStyle(isApproval ? Theme.warning : Theme.label)
                Text(ask.question)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Theme.label)
                    .lineLimit(1)
                Spacer(minLength: 4)
                Image(systemName: "chevron.up")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(Theme.tertiary)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityHint("Shows the answers")
    }

    private var whole: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 6) {
                Image(systemName: isApproval ? "exclamationmark.shield.fill" : "questionmark.bubble.fill")
                    .foregroundStyle(isApproval ? Theme.warning : Theme.label)
                Text(isApproval ? "Approval" : "Question")
                    .foregroundStyle(Theme.secondary)
                if more > 0 {
                    Text("\(more) more")
                        .foregroundStyle(Theme.tertiary)
                }
                Spacer()
                if !isApproval {
                    Button {
                        dismiss(ask)
                    } label: {
                        Image(systemName: "xmark")
                            .font(.caption.weight(.bold))
                            .foregroundStyle(Theme.secondary)
                            .frame(width: 26, height: 26)
                            .background(Theme.accentSoft, in: .circle)
                    }
                    .accessibilityLabel("Not now")
                }
            }
            .font(.footnote.weight(.semibold))

            Text(Markdown.inline(ask.question))
                .font(.body.weight(.semibold))
                .foregroundStyle(Theme.label)
                .lineLimit(5)
                .fixedSize(horizontal: false, vertical: true)

            if case .approval(let approval) = ask.kind {
                ApprovalDetail(approval: approval)
            }

            buttons
                .disabled(busy)
                .opacity(busy ? 0.4 : 1)
                .overlay { if busy { ProgressView() } }
        }
        .padding(16)
    }

    private var isApproval: Bool { if case .approval = ask.kind { true } else { false } }

    @ViewBuilder private var buttons: some View {
        if case .approval(let approval) = ask.kind {
            HStack(spacing: 8) {
                choice("Deny", primary: !approval.approvableHere)
                // One this app can't show whole is approved where it can be read whole: only Deny here.
                if approval.approvableHere { choice("Approve", primary: true) }
            }
        } else {
            // Side by side when they fit, else one under another.
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) {
                    ForEach(Array(ask.options.enumerated()), id: \.offset) { index, option in
                        choice(option, primary: index == 0).fixedSize()
                    }
                }
                VStack(spacing: 8) {
                    ForEach(Array(ask.options.enumerated()), id: \.offset) { index, option in
                        choice(option, primary: index == 0)
                    }
                }
            }
        }
    }

    private func choice(_ option: String, primary: Bool) -> some View {
        Button {
            answer(ask, option)
        } label: {
            Text(option)
                .lineLimit(2)
                .frame(maxWidth: .infinity)
        }
        .buttonStyle(Option(primary: primary))
    }
}

/// What an approval rests on, whole: where it runs and exactly what runs, scrolling when long; or, for one this app
/// can't show whole, where to review it.
private struct ApprovalDetail: View {
    let approval: CommandApproval

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let place = approval.place {
                Label(place, systemImage: "desktopcomputer")
                    .font(.footnote.weight(.medium))
                    .foregroundStyle(Theme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let command = approval.command {
                ScrollView {
                    Text(command)
                        .font(.footnote.monospaced())
                        .foregroundStyle(Theme.label)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .scrollBounceBehavior(.basedOnSize)
                .frame(maxHeight: 180)
                .fixedSize(horizontal: false, vertical: true)
                .padding(10)
                .background(Theme.bubble, in: .rect(cornerRadius: 10, style: .continuous))
            }
            if !approval.approvableHere {
                Text("Open fleetd on your computer to see this one whole and approve it.")
                    .font(.footnote)
                    .foregroundStyle(Theme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

/// An ask's answer: the first (or Approve) filled, the rest soft.
struct Option: ButtonStyle {
    let primary: Bool

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.body.weight(.semibold))
            .foregroundStyle(primary ? Theme.onAccent : Theme.label)
            .padding(.vertical, 11)
            .padding(.horizontal, 18)
            .background(primary ? Theme.accent : Theme.accentSoft, in: .capsule)
            .opacity(configuration.isPressed ? 0.7 : 1)
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .animation(.snappy(duration: 0.15), value: configuration.isPressed)
    }
}

/// An ask where it was asked, in the thread: a quiet record. Its buttons live in the tray while it is open.
struct AskRecord: View {
    private let icon: String
    private let state: String
    private let open: Bool
    private let title: String
    private let detail: String?
    private let mono: Bool

    /// `waitingOn`: who an open ask waits on ("you", or a teammate's name); nil once it is closed.
    init(question: String, options: [String], waitingOn: String?, dismissed: Bool, answer: String? = nil) {
        icon = "questionmark.bubble"
        let open = waitingOn != nil
        state = waitingOn.map { "Waiting on \($0)" } ?? (dismissed ? "Put away" : answer.map { "Answered: \($0)" } ?? "Answered")
        self.open = open
        title = question
        detail = open || answer == nil ? options.joined(separator: "\n") : nil
        mono = false
    }

    init(approval: CommandApproval, waitingOn: String?) {
        let open = waitingOn != nil
        icon = "shield"
        let closed = switch approval.state {
        case "approved": "Approved"
        case "denied": "Denied"
        case "expired": "Expired"
        default: approval.state.capitalized
        }
        state = waitingOn.map { "Waiting on \($0)" } ?? closed
        self.open = open
        title = approval.title
        detail = approval.command
        mono = true
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label(state, systemImage: open ? "\(icon).fill" : icon)
                .font(.caption.weight(.semibold))
                .foregroundStyle(open ? Theme.label : Theme.tertiary)
            Text(Markdown.inline(title))
                .font(.subheadline.weight(.medium))
                .foregroundStyle(open ? Theme.label : Theme.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if let detail, !detail.isEmpty {
                Text(detail)
                    .font(mono ? .caption.monospaced() : .caption)
                    .foregroundStyle(Theme.tertiary)
                    .lineLimit(4)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(open ? Theme.accent.opacity(0.5) : Theme.separator, lineWidth: 1))
        .padding(.trailing, 32)
    }
}
