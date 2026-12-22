import FleetdKit
import SwiftUI

/// What is inside one bubble of a message: words, a card, a picture or a file, at its own width and on its author's
/// side. The thread stacks these and wraps each with what acts on it (reply, copy).
struct MessageBubble: View {
    let message: ChatMessage
    let bubble: Bubble
    let workspace: Workspace
    /// The asks still open (`messageId#part`), each with who it waits on: "you", or the teammate it is for.
    let open: [String: String]
    /// The person's replies to asks, by the ask's id.
    let answers: [String: String]

    private var mine: Bool { message.author == "human" }

    var body: some View {
        switch bubble {
        case .words(let words, _):
            Inset(mine ? 0 : 32) { WordsBubble(words: words, mine: mine) }
        case .ask(let question, let options, let part, let dismissed):
            AskRecord(question: question, options: options, waitingOn: open["\(message.messageId)#\(part)"], dismissed: dismissed, answer: answers["\(message.messageId)#\(part)"])
        case .image(let attachmentId, _):
            RemoteImage(workspace: workspace, ref: message.projectRef, attachmentId: attachmentId)
        case .file(let attachment):
            Label(attachment.name, systemImage: "doc")
                .font(.subheadline)
                .foregroundStyle(Theme.secondary)
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .background(Theme.bubble, in: .rect(cornerRadius: 18, style: .continuous))
        case .unshown(let kind, _):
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

    var body: some View {
        Text(Markdown.inline(words))
            .font(.body)
            .foregroundStyle(mine ? Theme.onMine : Theme.label)
            .tint(mine ? Theme.onMine : Color(light: 0x1D5FD3, dark: 0x74A6FF))
            .padding(.horizontal, 14)
            .padding(.vertical, 9)
            .background(mine ? Theme.mine : Theme.bubble, in: .rect(cornerRadius: 20, style: .continuous))
    }
}

enum Markdown {
    /// Bold, italics, code and links, with the text's own line breaks.
    static func inline(_ text: String) -> AttributedString {
        (try? AttributedString(markdown: text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(text)
    }
}

private struct RemoteImage: View {
    let workspace: Workspace
    let ref: ProjectRef
    let attachmentId: String
    @State private var image: UIImage?
    @State private var failed = false

    init(workspace: Workspace, ref: ProjectRef, attachmentId: String) {
        self.workspace = workspace
        self.ref = ref
        self.attachmentId = attachmentId
        _image = State(initialValue: workspace.heldImage(attachmentId).flatMap(UIImage.init(data:)))
    }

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
            guard image == nil else { return }
            if let data = await workspace.image(attachmentId, in: ref), let image = UIImage(data: data) {
                self.image = image
            } else {
                failed = true
            }
        }
    }
}
