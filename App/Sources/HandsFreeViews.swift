import SwiftUI

/// The hands-free loop on the phone: listening with the words as they come, a confirmation waiting for a yes, or
/// the last thing done. Empty when there is nothing to show.
struct HandsFreePanel: View {
    let handsFree: HandsFree
    var glassesConnected: Bool

    var body: some View {
        Group {
            if let pending = handsFree.pending {
                ConfirmCard(pending: pending, glasses: glassesConnected, busy: handsFree.busy, confirm: { Task { await handsFree.confirm() } }, cancel: { handsFree.cancelPending() })
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            } else if handsFree.listening || !handsFree.partial.isEmpty {
                ListeningCard(words: handsFree.partial, listening: handsFree.listening, stop: { handsFree.talk() }, cancel: { handsFree.cancelListening() })
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            } else if let outcome = handsFree.outcome {
                Label(outcome, systemImage: "checkmark.circle.fill")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(Theme.label)
                    .symbolRenderingMode(.hierarchical)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 9)
                    .glassEffect(.regular, in: .capsule)
                    .transition(.scale(scale: 0.9).combined(with: .opacity))
            }
        }
        .animation(.smooth(duration: 0.3), value: handsFree.pending?.id)
        .animation(.smooth(duration: 0.3), value: handsFree.listening)
        .animation(.smooth(duration: 0.3), value: handsFree.outcome)
    }
}

/// Listening: a calm, living level line and the words heard so far.
private struct ListeningCard: View {
    let words: String
    let listening: Bool
    let stop: () -> Void
    let cancel: () -> Void

    var body: some View {
        HStack(alignment: .center, spacing: 14) {
            Pulse(active: listening)
                .frame(width: 34, height: 26)
            VStack(alignment: .leading, spacing: 2) {
                Text(listening ? "Listening" : "Heard")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Theme.secondary)
                Text(words.isEmpty ? "Say a message, “tell inventory …”, or “take a picture”" : words)
                    .font(words.isEmpty ? .subheadline : .body.weight(.medium))
                    .foregroundStyle(words.isEmpty ? Theme.tertiary : Theme.label)
                    .lineLimit(3)
                    .contentTransition(.interpolate)
                    .animation(.smooth(duration: 0.2), value: words)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if listening {
                Button(action: cancel) {
                    Image(systemName: "xmark")
                        .font(.footnote.weight(.bold))
                        .foregroundStyle(Theme.secondary)
                        .frame(width: 34, height: 34)
                        .background(Theme.accentSoft, in: .circle)
                }
                .accessibilityLabel("Cancel")
                Button(action: stop) {
                    Image(systemName: "arrow.up")
                        .font(.system(size: 15, weight: .bold))
                        .foregroundStyle(Theme.onAccent)
                        .frame(width: 34, height: 34)
                        .background(Theme.accent, in: .circle)
                }
                .accessibilityLabel("Done talking")
            } else {
                ProgressView()
            }
        }
        .padding(.leading, 16)
        .padding(.trailing, 10)
        .padding(.vertical, 12)
        .glassEffect(.regular, in: .rect(cornerRadius: 26, style: .continuous))
    }
}

/// Five soft bars breathing while the microphone is open.
private struct Pulse: View {
    let active: Bool

    var body: some View {
        TimelineView(.animation(paused: !active)) { context in
            let time = context.date.timeIntervalSinceReferenceDate
            HStack(spacing: 3) {
                ForEach(0..<5, id: \.self) { bar in
                    let wave = (sin(time * 5.2 + Double(bar) * 0.9) + sin(time * 3.1 + Double(bar) * 1.7)) / 4 + 0.5
                    Capsule()
                        .fill(Theme.label.opacity(active ? 0.85 : 0.3))
                        .frame(width: 4, height: active ? 6 + 20 * wave : 6)
                }
            }
            .frame(maxHeight: .infinity)
        }
        .accessibilityHidden(true)
    }
}

