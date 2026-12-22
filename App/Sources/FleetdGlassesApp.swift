import FleetdKit
import SwiftUI

@main
struct FleetdGlassesApp: App {
    // The glasses (GlassesKit: Meta's on an iPhone, Meta's mock ones on a simulator) and the voice (VoiceKit), behind
    // the seams AppModel takes.
    @State private var model: AppModel = {
        let glasses = GlassesLayer()
        let voice = VoiceLayer { if case .connected(let name, _) = glasses.status { name } else { nil } }
        return AppModel(glasses: glasses, voice: voice)
    }()
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(model)
                .onOpenURL { model.open($0) }
                .task {
                    // Simulated glasses, or real ones set up before, connect by themselves.
                    if model.glasses.isSimulated || GlassesLayer.wasSetUp { await model.glasses.connect() }
                }
                .onChange(of: scenePhase) { _, phase in
                    if phase == .active { model.wake() }
                }
        }
    }
}

struct RootView: View {
    @Environment(AppModel.self) private var model

    /// A hub's address without its scheme, as the question names it.
    private static func host(_ hub: String) -> String {
        hub.replacingOccurrences(of: "https://", with: "").replacingOccurrences(of: "http://", with: "")
    }

    var body: some View {
        @Bindable var model = model
        Group {
            if let workspace = model.workspace {
                NavigationStack(path: $model.path) {
                    BotsView(workspace: workspace)
                        .navigationDestination(for: ProjectRef.self) { ref in
                            ChatView(workspace: workspace, ref: ref)
                        }
                }
            } else {
                PairingView()
            }
        }
        .tint(Theme.accent)
        .animation(.smooth, value: model.workspace == nil)
        .alert(
            model.pendingLink.map { "Connect to \(Self.host($0.hub))?" } ?? "",
            isPresented: Binding(get: { model.pendingLink != nil }, set: { if !$0 { model.pendingLink = nil } }),
            presenting: model.pendingLink
        ) { link in
            Button("Connect") { model.confirm(link) }
            Button("Cancel", role: .cancel) { model.pendingLink = nil }
        } message: { link in
            if let current = model.workspace?.paired.hubName {
                Text("This iPhone is paired with \(current). Connecting to the workspace at \(link.hub) replaces it, once that pairs. Connect only to a workspace you or your team run.")
            } else {
                Text("This iPhone pairs with the workspace at \(link.hub): what you say and send goes to it. Connect only to a workspace you or your team run.")
            }
        }
        // A new pairing that failed while paired: the workspace paired before stays.
        .alert(
            "Couldn't connect",
            isPresented: Binding(get: { model.workspace != nil && model.pairFailure != nil }, set: { if !$0 { model.pairing = .idle } }),
            presenting: model.pairFailure
        ) { _ in
            Button("OK", role: .cancel) { model.pairing = .idle }
        } message: { failure in
            // An alert shows text plainly: the fix's code marks go.
            Text([failure.message, failure.fix].compactMap { $0 }.joined(separator: "\n\n").replacingOccurrences(of: "`", with: ""))
        }
    }
}
