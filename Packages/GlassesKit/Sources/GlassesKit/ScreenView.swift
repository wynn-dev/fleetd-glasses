import MWDATDisplay
import UIKit

extension GlassesScreen {
    /// The screen in the SDK's own components. `pressed` gets the id of what a pinch pressed.
    func view(image: UIImage?, pressed: @escaping @Sendable (String) -> Void) -> FlexBox {
        FlexBox(spacing: Layout.gap) {
            if let thread { conversation(thread) } else if hasWords || image != nil { card(image) }
            if !controls.isEmpty || aside != nil { bar(pressed) }
            for row in rows {
                view(row).onTap { pressed(row.id) }
            }
        }
        .padding(EdgeInsets(top: Layout.edge, bottom: Layout.bottom, leading: Layout.edge, trailing: Layout.edge))
    }

    private var hasWords: Bool { caption != nil || heading != nil || !text.isEmpty || !note.isEmpty }

    /// The words, on a surface of their own: over a bright room, bare text on a see-through display is hard to read.
    private func card(_ image: UIImage?) -> FlexBox {
        FlexBox(direction: .row, spacing: Layout.iconGap, crossAlignment: .center) {
            if let image { FlexBox { Image(image: image, sizePreset: .fill, cornerRadius: .medium) } }
            FlexBox(spacing: Layout.textGap) {
                if let caption { Text(caption, style: .meta, color: .secondary) }
                if let heading { Text(heading, style: .heading) }
                // One text per paragraph: the display runs a line break into a space.
                if !text.isEmpty {
                    FlexBox(spacing: lines ? 0 : Layout.textGap) {
                        for paragraph in text { Text(paragraph) }
                    }
                }
                for line in note { Text(line, style: .meta, color: .secondary) }
            }
            .flexGrow(1)
            .flexShrink(1)
        }
        .padding(EdgeInsets(top: Layout.cardPadding.vertical, bottom: Layout.cardPadding.vertical, leading: Layout.cardPadding.horizontal, trailing: Layout.cardPadding.horizontal))
        .background(.card)
    }

    /// The display sets what is shorter than itself at its foot, so the conversation always fills the room over the bar:
    /// else every new line would push the ones before it up.
    private func conversation(_ thread: Thread) -> FlexBox {
        FlexBox(spacing: Layout.gap) {
            FlexBox(direction: .row, spacing: Layout.iconGap, crossAlignment: .center) {
                Text(thread.name, style: .meta).flexGrow(1).flexShrink(1)
                if let status = thread.status { Text(status, style: .meta, color: .secondary) }
            }
            .padding(EdgeInsets(top: Layout.namePadding, bottom: Layout.namePadding, leading: Layout.cardPadding.horizontal, trailing: Layout.cardPadding.horizontal))
            .background(.card)
            for bubble in thread.bubbles { view(bubble) }
        }
        .padding(EdgeInsets(top: 0, bottom: thread.rest, leading: 0, trailing: 0))
    }

    private func view(_ bubble: Thread.Bubble) -> FlexBox {
        let words = FlexBox(spacing: Layout.textGap) {
            for paragraph in bubble.paragraphs { view(paragraph, dim: bubble.from == .status) }
        }
        .padding(EdgeInsets(top: Layout.bubblePadding, bottom: Layout.bubblePadding, leading: Layout.cardPadding.horizontal, trailing: Layout.cardPadding.horizontal))
        .background(.card)
        return switch bubble.from {
        case .lead: words
        case .you: FlexBox { words }.padding(EdgeInsets(top: 0, bottom: 0, leading: Layout.inset, trailing: 0))
        // As wide as its words.
        case .status: FlexBox(direction: .row) { words }
        }
    }

    private func view(_ paragraph: Thread.Paragraph, dim: Bool) -> FlexBox {
        let color: TextColor = dim || paragraph.tone != .plain ? .secondary : .primary
        // A text for each line, as they were cut: the display never wraps them again.
        let lines = FlexBox { for line in paragraph.lines { Text(line, style: paragraph.style == .meta ? .meta : .body, color: color) } }
        guard let mark = paragraph.mark else { return lines.padding(EdgeInsets(top: 0, bottom: 0, leading: paragraph.indent, trailing: 0)) }
        return FlexBox(direction: .row) {
            FlexBox { Text(mark, color: .secondary) }.padding(EdgeInsets(top: 0, bottom: 0, leading: max(0, paragraph.indent - GlassesText.width(mark) - Layout.textGap), trailing: Layout.textGap))
            lines
        }
    }

    private func bar(_ pressed: @escaping @Sendable (String) -> Void) -> FlexBox {
        FlexBox(direction: .row, spacing: Layout.iconGap, crossAlignment: .center) {
            if !controls.isEmpty {
                ButtonGroup(alignment: .start) {
                    for control in controls {
                        let button = Button(label: control.label) { pressed(control.id) }
                        if control.id == focused { button.actionRole(.primary) } else { button }
                    }
                }
            }
            if let aside { Text(aside, style: .meta, color: .secondary).flexGrow(1).flexShrink(1) }
        }
    }

    private func view(_ row: Row) -> FlexBox {
        FlexBox(direction: .row, spacing: Layout.iconGap, crossAlignment: .center) {
            if case .icon(let icon)? = row.lead { MWDATDisplay.Icon(name: icon.name) }
            if case .number(let number)? = row.lead { Text("\(number)", color: .secondary) }
            Text(row.title).flexGrow(1).flexShrink(1)
            if let detail = row.detail { Text(detail, style: .meta, color: .secondary) }
        }
        .padding(EdgeInsets(top: Layout.rowPadding.vertical, bottom: Layout.rowPadding.vertical, leading: Layout.rowPadding.horizontal, trailing: Layout.rowPadding.horizontal))
        .background(.card)
    }
}

private extension GlassesScreen.Icon {
    var name: IconName {
        switch self {
        case .needsYou: .bell
        case .working: .threeDotsHorizontal
        case .yes: .checkmark
        case .no: .x
        case .command: .code
        }
    }
}
