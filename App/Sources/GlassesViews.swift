import GlassesKit
import SwiftUI

// The glasses on the phone: a chip with their state, a preview of their display, and a sheet that sets them up.

/// The glasses' state in a glance: connected with their battery, connecting, or what to do. Tapping it opens the
/// glasses' sheet, where the fix is one tap.
struct GlassesChip: View {
    let glasses: GlassesLink
    @State private var open = false

    var body: some View {
        Button { open = true } label: {
            HStack(spacing: 7) {
                Image(systemName: "eyeglasses")
                    .font(.subheadline.weight(.semibold))
                    .overlay(alignment: .topTrailing) {
                        Circle()
                            .fill(dot)
                            .frame(width: 7, height: 7)
                            .overlay(Circle().stroke(Theme.ground, lineWidth: 1.5))
                            .offset(x: 4, y: -2)
                            .opacity(dot == .clear ? 0 : 1)
                    }
                Text(words)
                    .font(.footnote.weight(.semibold))
                    .lineLimit(1)
                if case .connected(_, let battery?) = glasses.status {
                    Text("\(battery)%")
                        .font(.footnote.weight(.medium))
                        .monospacedDigit()
                        .foregroundStyle(battery <= 20 ? Theme.warning : Theme.secondary)
                }
            }
            .foregroundStyle(glasses.status.isConnected ? Theme.label : Theme.secondary)
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .glassEffect(.regular.interactive(), in: .capsule)
            .fixedSize()
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Glasses: \(words)")
        .sheet(isPresented: $open) { GlassesSheet(glasses: glasses) }
    }

    private var words: String {
        switch glasses.status {
        case .unavailable: "Phone only"
        case .disconnected: GlassesLayer.wasSetUp || glasses.isSimulated ? "Connect" : "Set up glasses"
        case .registering: "Waiting for Meta AI"
        case .searching: "Finding glasses…"
        case .connecting: "Connecting…"
        case .paused: "Paused"
        case .connected(let name, _): glasses.isSimulated ? "Simulated" : name
        case .needsSetup: "Needs setup"
        }
    }

    private var dot: Color {
        switch glasses.status {
        case .connected: Theme.success
        case .registering, .searching, .connecting, .paused: Theme.secondary
        case .needsSetup: Theme.warning
        case .unavailable, .disconnected: .clear
        }
    }
}

// MARK: - The display

/// What the glasses' display shows, drawn on the phone: the same words on the same lines, buttons and rows, light on
/// black, on the display's own 600 pixels and scaled down whole. As on the display, a longer screen starts at its top
/// and runs on below. The black over a shorter one is left out.
struct GlassesDisplay: View {
    let screen: GlassesScreen
    var maxHeight = Double.infinity
    @State private var height = Layout.side
    @State private var width = 0.0

    private typealias Layout = GlassesScreen.Layout

    var body: some View {
        let shown = min(height, Layout.side)
        let scale = max(0.01, min(width / Layout.side, maxHeight / shown))
        content
            .frame(width: Layout.side)
            .fixedSize()
            .onGeometryChange(for: Double.self) { $0.size.height } action: { height = $0 }
            .frame(height: shown, alignment: .top)
            .clipped()
            .scaleEffect(scale)
            .frame(width: Layout.side * scale, height: shown * scale)
            .frame(maxWidth: .infinity)
            .onGeometryChange(for: Double.self) { $0.size.width } action: { width = $0 }
            .background(.black, in: .rect(cornerRadius: 20, style: .continuous))
            .clipShape(.rect(cornerRadius: 20, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).strokeBorder(.white.opacity(0.10), lineWidth: 1))
            .environment(\.colorScheme, .dark)
            .accessibilityElement(children: .combine)
            .accessibilityLabel("On your glasses: \(words)")
    }

