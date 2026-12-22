import MWDATDisplay
import UIKit

extension GlassesScreen {
    /// The screen in the SDK's own components. `pressed` gets the id of what a pinch pressed.
    func view(image: UIImage?, pressed: @escaping @Sendable (String) -> Void) -> FlexBox {
        FlexBox(spacing: Layout.gap) {
            if hasWords || image != nil { card(image) }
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
