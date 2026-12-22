import FleetdKit
import SwiftUI
import UIKit

/// Where the reader is in a thread.
struct ThreadPlace: Equatable {
    /// At the newest message: what comes next is followed.
    var atEnd = true
    /// Close enough to the oldest message held to read those before it.
    var nearTop = false
    /// Far enough from the newest message to want a way back.
    var far = false
}

/// Moves a thread for the views around it.
@MainActor final class ThreadScroller {
    fileprivate(set) weak var thread: ThreadController?

    func toEnd() { thread?.toEnd() }
    func show(_ row: String, part: Int) { thread?.show(row, part: part) }
    func placed(_ part: Int, of row: String, at frame: CGRect) { thread?.placed(part, of: row, at: frame) }
}

/// The rows of a thread in a scroll view that is laid out by hand, so that nothing the reader looks at ever moves by
/// itself: SwiftUI's lazy stacks guess the height of what they haven't drawn, and jump when they learn it. Each row is
/// a SwiftUI view.
struct ThreadScroll: UIViewControllerRepresentable {
    let rows: [ThreadRow]
    let lit: ChatReplyTo?
    /// The bars and the keyboard over the thread.
    let insets: EdgeInsets
    let scroller: ThreadScroller
    let content: (ThreadRow, ChatReplyTo?) -> AnyView
    let moved: (ThreadPlace) -> Void

    func makeUIViewController(context: Context) -> ThreadController {
        let thread = ThreadController()
        scroller.thread = thread
        return thread
    }

    func updateUIViewController(_ thread: ThreadController, context: Context) {
        thread.content = content
        thread.moved = moved
        thread.reduceMotion = context.environment.accessibilityReduceMotion
        thread.set(insets: UIEdgeInsets(top: insets.top, left: 0, bottom: insets.bottom, right: 0), animation: context.transaction.animation)
        thread.set(rows, lit: lit)
    }
}

final class ThreadController: UIViewController, UIScrollViewDelegate {
    var content: (ThreadRow, ChatReplyTo?) -> AnyView = { _, _ in AnyView(EmptyView()) }
    var moved: (ThreadPlace) -> Void = { _ in }
    var reduceMotion = false

    private(set) var rows: [ThreadRow] = []
    private var lit: ChatReplyTo?
    private var index: [String: Int] = [:]
    /// The heights of the rows drawn so far, at this width.
    private var heights: [String: CGFloat] = [:]
    /// Where each row starts, and where the last one ends.
    private var tops: [CGFloat] = [0]
    private var hosts: [String: RowHost] = [:]
    private var insets = UIEdgeInsets.zero
    /// The bars over the thread as last told, taken in with the next layout.
    private var bars: (insets: UIEdgeInsets, animation: Animation?) = (.zero, nil)
    private var width: CGFloat = 0
    private(set) var place = ThreadPlace()
    private var laying = false
    /// The bars take their places as a chat opens: the thread is there from the start, not on its way.
    private var opened: CFTimeInterval?
    private var settled: Bool { opened.map { CACurrentMediaTime() - $0 > 0.6 } ?? false }
    /// The long reply that was held at its first line.
    private var held: String?

    /// What a row is taken to be until it is drawn. Being wrong only shows in the length of the scroll bar.
    private static let guess: CGFloat = 90
    private static let side: CGFloat = 14
    /// How far off the end still counts as there.
    private static let slack: CGFloat = 12

    let scroll = ThreadScrollView()

    override func loadView() {
        scroll.contentInsetAdjustmentBehavior = .never
        scroll.alwaysBounceVertical = true
        scroll.keyboardDismissMode = .interactive
        scroll.backgroundColor = .clear
        scroll.delegate = self
        scroll.topEdgeEffect.style = .soft
        scroll.bottomEdgeEffect.style = .soft
        scroll.laidOut = { [weak self] in self?.lay() }
        let box = ThreadBox()
        box.addSubview(scroll)
        box.laidOut = { [weak self] in self?.fit() }
        view = box
        setContentScrollView(scroll)
        registerForTraitChanges([UITraitPreferredContentSizeCategory.self, UITraitLegibilityWeight.self]) { (thread: ThreadController, _: UITraitCollection) in
            thread.heights = [:]
            thread.scroll.setNeedsLayout()
        }
    }

    // MARK: What it shows