    private var words: String {
        let thread = screen.thread.map { thread in
            [thread.name, thread.status].compactMap { $0 } + thread.bubbles.map { bubble in
                (bubble.from == .you ? "You: " : "") + bubble.paragraphs.map { $0.lines.joined(separator: " ") }.joined(separator: ". ")
            }
        } ?? []
        return ([screen.caption, screen.heading].compactMap { $0 } + thread + screen.text + screen.note + screen.rows.map(\.title)).joined(separator: ". ")
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: Layout.gap) {
            if let thread = screen.thread { conversation(thread) } else if screen.caption != nil || screen.heading != nil || !screen.text.isEmpty || !screen.note.isEmpty || screen.image != nil { card }
            if !screen.controls.isEmpty || screen.aside != nil { bar }
            ForEach(screen.rows) { row($0) }
        }
        .padding(EdgeInsets(top: Layout.edge, leading: Layout.edge, bottom: Layout.bottom, trailing: Layout.edge))
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var card: some View {
        HStack(spacing: Layout.iconGap) {
            if let image = screen.image.flatMap(UIImage.init(data:)) {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFit()
                    .clipShape(.rect(cornerRadius: 16))
                    .frame(maxWidth: Layout.image.width, maxHeight: Layout.image.height)
                    .fixedSize(horizontal: false, vertical: true)
            }
            VStack(alignment: .leading, spacing: Layout.textGap) {
                if let caption = screen.caption { text(caption, .meta, dim: true) }
                if let heading = screen.heading { text(heading, .heading) }
                if !screen.text.isEmpty {
                    VStack(alignment: .leading, spacing: screen.lines ? 0 : Layout.textGap) {
                        ForEach(Array(screen.text.enumerated()), id: \.offset) { text($1) }
                    }
                }
                ForEach(Array(screen.note.enumerated()), id: \.offset) { text($1, .meta, dim: true) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.vertical, Layout.cardPadding.vertical)
        .padding(.horizontal, Layout.cardPadding.horizontal)
        .background(Self.surface, in: .rect(cornerRadius: 40, style: .continuous))
    }

    /// As tall as the display makes it, however little is said.
    private func conversation(_ thread: GlassesScreen.Thread) -> some View {
        VStack(alignment: .leading, spacing: Layout.gap) {
            HStack(spacing: Layout.iconGap) {
                line(thread.name, .meta).frame(maxWidth: .infinity, alignment: .leading)
                if let status = thread.status { line(status, .meta, dim: true).fixedSize() }
            }
            .padding(.vertical, Layout.namePadding)
            .padding(.horizontal, Layout.cardPadding.horizontal)
            .background(Self.surface, in: .rect(cornerRadius: 24, style: .continuous))
            ForEach(Array(thread.bubbles.enumerated()), id: \.offset) { bubble($1) }
        }
        .frame(height: Layout.name + Layout.bubbles, alignment: .top)
    }

    private func bubble(_ bubble: GlassesScreen.Thread.Bubble) -> some View {
        VStack(alignment: .leading, spacing: Layout.textGap) {
            ForEach(Array(bubble.paragraphs.enumerated()), id: \.offset) { _, paragraph in
                let dim = bubble.from == .status || paragraph.tone != .plain
                HStack(alignment: .top, spacing: 0) {
                    if let mark = paragraph.mark {
                        line(mark, dim: true)
                            .fixedSize()
                            .padding(.trailing, Layout.textGap)
                            .frame(width: paragraph.indent, alignment: .trailing)
                    }
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(Array(paragraph.lines.enumerated()), id: \.offset) { line($1, paragraph.style, dim: dim) }
                    }
                    .padding(.leading, paragraph.mark == nil ? paragraph.indent : 0)
                }
            }
        }
        .frame(maxWidth: bubble.from == .status ? nil : .infinity, alignment: .leading)
        .padding(.vertical, Layout.bubblePadding)
        .padding(.horizontal, Layout.cardPadding.horizontal)
        .background(Self.surface, in: .rect(cornerRadius: 28, style: .continuous))
        .padding(.leading, bubble.from == .you ? Layout.inset : 0)
    }

    /// One line, already cut to its width.
    private func line(_ words: String, _ style: GlassesText.Style = .body, dim: Bool = false) -> some View {
        Text(words)
            .font(.system(size: style.size, weight: style == .heading ? .bold : .regular))
            .lineLimit(1)
            .minimumScaleFactor(0.7)
            .frame(height: style.lineHeight)
            .foregroundStyle(.white.opacity(dim ? 0.7 : 1))
    }

    private var bar: some View {
        HStack(spacing: Layout.iconGap) {
            HStack(spacing: 8) {
                ForEach(screen.controls) { control in
                    let focused = control.id == screen.focused
                    Text(control.label)
                        .font(.system(size: focused ? 23 : 20, weight: focused ? .medium : .regular))
                        .padding(.horizontal, focused ? 32 : 26)
                        .frame(height: focused ? Layout.button : 72)
                        .background(focused ? Color(white: 0.32) : Self.surface, in: .capsule)
                        .overlay { if focused { Capsule().strokeBorder(.white.opacity(0.45), lineWidth: 2) } }
                }
            }
            if let aside = screen.aside { text(aside, .meta, dim: true) }
        }
        .foregroundStyle(.white)
        .frame(height: Layout.button)
    }

    private func row(_ row: GlassesScreen.Row) -> some View {
        HStack(spacing: Layout.iconGap) {
            switch row.lead {
            case .icon(let icon)?: Image(systemName: icon.symbol).font(.system(size: 26)).frame(width: Layout.icon)
            case .number(let number)?: text("\(number)", dim: true).fixedSize()
            case nil: EmptyView()
            }
            text(row.title, width: GlassesScreen.Row.titleWidth(detail: row.detail))
                .frame(maxWidth: .infinity, alignment: .leading)
            if let detail = row.detail { text(detail, .meta, dim: true).fixedSize() }
        }
        .foregroundStyle(.white)
        .padding(.vertical, Layout.rowPadding.vertical)
        .padding(.horizontal, Layout.rowPadding.horizontal)
        .background(Self.surface, in: .rect(cornerRadius: 34, style: .continuous))
    }

    /// Words broken where the display breaks them, whatever the phone's own font would do.
    private func text(_ words: String, _ style: GlassesText.Style = .body, width: Double? = nil, dim: Bool = false) -> some View {
        let width = width ?? (screen.image == nil ? Layout.text : Layout.textBesideImage)
        let lines = GlassesText.lines(words, style, width: width)
        return VStack(alignment: .leading, spacing: 0) {
            ForEach(Array((lines.isEmpty ? [" "] : lines).enumerated()), id: \.offset) { _, line in
                Text(line)
                    .font(.system(size: style.size, weight: style == .heading ? .bold : .regular))
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                    .frame(height: style.lineHeight)
            }
        }
        .foregroundStyle(.white.opacity(dim ? 0.7 : 1))
    }

    private static let surface = Color(white: 0.16)
}

private extension GlassesScreen.Icon {
    var symbol: String {
        switch self {
        case .needsYou: "bell.fill"
        case .working: "ellipsis"
        case .yes: "checkmark"
        case .no: "xmark"
        case .command: "chevron.left.forwardslash.chevron.right"
        }
    }
}

/// The chat's view of the glasses: one line under the title, opening to what their display shows now.
struct GlassesPane: View {
    let glasses: GlassesLink
    @AppStorage("glasses.preview.open") private var open = false

