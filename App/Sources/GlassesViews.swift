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

/// Exactly what the glasses' display shows, drawn on the phone: the same card, title, words, thumbnail and buttons,
/// light on black as the lens draws them.
struct GlassesDisplay: View {
    let card: GlassesCard
    var compact = false

    var body: some View {
        VStack(alignment: .leading, spacing: compact ? 6 : 10) {
            HStack(alignment: .top, spacing: 10) {
                VStack(alignment: .leading, spacing: compact ? 3 : 6) {
                    Text(card.title)
                        .font(.system(compact ? .subheadline : .headline, design: .rounded).weight(.semibold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                    Text(card.body)
                        .font(.system(compact ? .footnote : .subheadline, design: .rounded))
                        .foregroundStyle(.white.opacity(0.78))
                        .lineLimit(compact ? 2 : 6)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
                if let data = card.image, let image = UIImage(data: data) {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFill()
                        .frame(width: compact ? 40 : 64, height: compact ? 40 : 64)
                        .clipShape(.rect(cornerRadius: 10, style: .continuous))
                }
            }
            if !card.options.isEmpty {
                HStack(spacing: 6) {
                    ForEach(Array(card.options.enumerated()), id: \.offset) { index, option in
                        Text(option)
                            .font(.system(compact ? .caption : .footnote, design: .rounded).weight(.semibold))
                            .lineLimit(1)
                            .foregroundStyle(index == 0 ? Color.black : .white.opacity(0.9))
                            .padding(.horizontal, compact ? 10 : 14)
                            .padding(.vertical, compact ? 5 : 7)
                            .background(index == 0 ? Color.white.opacity(0.92) : Color.white.opacity(0.14), in: .capsule)
                    }
                }
            }
        }
        .padding(compact ? 12 : 18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(white: 0.04), in: .rect(cornerRadius: compact ? 18 : 24, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: compact ? 18 : 24, style: .continuous).strokeBorder(.white.opacity(0.10), lineWidth: 1))
        .environment(\.colorScheme, .dark)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("On your glasses: \(card.title). \(card.body)")
    }
}

/// The chat's view of the glasses: what their display shows now, under the title, folding to one line.
struct GlassesPane: View {
    let glasses: GlassesLink
    @AppStorage("glasses.pane.open") private var open = true

    var body: some View {
        if let card = glasses.shown, glasses.status != .unavailable {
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
                        if !open {
                            Text(card.title == "Listening" ? card.body : card.title)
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
                }
                .buttonStyle(.plain)
                .accessibilityLabel(open ? "Hide the glasses preview" : "Show the glasses preview")
                if open {
                    GlassesDisplay(card: card, compact: true)
                        .transition(.opacity.combined(with: .move(edge: .top)))
                        .animation(.smooth(duration: 0.25), value: card)
                }
            }
            .padding(.horizontal, 14)
            .padding(.top, 6)
            .padding(.bottom, 10)
            // Opaque up through the bar above it, with a short fade below it: the chat slides under the preview
            // instead of showing through it, or blurred behind the title and the glasses chip.
            .background(alignment: .bottom) {
                Theme.thread
                    .ignoresSafeArea(edges: .top)
                    .overlay(alignment: .bottom) {
                        LinearGradient(colors: [Theme.thread, Theme.thread.opacity(0)], startPoint: .top, endPoint: .bottom)
                            .frame(height: 14)
                            .offset(y: 14)
                            .allowsHitTesting(false)
                    }
            }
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
                    if let card = glasses.shown, glasses.status.isConnected {
                        section("On the display now") { GlassesDisplay(card: card) }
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
            let charge = battery.map { "\($0)% charged · " } ?? ""
            return "\(charge)Pinch to talk, pinch again to confirm."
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
                                ForEach(Array((layer.shown?.options ?? []).enumerated()), id: \.offset) { index, option in
                                    Button(option) { layer.press(index) }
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
                        // The SDK draws only what is sent once its preview is up: the card on the display now, again.
                        .task {
                            try? await Task.sleep(for: .milliseconds(300))
                            if let card = layer.shown { layer.show(card) }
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