    func set(_ new: [ThreadRow], lit: ChatReplyTo?) {
        guard new != rows || lit != self.lit else { return }
        let old = rows, first = old.isEmpty
        let lightChanged = lit != self.lit
        self.lit = lit
        let mark = marked()
        rows = new
        index = Dictionary(new.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { $1 })
        let before = Dictionary(old.map { ($0.id, $0) }, uniquingKeysWith: { $1 })
        for row in new {
            guard let was = before[row.id], was != row || (lightChanged && hosts[row.id] != nil) else { continue }
            if let host = hosts[row.id] {
                host.rootView = root(row)
                if was != row { heights[row.id] = host.height(at: inner) }
            } else {
                heights[row.id] = nil
            }
        }
        for (id, host) in hosts where index[id] == nil {
            hosts[id] = nil
            host.leave(fading: !reduceMotion)
        }
        // Only what comes or goes at the end moves, and only for a reader who is there.
        let moves = !first && place.atEnd && !scroll.isTracking && view.window != nil && old.last(where: { $0.message != nil })?.id != new.last(where: { $0.message != nil })?.id
        let added = moves ? Set(new.lazy.map(\.id).filter { before[$0] == nil }) : []
        if moves { animate { self.lay(from: mark, arriving: added) } } else { lay(from: mark) }
    }

    func set(insets new: UIEdgeInsets, animation: Animation?) {
        guard new != bars.insets else { return }
        bars = (new, animation)
        view.setNeedsLayout()
    }

    /// Takes the room there is. The keyboard and the bars come and go in several steps, some of which take the
    /// keyboard off the height and some off the insets: the scroll view keeps the whole screen, and only where they
    /// end up counts.
    private func fit() {
        let box = view.bounds, height = max(box.height, view.window?.bounds.height ?? 0)
        guard box.width > 0, box.height > 0 else { return }
        var new = bars.insets
        new.bottom += height - box.height
        let frame = CGRect(x: 0, y: 0, width: box.width, height: height)
        if scroll.frame != frame { scroll.frame = frame }
        guard new != insets else { return }
        let rise = new.bottom - insets.bottom, keyboard = abs(rise) > 150
        var mark = marked()
        // The keyboard takes the thread up with it, so what was just above the field still is: the bubble replied to.
        if keyboard, !scroll.isTracking, !scroll.isDecelerating { mark?.y -= rise }
        insets = new
        scroll.verticalScrollIndicatorInsets = new
        if view.window == nil || scroll.isTracking || !settled {
            lay(from: mark)
        } else if keyboard, let animation = bars.animation {
            // At its own pace. SwiftUI's animations don't add up with the glides of the rows, which a send sets off
            // together with the composer's own change of height.
            UIView.animate(animation) { self.lay(from: mark) }
        } else {
            animate { self.lay(from: mark) }
        }
    }

    // MARK: Moving

    func toEnd() {
        guard !rows.isEmpty, !place.atEnd || abs(scroll.contentOffset.y - end) > 1 else { return }
        scroll.setContentOffset(scroll.contentOffset, animated: false)
        let far = end - scroll.bounds.height
        if scroll.contentOffset.y < far { move(to: far) }
        place.atEnd = true
        animate { self.lay(from: nil) }
        tell()
    }

    /// Where a bubble is in its row.
    func placed(_ part: Int, of id: String, at frame: CGRect) { hosts[id]?.bubbles[part] = frame }

    /// Brings a row, or one bubble of it, to the middle, from close by when it is far: the way there says nothing.
    func show(_ id: String, part: Int? = nil) {
        guard let at = index[id] else { return }
        scroll.setContentOffset(scroll.contentOffset, animated: false)
        place.atEnd = false
        let was = scroll.contentOffset.y, page = scroll.bounds.height
        func middle() -> CGFloat {
            let bubble = part.flatMap { hosts[id]?.bubbles[$0] }
            let top = bubble.map { tops[at] + rows[at].gap + $0.minY } ?? tops[at]
            let room = page - insets.top - insets.bottom, tall = bubble?.height ?? tops[at + 1] - tops[at]
            // One taller than the screen shows from its start.
            let y = tall > room ? top - insets.top - 8 : top + tall / 2 - insets.top - room / 2
            return min(end, max(start, y))
        }
        // Drawn there once, so its height, its bubbles and those around it are known.
        for _ in 0..<3 {
            move(to: middle())
            hosts[id]?.view.layoutIfNeeded()
        }
        let to = middle()
        move(to: abs(to - was) < page * 1.5 ? was : to + (was > to ? page * 0.6 : -page * 0.6))
        animate { self.move(to: middle()) }
        // As far down as it goes: what comes next is followed.
        place.atEnd = end - scroll.contentOffset.y < 1
        tell()
    }

    /// Each glide adds to those still under way, so one that comes on top of another never jumps.
    private func animate(_ changes: @escaping () -> Void) {
        guard !reduceMotion, view.window != nil else { return changes() }
        UIView.animate(springDuration: 0.36, bounce: 0, options: .allowUserInteraction, animations: changes)
    }

