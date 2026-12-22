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

    /// A conversation, instead of a card of words: whose it is, then what was said, the person's words set in from the
    /// left and the lead's as wide as the display. It keeps one height, so the words and the bar stay where they are
    /// while a reply is written.
    public struct Thread: Sendable, Equatable {
        public enum From: Sendable, Equatable {
            case you, lead
            /// What is happening rather than what was said ("Working"), where the reply will be.
            case status
        }

        public struct Paragraph: Sendable, Equatable {
            public enum Tone: Sendable, Equatable {
                case plain
                /// A heading: small, over what it names.
                case label
                /// A quote, code, a card: there, but not the lead's own sentences.
                case quiet
            }

            /// Cut where they wrap (`GlassesText.lines`), so what is shown stays put as more words come.
            public let lines: [String]
            public let tone: Tone
            /// A list's mark, on the first line: the words hang beside it.
            public let mark: String?
            /// How far in it is set, its mark included.
            public let indent: Double

            public init(_ lines: [String], _ tone: Tone = .plain, mark: String? = nil, indent: Double = 0) {
                self.lines = lines
                self.tone = tone
                self.mark = mark
                self.indent = indent
            }

            public var style: GlassesText.Style { tone == .label ? .meta : .body }
            public var height: Double { Double(lines.count) * style.lineHeight }
        }

        public struct Bubble: Sendable, Equatable {
            public let from: From
            public let paragraphs: [Paragraph]

            public init(_ from: From, _ paragraphs: [Paragraph]) {
                self.from = from
                self.paragraphs = paragraphs
            }

            public var height: Double {
                2 * Layout.bubblePadding + paragraphs.reduce(0) { $0 + $1.height } + Double(max(0, paragraphs.count - 1)) * Layout.textGap
            }
        }

        public let name: String
        /// A few small words beside the name: "Listening", another bot that replied, when this was said.
        public let status: String?
        public let bubbles: [Bubble]

        public init(name: String, status: String? = nil, bubbles: [Bubble]) {
            let beside = status.map { GlassesText.width($0, .meta) + Layout.iconGap } ?? 0
            self.name = GlassesText.fitted(name, .meta, width: Layout.text - beside - 8)
            self.status = status
            self.bubbles = bubbles
        }

        /// What the bubbles leave empty over the bar.
        var rest: Double { max(0, Layout.bubbles - bubbles.reduce(0) { $0 + Layout.gap + $1.height }) }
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
    /// The conversation, instead of all the words above.
    public var thread: Thread?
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

    /// A bot's conversation over its bar.
    public init(id: String, thread: Thread, controls: [Control], focus: String? = nil, wakes: Bool = true) {
        self.init(id: id, controls: controls, focus: focus, wakes: wakes)
        self.thread = thread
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
        /// The name over a conversation.
        public static let namePadding = 8.0
        public static let name = GlassesText.Style.meta.lineHeight + 2 * namePadding
        /// How tall the bubbles under it can be, each with the gap over it.
        public static let bubbles = side - edge - bottom - gap - button - name
        public static let bubblePadding = 14.0
        /// How far in the person's own words are set, and what they can be wide.
        public static let inset = 72.0
        public static let yours = text - inset
        /// The largest a photo is drawn: the words stay beside it.
        public static let image = (width: 260.0, height: 260.0)
        /// What the words beside a photo can be wide.
        public static let textBesideImage = text - image.width - iconGap
    }
}
