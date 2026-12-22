import FleetdKit
import SwiftUI

/// The workspace's bots, the ones waiting on the person first.
struct BotsView: View {
    let workspace: Workspace
    @Environment(AppModel.self) private var model
    @State private var confirmingUnpair = false

    private var waiting: [Bot] { workspace.bots.filter { $0.activity == .needsYou } }
    private var others: [Bot] { workspace.bots.filter { $0.activity != .needsYou } }

    var body: some View {
        Group {
            if case .refused(let message) = workspace.phase {
                ContentUnavailableView {
                    Label("Pair Again", systemImage: "key.slash")
                } description: {
                    Text(message)
                } actions: {
                    Button("Pair Again") { model.unpair() }
                        .buttonStyle(Filled())
                }
            } else if !workspace.loaded {
                VStack(spacing: 12) {
                    ProgressView()
                    Text(workspace.phase == .connecting ? "Connecting to \(workspace.paired.hubName)…" : phaseLine ?? "")
                        .font(.subheadline)
                        .foregroundStyle(Theme.secondary)
                        .multilineTextAlignment(.center)
                }
                .padding(.horizontal, 40)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if workspace.bots.isEmpty {
                ContentUnavailableView("No Bots Yet", systemImage: "square.stack", description: Text("Make a bot in the fleetd desktop app and it shows here."))
            } else {
                list
            }
        }
        .background(Theme.ground)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if workspace.loaded, !workspace.bots.isEmpty {
                VStack(spacing: 12) {
                    HandsFreePanel(handsFree: model.handsFree, glassesConnected: model.glasses.status.isConnected)
                        .padding(.horizontal, 12)
                    TalkButton(handsFree: model.handsFree, available: model.voice.isAvailable)
                }
                .padding(.top, 28)
                .padding(.bottom, 8)
                .frame(maxWidth: .infinity)
                // The list fades out under the button instead of running into it.
                .background {
                    LinearGradient(stops: [.init(color: Theme.ground.opacity(0), location: 0), .init(color: Theme.ground, location: 0.45)], startPoint: .top, endPoint: .bottom)
                        .ignoresSafeArea(edges: .bottom)
                        .allowsHitTesting(false)
                }
            }
        }
        .navigationTitle(workspace.paired.hubName)
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                GlassesChip(glasses: model.glasses)
            }
            .sharedBackgroundVisibility(.hidden)
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Section(workspace.paired.hub) {
                        Button("Disconnect", systemImage: "rectangle.portrait.and.arrow.right", role: .destructive) { confirmingUnpair = true }
                    }
                } label: {
                    Label("Workspace", systemImage: "ellipsis")
                }
            }
        }
        .confirmationDialog("Disconnect from \(workspace.paired.hubName)?", isPresented: $confirmingUnpair, titleVisibility: .visible) {
            Button("Disconnect", role: .destructive) { model.unpair() }
        } message: {
            if workspace.paired.cloud == true {
                Text("This iPhone forgets your fleetd cloud keys. Scan a new code to sign in again.")
            } else {
                Text("This iPhone forgets the workspace's key. Pair again with a new code to come back.")
            }
        }
    }

    /// Why the bots may be out of date, while they are.
    private var phaseLine: String? {
        switch workspace.phase {
        case .retrying(let reason): "\(reason). Reconnecting…"
        case .connecting: "Reconnecting…"
        case .stopped: "Disconnected"
        case .live, .refused: nil
        }
    }

    private var list: some View {
        List {
            if let phaseLine {
                Label(phaseLine, systemImage: "wifi.exclamationmark")
                    .font(.footnote.weight(.medium))
                    .foregroundStyle(Theme.secondary)
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
            }
            if !waiting.isEmpty {
                Section {
                    ForEach(waiting) { row($0) }
                } header: {
                    SectionTitle("Waiting on you")
                }
            }
            Section {
                ForEach(others) { row($0) }
            } header: {
                if !waiting.isEmpty { SectionTitle("Bots") }
            }
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .animation(.smooth, value: workspace.bots.map(\.id))
    }

    private func row(_ bot: Bot) -> some View {
        NavigationLink(value: bot.ref) {
            BotRow(bot: bot)
        }
        .listRowBackground(Theme.cell)
        .listRowInsets(EdgeInsets(top: 12, leading: 16, bottom: 12, trailing: 16))
        .alignmentGuide(.listRowSeparatorLeading) { _ in 60 }
    }
}

private struct SectionTitle: View {
    let text: String
    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text)
            .font(.footnote.weight(.semibold))
            .foregroundStyle(Theme.secondary)
            .textCase(nil)
    }
}

struct BotRow: View {
    let bot: Bot

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            BotAvatar(title: bot.title, color: bot.color, size: 44)
            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(bot.title)
                        .font(.body.weight(.semibold))
                        .foregroundStyle(Theme.label)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    if let date = bot.lastActive {
                        Text(Ago.short(date))
                            .font(.footnote)
                            .monospacedDigit()
                            .foregroundStyle(Theme.tertiary)
                    }
                }
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(bot.statusLine ?? placeholder)
                        .font(.subheadline)
                        .foregroundStyle(Theme.secondary)
                        .lineLimit(2)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    ActivityMark(activity: bot.activity)
                }
            }
        }
        .accessibilityElement(children: .combine)
    }

    private var placeholder: String {
        switch bot.activity {
        case .needsYou: bot.chat?.openItems?.contains { $0.kind == "command_approval" } == true ? "An approval is waiting" : "A question is waiting"
        case .working: "Working…"
        case .asleep: "Asleep: a message wakes it"
        case .idle: "No news"
        }
    }
}

/// A bot's state at a glance: its lead at work, or its computer asleep.
struct ActivityMark: View {
    let activity: Bot.Activity

    var body: some View {
        switch activity {
        case .needsYou:
            // Its section says so.
            EmptyView()
        case .working:
            Image(systemName: "ellipsis")
                .font(.footnote.weight(.bold))
                .foregroundStyle(Theme.secondary)
                .symbolEffect(.variableColor.iterative, options: .repeat(.continuous))
                .accessibilityLabel("Working")
        case .asleep:
            Image(systemName: "moon.zzz")
                .font(.footnote)
                .foregroundStyle(Theme.tertiary)
                .accessibilityLabel("Asleep")
        case .idle:
            EmptyView()
        }
    }
}

struct BotAvatar: View {
    let title: String
    let color: String?
    let size: CGFloat

    var body: some View {
        let tint = Theme.tint(color, title: title)
        Text(initial)
            .font(.system(size: size * 0.42, weight: .semibold, design: .rounded))
            .foregroundStyle(tint)
            .frame(width: size, height: size)
            .background(tint.opacity(0.14), in: .circle)
            .accessibilityHidden(true)
    }

    private var initial: String {
        title.first(where: { $0.isLetter || $0.isNumber }).map { String($0).uppercased() } ?? "•"
    }
}

enum Ago {
    /// `now`, `4m`, `2h`, `Mon`, `12 Dec`: how long ago, in a glance.
    static func short(_ date: Date, now: Date = .now) -> String {
        let seconds = now.timeIntervalSince(date)
        if seconds < 60 { return "now" }
        if seconds < 3600 { return "\(Int(seconds / 60))m" }
        if Calendar.current.isDateInToday(date) { return "\(Int(seconds / 3600))h" }
        if seconds < 6 * 86400 { return date.formatted(.dateTime.weekday(.abbreviated)) }
        return date.formatted(.dateTime.day().month(.abbreviated))
    }
}
