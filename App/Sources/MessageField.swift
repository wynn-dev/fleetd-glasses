import SwiftUI
import UIKit

/// The field a message is written in: it grows with its words up to six lines, then scrolls. A picture can be pasted
/// into it, which SwiftUI's own field has no way to take.
struct MessageField: UIViewRepresentable {
    /// The draft's words when this was drawn. The field may be letters ahead by the time it is brought up to date, so
    /// it reads them again with `read`: a value from a moment ago would take the last letters away.
    let text: String
    let read: () -> String
    let write: (String) -> Void
    @Binding var writing: Bool
    let label: String
    /// Pictures pasted, or put in from the keyboard.
    let pasted: ([NSItemProvider]) -> Void
    @Environment(\.isEnabled) private var enabled

    static let lines: CGFloat = 6

    func makeUIView(context: Context) -> Field {
        let field = Field()
        field.delegate = context.coordinator
        field.font = .preferredFont(forTextStyle: .body)
        field.adjustsFontForContentSizeCategory = true
        field.backgroundColor = .clear
        field.textColor = UIColor(Theme.label)
        field.tintColor = UIColor(Theme.label)
        field.textContainerInset = UIEdgeInsets(top: 11, left: 0, bottom: 11, right: 0)
        field.textContainer.lineFragmentPadding = 0
        field.isScrollEnabled = false
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return field
    }

    func updateUIView(_ field: Field, context: Context) {
        context.coordinator.view = self
        field.pasted = pasted
        field.accessibilityLabel = label
        if field.isEditable != enabled { field.isEditable = enabled }
        context.coordinator.take(read(), into: field)
        guard writing != field.isFirstResponder else { return }
        // Not inside SwiftUI's own update, which the keyboard's arrival sets off again.
        DispatchQueue.main.async {
            guard context.coordinator.view.writing != field.isFirstResponder else { return }
            if context.coordinator.view.writing { field.becomeFirstResponder() } else { field.resignFirstResponder() }
        }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView field: Field, context: Context) -> CGSize? {
        guard let width = proposal.width, width.isFinite, width > 0 else { return nil }
        let whole = field.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height
        let most = (field.font?.lineHeight ?? 22) * Self.lines + field.textContainerInset.top + field.textContainerInset.bottom
        let scrolls = whole > most + 1
        if field.isScrollEnabled != scrolls { field.isScrollEnabled = scrolls }
        return CGSize(width: width, height: min(whole, most).rounded(.up))
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    final class Coordinator: NSObject, UITextViewDelegate {
        var view: MessageField
        /// What the field and the draft last agreed on.
        private var words = ""
        private var telling = false
        init(_ view: MessageField) { self.view = view }

        /// Puts words in the field only when they changed elsewhere. It may hold letters the draft doesn't have yet:
        /// one just typed, or one being told of, which has SwiftUI catch up on earlier changes first. Those stay.
        func take(_ draft: String, into field: UITextView) {
            guard !telling, draft != words else { return }
            words = draft
            field.text = draft
        }

        func textViewDidChange(_ field: UITextView) {
            words = field.text
            telling = true
            view.write(words)
            telling = false
        }
        func textViewDidBeginEditing(_ field: UITextView) { if !view.writing { view.writing = true } }
        func textViewDidEndEditing(_ field: UITextView) { if view.writing { view.writing = false } }
    }

    final class Field: UITextView {
        var pasted: ([NSItemProvider]) -> Void = { _ in }

        private var pictures: [NSItemProvider] {
            // A page's words copied with a picture of them stay words.
            UIPasteboard.general.hasStrings ? [] : UIPasteboard.general.itemProviders.filter { $0.canLoadObject(ofClass: UIImage.self) }
        }

        override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool {
            if action == #selector(paste(_:)), isEditable, UIPasteboard.general.hasImages { return true }
            return super.canPerformAction(action, withSender: sender)
        }

        override func paste(_ sender: Any?) {
            let pictures = pictures
            if pictures.isEmpty { super.paste(sender) } else { pasted(pictures) }
        }
    }
}