/// An answer or a photo waiting for a yes: what goes, and to whom, with the glasses' pinch as the other way to say it.
private struct ConfirmCard: View {
    let pending: HandsFree.Confirmation
    let glasses: Bool
    let busy: Bool
    let confirm: () -> Void
    let cancel: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 12) {
                if let data = pending.image, let image = UIImage(data: data) {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFill()
                        .frame(width: 64, height: 64)
                        .clipShape(.rect(cornerRadius: 14, style: .continuous))
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text(pending.question)
                        .font(.body.weight(.semibold))
                        .foregroundStyle(Theme.label)
                    // All of it, whatever its length: a yes is to what is shown.
                    ScrollView {
                        VStack(alignment: .leading, spacing: 6) {
                            Text(pending.words)
                                .font(isCommand ? .footnote.monospaced() : .subheadline)
                                .foregroundStyle(Theme.label)
                            ForEach(pending.notes, id: \.self) { note in
                                Text(note)
                                    .font(.footnote)
                                    .foregroundStyle(Theme.secondary)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .scrollBounceBehavior(.basedOnSize)
                    .frame(maxHeight: 200)
                    .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }
            HStack(spacing: 8) {
                Button(action: cancel) { Text("Cancel").frame(maxWidth: .infinity) }
                    .buttonStyle(Option(primary: false))
                Button(action: confirm) { Text(confirmWord).frame(maxWidth: .infinity) }
                    .buttonStyle(Option(primary: true))
            }
            .disabled(busy)
            Label(glasses ? "Or pinch on your glasses" : "Or say “yes”", systemImage: glasses ? "hand.pinch" : "waveform")
                .font(.caption.weight(.medium))
                .foregroundStyle(Theme.tertiary)
                .frame(maxWidth: .infinity)
        }
        .padding(16)
        .background(Theme.cell, in: .rect(cornerRadius: 26, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 26, style: .continuous).strokeBorder(Theme.separator, lineWidth: 1))
        .shadow(color: .black.opacity(0.08), radius: 18, y: 6)
    }

    private var isCommand: Bool {
        if case .answer(let ask, _) = pending.action, case .approval = ask.kind { return true }
        return false
    }

    private var confirmWord: String {
        switch pending.action {
        case .send: "Send"
        case .answer(_, let option): option == "Approve" || option == "Deny" ? option : "Confirm"
        }
    }
}

/// The big way in when no chat is open: talk to any bot ("tell inventory …"), with what to say under the word.
struct TalkButton: View {
    let handsFree: HandsFree
    let available: Bool

    var body: some View {
        let listening = handsFree.listening
        Button { handsFree.talk() } label: {
            HStack(spacing: 12) {
                Image(systemName: listening ? "waveform" : "mic.fill")
                    .font(.system(size: 17, weight: .semibold))
                    .symbolEffect(.variableColor.iterative, options: .repeat(.continuous), isActive: listening)
                    .contentTransition(.symbolEffect(.replace))
                    .frame(width: 40, height: 40)
                    .foregroundStyle(Theme.onAccent)
                    .background(Theme.accent, in: .circle)
                VStack(alignment: .leading, spacing: 1) {
                    Text(listening ? "Done talking" : "Talk")
                        .font(.body.weight(.semibold))
                        .foregroundStyle(Theme.label)
                    Text(listening ? "Tap when you've said it" : "“Tell inventory …” or “Status”")
                        .font(.footnote)
                        .foregroundStyle(Theme.secondary)
                        .lineLimit(1)
                }
                .contentTransition(.opacity)
            }
            .padding(.leading, 8)
            .padding(.trailing, 22)
            .padding(.vertical, 8)
            .glassEffect(.regular.interactive(), in: .capsule)
            .animation(.smooth(duration: 0.25), value: listening)
        }
        .buttonStyle(.plain)
        .opacity(available ? 1 : 0.4)
        .disabled(!available)
        .accessibilityLabel(listening ? "Done talking" : "Talk to a bot")
    }
}