    private func move(to y: CGFloat) {
        scroll.contentOffset.y = min(end, max(start, y))
        lay()
    }

    // MARK: Layout

    private var inner: CGFloat { max(0, width - Self.side * 2) }
    private var start: CGFloat { -insets.top }
    /// The offset with the newest message right over the bar.
    private var end: CGFloat { max(start, (tops.last ?? 0) + insets.bottom - scroll.bounds.height) }

    /// A row on screen and where it is, to put it back there once others changed.
    private struct Mark { let id: String; var y: CGFloat }

    private func marked() -> Mark? {
        guard !rows.isEmpty, !place.atEnd || scroll.isTracking || scroll.isDecelerating else { return nil }
        let top = scroll.contentOffset.y + insets.top
        // The slot for older messages goes and comes: it holds nothing in place.
        var at = first(endingAfter: top)
        if case .older = rows[at].content, at + 1 < rows.count { at += 1 }
        return Mark(id: rows[at].id, y: tops[at] - scroll.contentOffset.y)
    }

    private func first(endingAfter y: CGFloat) -> Int {
        var low = 0, high = rows.count - 1
        while low < high {
            let middle = (low + high) / 2
            if tops[middle + 1] > y { high = middle } else { low = middle + 1 }
        }
        return low
    }

    private func lay() { lay(from: marked()) }

    /// Puts the rows around the screen in place: with the end in view when the reader is there, else with the marked
    /// row where it was. A row drawn for the first time is measured before anything is placed.
    private func lay(from mark: Mark?, arriving: Set<String> = []) {
        guard !laying, scroll.bounds.width > 0, !rows.isEmpty else { return }
        laying = true
        defer { laying = false }
        if scroll.bounds.width != width {
            width = scroll.bounds.width
            heights = [:]
        }
        if opened == nil, view.window != nil { opened = CACurrentMediaTime() }
        let page = scroll.bounds.height
        var y = scroll.contentOffset.y
        var shown = 0...0
        while true {
            stack()
            if let mark, let at = index[mark.id] {
                y = tops[at] - mark.y
                // Nothing is left under the end when what covered it goes: the keyboard, a removed message.
                if !scroll.isTracking, !scroll.isDecelerating {
                    if y > end { (y, place.atEnd) = (end, true) }
                    y = max(start, y)
                }
            } else if place.atEnd, !scroll.isTracking {
                y = end
                // A long reply is followed until its first line is at the top, then held there to be read.
                if let long = growing, tops[long] - insets.top - 8 < y {
                    y = tops[long] - insets.top - 8
                    held = rows[long].id
                    place.atEnd = false
                }
            }
            shown = first(endingAfter: y - page * 0.5)...first(endingAfter: y + page * 1.5)
            var learned = false
            for at in shown where heights[rows[at].id] == nil {
                heights[rows[at].id] = host(at).height(at: inner)
                learned = true
            }
            if !learned { break }
        }

        for at in shown {
            let row = rows[at], fresh = hosts[row.id] == nil || hosts[row.id]?.view.superview == nil
            let host = host(at)
            guard let frame = frame(of: row.id) else { continue }
            if fresh {
                UIView.performWithoutAnimation {
                    host.view.frame = frame
                    scroll.addSubview(host.view)
                    host.didMove(toParent: self)
                    if arriving.contains(row.id) {
                        host.view.alpha = 0
                        host.view.layoutIfNeeded()
                    }
                }
                if arriving.contains(row.id) { host.view.alpha = 1 }
            } else if host.view.frame != frame {
                host.view.frame = frame
            }
        }
        let kept = first(endingAfter: y - page)...first(endingAfter: y + page * 2)
        for (id, host) in hosts where !(index[id].map(kept.contains) ?? false) {
            hosts[id] = nil
            host.leave(fading: false)
        }

        let size = CGSize(width: width, height: tops.last ?? 0)
        if scroll.contentSize != size { scroll.contentSize = size }
        // Its own insets make the offsets it rests at, a short thread's too: that one sits on the bar.
        let lift = max(0, page - insets.top - insets.bottom - size.height)
        let around = UIEdgeInsets(top: insets.top + lift, left: 0, bottom: insets.bottom, right: 0)
        if scroll.contentInset != around { scroll.contentInset = around }
        if place.atEnd, !scroll.isTracking, !scroll.isDecelerating { y = lift > 0 ? -around.top : end }
        if abs(scroll.contentOffset.y - y) > 0.1 { scroll.contentOffset.y = y }
        tell()
    }