    var body: some View {
        if let screen = glasses.shown, glasses.status != .unavailable, glasses.hasDisplay {
            VStack(alignment: .leading, spacing: 8) {
                Button {
                    withAnimation(.smooth(duration: 0.3)) { open.toggle() }
                } label: {
                    HStack(spacing: 6) {
                        Circle()
                            .fill(glasses.status.isConnected ? Theme.success : Theme.tertiary)
                            .frame(width: 6, height: 6)
                        Text(glasses.status.isConnected ? "On your glasses" : "For your glasses")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(Theme.secondary)
                            .lineLimit(1)
                        if !open {
                            Text(screen.thread?.name ?? screen.heading ?? screen.caption ?? "Home")
                                .font(.caption)
                                .foregroundStyle(Theme.tertiary)
                                .lineLimit(1)
                        }
                        Spacer()
                        Image(systemName: open ? "chevron.up" : "chevron.down")
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(Theme.tertiary)
                    }
                    .contentShape(.rect)
                    // Chrome, like the title above it: the room is the chat's.
                    .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(open ? "Hide the glasses preview" : "Show the glasses preview")
                if open {
                    GlassesDisplay(screen: screen, maxHeight: 220)
                        .transition(.opacity.combined(with: .move(edge: .top)))
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .glassEffect(.regular, in: .rect(cornerRadius: 20, style: .continuous))
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
        }
    }
}

// MARK: - The sheet

/// The glasses' own place: their state, their display, and setting them up. One button fixes what's wrong.
struct GlassesSheet: View {
    let glasses: GlassesLink
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 28) {
                    header
                    if let screen = glasses.shown, glasses.status.isConnected, glasses.hasDisplay {
                        section("On the display now") { GlassesDisplay(screen: screen) }
                    }
                    if glasses.isSimulated {
                        // Trying it with Meta's mock glasses: what connecting real ones takes.
                        SetupGuide(title: "Your own glasses")
                    } else if !glasses.status.isConnected, glasses.status != .paused {
                        SetupGuide(title: "First time")
                    }
                    #if DEBUG || targetEnvironment(simulator)
                    if let layer = glasses as? GlassesLayer { DebugGlasses(layer: layer) }
                    #endif
                }
                .padding(20)
            }
            .background(Theme.ground)
            .navigationTitle("Glasses")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .presentationDetents([.large])
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 14) {
                Image(systemName: "eyeglasses")
                    .font(.system(size: 26, weight: .semibold))
                    .foregroundStyle(glasses.status.isConnected ? Theme.label : Theme.secondary)
                    .frame(width: 56, height: 56)
                    .background(Theme.cell, in: .circle)
                VStack(alignment: .leading, spacing: 3) {
                    Text(title)
                        .font(.title3.weight(.semibold))
                        .foregroundStyle(Theme.label)
                    Text(detail)
                        .font(.subheadline)
                        .foregroundStyle(Theme.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            if let action {
                Button(action) { Task { await glasses.connect() } }
                    .buttonStyle(Filled())
            } else if !glasses.status.isConnected, glasses.status != .unavailable {
                ProgressView()
                    .frame(maxWidth: .infinity)
            }
        }
    }

    private var title: String {
        switch glasses.status {
        case .unavailable: "Phone only"
        case .disconnected: "Not connected"
        case .registering: "Waiting for Meta AI"
        case .searching: "Finding your glasses"
        case .connecting: "Starting session"
        case .paused: "Session paused"
        case .connected(let name, _): glasses.isSimulated ? "Simulated glasses" : name
        case .needsSetup: "Needs setup"
        }
    }

    private var detail: String {
        switch glasses.status {
        case .unavailable: return "Replies are spoken on the phone."
        case .disconnected: return glasses.isSimulated ? "Meta's mock Ray-Ban Display, for trying without glasses." : "Put your glasses on, then connect."
        case .registering: return "Approve Glasses in Meta AI, then return here. This build needs Developer Mode."
        case .searching: return "Meta AI approved Glasses. Put your glasses on and check that Bluetooth is on."
        case .connecting: return "Your glasses are in range. Keep them on while the session starts."
        case .paused: return "Put your glasses on and resume when you’re ready."
        case .connected(_, let battery):
            let charge = battery.map { "\($0)% charged. " } ?? ""
            return charge + (glasses.hasDisplay ? "Swipe to move, pinch to press what's highlighted." : "Pinch to talk, pinch again to confirm.")
        case .needsSetup(let reason): return reason
        }
    }

    private var action: String? {
        switch glasses.status {
        case .disconnected: "Connect"
        case .needsSetup: "Try Again"
        case .paused: "Resume"
        case .registering, .searching, .connecting, .connected, .unavailable: nil
        }
    }

    private func section(_ title: String, @ViewBuilder content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title)
                .font(.footnote.weight(.semibold))
                .foregroundStyle(Theme.secondary)
            content()
        }
    }
}

/// The first time: what Meta asks before an app reaches the glasses, in three steps.
private struct SetupGuide: View {
    let title: String

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(title)
                .font(.footnote.weight(.semibold))
                .foregroundStyle(Theme.secondary)
                .padding(.bottom, 10)
            VStack(alignment: .leading, spacing: 18) {
                step(1, "Turn on developer mode", "In Meta AI, open Settings › App Info and tap App version five times. Turn on Developer Mode.")
                step(2, "Add the toolkit to your glasses", "With your glasses on, Meta AI offers to install Device Access Toolkit. Accept, and accept the Wi‑Fi prompt.")
                step(3, "Connect and approve", "Tap Connect, then approve Glasses in Meta AI. Camera access is requested when you take a photo.")
            }
            .padding(18)
            .background(Theme.cell, in: .rect(cornerRadius: 22, style: .continuous))
            Text("Developer Mode requires a verified developer account and a designated test account in Meta AI. Only one app can register at a time.")
                .font(.footnote)
                .foregroundStyle(Theme.tertiary)
                .padding(.top, 10)
                .padding(.horizontal, 4)
        }
    }

    private func step(_ number: Int, _ title: String, _ detail: String) -> some View {
        HStack(alignment: .top, spacing: 14) {
            Text("\(number)")
                .font(.subheadline.weight(.bold))
                .monospacedDigit()
                .foregroundStyle(Theme.onAccent)
                .frame(width: 26, height: 26)
                .background(Theme.accent, in: .circle)
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.body.weight(.semibold))
                    .foregroundStyle(Theme.label)
                Text(detail)
                    .font(.subheadline)
                    .foregroundStyle(Theme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

#if DEBUG || targetEnvironment(simulator)
/// For trying without glasses: Meta's mock glasses, their display as the SDK draws it, and a Neural Band.
private struct DebugGlasses: View {
    let layer: GlassesLayer
    @Environment(AppModel.self) private var model
    @State private var said = "tell inventory hello"

    private var title: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("Simulated glasses")
            Text("Meta's mock Ray-Ban Display").font(.footnote).foregroundStyle(Theme.secondary)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Developer")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(Theme.secondary)
            VStack(alignment: .leading, spacing: 14) {
                if GlassesLayer.canUseReal {
                    Toggle(isOn: Binding(get: { layer.isSimulated }, set: { on in Task { await layer.useSimulated(on) } })) {
                        title
                    }
                } else {
                    // A simulator has no Bluetooth: its glasses are always Meta's mock ones.
                    title
                }
                if layer.isSimulated, layer.status.isConnected {
                    Divider()
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Neural Band").font(.footnote).foregroundStyle(Theme.secondary)
                        ScrollView(.horizontal) {
                            HStack(spacing: 8) {
                                Button("Pinch") { layer.simulatePinch() }
                                    .buttonStyle(.borderedProminent)
                                    .foregroundStyle(Theme.onAccent)
                                ForEach(layer.shown?.controls ?? []) { control in
                                    Button(control.label) { layer.press(control.id) }
                                    .buttonStyle(.bordered)
                                }
                                ForEach(layer.shown?.rows ?? []) { row in
                                    Button(row.title) { layer.press(row.id) }
                                        .buttonStyle(.bordered)
                                }
                            }
                        }
                        .scrollIndicators(.hidden)
                    }
                }
                Divider()
                HStack {
                    TextField("Say…", text: $said)
                        .textInputAutocapitalization(.never)
                    Button("Say") { model.handsFree.simulate(said) }
                        .buttonStyle(.bordered)
                        .disabled(said.isEmpty || model.workspace == nil)
                }
                if layer.isSimulated, layer.status.isConnected {
                    Divider()
                    Text("Meta's simulator display").font(.footnote).foregroundStyle(Theme.secondary)
                    // Made once, when it first shows: the SDK draws into the newest preview it made.
                    SDKView { layer.simulatorDisplay() ?? UIView() }
                        .aspectRatio(1, contentMode: .fit)
                        .clipShape(.rect(cornerRadius: 16, style: .continuous))
                        // Looking only: the buttons above press it, and the sheet keeps scrolling over it.
                        .allowsHitTesting(false)
                        // The SDK draws only what is sent once its preview is up: the screen on the display now, again.
                        .task {
                            try? await Task.sleep(for: .milliseconds(300))
                            layer.reopen()
                        }
                }
            }
            .padding(16)
            .background(Theme.cell, in: .rect(cornerRadius: 22, style: .continuous))
        }
    }
}

private struct SDKView: UIViewRepresentable {
    let make: () -> UIView
    func makeUIView(context: Context) -> UIView { make() }
    func updateUIView(_ uiView: UIView, context: Context) {}
}
#endif
