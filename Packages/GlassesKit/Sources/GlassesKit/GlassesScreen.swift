import Foundation

/// One screen of the glasses' display, top to bottom: words on a card, a bar of short buttons, then rows to open or
/// pick. Everything the wearer can pinch is a button or a row: a swipe moves the highlight, a pinch presses it.
///
/// The display is 600 × 600, scrolls only as the highlight moves, and never shortens anything itself: a long button
/// or an unbroken word runs off its edge. So labels stay short, long words are broken (`GlassesText`) and text longer
/// than a screen is paged by the app.
public struct GlassesScreen: Sendable, Equatable {
    public enum Icon: Sendable, Equatable {
        case needsYou, working, yes, no, command
    }

    /// A button in the bar: one or two short words, never an icon. The display folds a button with an icon to the
    /// icon alone until it is highlighted, and what a pinch would do has to be read before that.
    public struct Control: Sendable, Equatable, Identifiable {
        public let id: String
        public let label: String

        public init(_ id: String, _ label: String) {
            self.id = id
            self.label = label
        }
    }

    /// A row under the bar, as wide as the display. Its title wraps.
    public struct Row: Sendable, Equatable, Identifiable {
        public enum Lead: Sendable, Equatable {
            case icon(Icon)
            case number(Int)
        }

        public let id: String
        public let lead: Lead?
        public let title: String
        public let detail: String?

        public init(id: String, lead: Lead? = nil, title: String, detail: String? = nil) {
            self.id = id
            self.lead = lead
            self.title = GlassesText.breakable(title, width: Self.titleWidth(detail: detail))
            self.detail = detail
        }

        /// What a title can be wide, beside its icon and detail, to stay on one line.
        public static func titleWidth(detail: String?) -> Double {
            let beside = detail.map { GlassesText.width($0, .meta) + Layout.iconGap } ?? 0
            return Layout.side - 2 * (Layout.edge + Layout.rowPadding.horizontal) - Layout.icon - Layout.iconGap - beside - 12
        }
    }

    /// Which screen this is, never shown: a press carries it, so one made on an older screen is told apart. It stays
    /// the same while a screen only updates itself (words arriving, a bot starting to work).
    public var id: String
    /// A small line over the rest: who it is from or for.
    public var caption: String?
    /// A line or two, large.
    public var heading: String?
    /// The words, a paragraph each.
    public var text: [String]
    /// Whether `text` is one line each instead, set as close as lines are.
    public var lines: Bool
    /// Small lines under the words: a page number, what to do elsewhere.
    public var note: [String]
    /// A photo, as JPEG, beside the words.
    public var image: Data?
    public var controls: [Control]
    /// A few small words beside the bar.
    public var aside: String?
    public var rows: [Row]
    /// The control highlighted first; the bar's first when `nil`.
    public var focus: String?
    /// Whether it brings back a display the wearer closed (Back, two fingers on the temple). A screen that only keeps
    /// itself up to date doesn't.
    public var wakes: Bool

    public init(id: String, caption: String? = nil, heading: String? = nil, text: [String] = [], lines: Bool = false, note: [String] = [], image: Data? = nil, controls: [Control], aside: String? = nil, rows: [Row] = [], focus: String? = nil, wakes: Bool = true) {
        self.id = id
        self.caption = caption
        let width = image == nil ? Layout.text : Layout.textBesideImage
        self.heading = heading.map { GlassesText.breakable($0, .heading, width: width) }
        self.text = text.map { GlassesText.breakable($0, width: width) }
        self.lines = lines
        self.note = note.map { GlassesText.breakable($0, .meta, width: width) }
        self.image = image
        self.controls = controls
        self.aside = aside
        self.rows = rows
        self.focus = focus
        self.wakes = wakes
    }

    /// The control a pinch presses before any swipe.
    public var focused: String? { focus ?? controls.first?.id ?? rows.first?.id }

    /// Everything that can be pressed, in the order a swipe reaches it.
    public var pressable: [String] { controls.map(\.id) + rows.map(\.id) }

    /// The display's measures, in its own pixels. The phone's preview draws by the same ones.
    public enum Layout {
        public static let side = 600.0
        /// Around everything. The bottom leaves room for the highlight's glow: without it the display scrolls.
        public static let edge = 12.0
        public static let bottom = 32.0
        public static let gap = 12.0
        public static let cardPadding = (vertical: 20.0, horizontal: 24.0)
        public static let rowPadding = (vertical: 16.0, horizontal: 24.0)
        public static let textGap = 8.0
        public static let iconGap = 16.0
        public static let icon = 32.0
        /// What the words on the card can be wide.
        public static let text = side - 2 * (edge + cardPadding.horizontal)
        public static let button = 88.0
        /// How tall the words on the card can be with only the bar under it.
        public static let words = side - edge - bottom - gap - button - 2 * cardPadding.vertical
        /// The largest a photo is drawn: the words stay beside it.
        public static let image = (width: 260.0, height: 260.0)
        /// What the words beside a photo can be wide.
        public static let textBesideImage = text - image.width - iconGap
    }
}