    /// The reply being written at the end, unless it was held once already: whoever went on down wants its end.
    private var growing: Int? {
        guard let at = rows.lastIndex(where: { $0.message != nil }), let message = rows[at].message, message.author == "lead", !message.isFinal, rows[at].id != held else { return nil }
        return at
    }

    private func stack() {
        tops.removeAll(keepingCapacity: true)
        tops.reserveCapacity(rows.count + 1)
        var y: CGFloat = 0
        for row in rows {
            tops.append(y)
            y += row.gap + (heights[row.id] ?? Self.guess)
        }
        tops.append(y)
    }

    private func root(_ row: ThreadRow) -> RowRoot {
        RowRoot(content: content(row, lit)) { [weak self] size in self?.grew(row.id, to: size) }
    }

    private func host(_ at: Int) -> RowHost {
        let row = rows[at]
        if let host = hosts[row.id] { return host }
        let host = RowHost(rootView: root(row))
        host.view.backgroundColor = .clear
        host.sizingOptions = []
        host.safeAreaRegions = []
        addChild(host)
        hosts[row.id] = host
        return host
    }

    /// A row on screen changed its own height: a reply being written, a card unfolded.
    private func grew(_ id: String, to size: CGSize) {
        let height = size.height.rounded(.up)
        // SwiftUI tells of a row laid out before it has its width, too: a tall, narrow one.
        guard abs(size.width - inner) < 1, index[id] != nil, hosts[id] != nil, let was = heights[id], abs(was - height) > 0.5 else { return }
        let mark = marked()
        heights[id] = height
        // What the reader follows glides up; anything else grows below what they look at, or is put right at once.
        if mark == nil, height > was { animate { self.lay(from: nil) } } else { lay(from: mark) }
    }

    // MARK: The reader

    private func tell() {
        place.nearTop = !rows.isEmpty && scroll.contentOffset.y + insets.top < scroll.bounds.height * 3
        place.far = !place.atEnd && end - scroll.contentOffset.y > 120
        if told != place {
            told = place
            moved(place)
        }
    }
    private var told = ThreadPlace()

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        guard !laying, scroll.isDragging || scroll.isDecelerating else { return }
        read()
    }

    /// The reader moved the thread to where it is.
    func read() {
        place.atEnd = end - scroll.contentOffset.y < Self.slack
        tell()
    }

    /// Where a row is in the thread, when it is held.
    func frame(of id: String) -> CGRect? {
        index[id].map { CGRect(x: Self.side, y: tops[$0] + rows[$0].gap, width: inner, height: tops[$0 + 1] - tops[$0] - rows[$0].gap) }
    }

    func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate: Bool) {
        if !willDecelerate { settle() }
    }

    func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) { settle() }

    /// At the end once the finger is off: what came meanwhile is shown.
    private func settle() {
        if place.atEnd { animate { self.lay() } }
    }

    func scrollViewShouldScrollToTop(_ scrollView: UIScrollView) -> Bool {
        place.atEnd = false
        tell()
        return true
    }
}

private final class ThreadBox: UIView {
    var laidOut: () -> Void = {}

    override func layoutSubviews() {
        super.layoutSubviews()
        laidOut()
    }
}

final class ThreadScrollView: UIScrollView {
    var laidOut: () -> Void = {}

    override func layoutSubviews() {
        super.layoutSubviews()
        laidOut()
    }

    /// A drag that starts on a button scrolls.
    override func touchesShouldCancel(in view: UIView) -> Bool { true }
}

/// A row's view as tall as it wants to be, telling when that changes.
struct RowRoot: View {
    let content: AnyView
    let grew: (CGSize) -> Void
    static let space = "row"

    var body: some View {
        content
            .frame(maxWidth: .infinity)
            .fixedSize(horizontal: false, vertical: true)
            .coordinateSpace(.named(Self.space))
            .onGeometryChange(for: CGSize.self, of: \.size) { grew($0) }
            .frame(maxHeight: .infinity, alignment: .top)
    }
}

private final class RowHost: UIHostingController<RowRoot> {
    /// Where its bubbles are in it, by their part.
    var bubbles: [Int: CGRect] = [:]

    func height(at width: CGFloat) -> CGFloat {
        sizeThatFits(in: CGSize(width: width, height: .greatestFiniteMagnitude)).height.rounded(.up)
    }

    func leave(fading: Bool) {
        willMove(toParent: nil)
        removeFromParent()
        guard fading else { return view.removeFromSuperview() }
        UIView.animate(withDuration: 0.2) { self.view.alpha = 0 } completion: { _ in self.view.removeFromSuperview() }
    }
}
