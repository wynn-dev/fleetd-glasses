import FleetdKit
import SwiftUI

@main
struct FleetdGlassesApp: App {
    // The glasses and voice layers plug in here: `AppModel(glasses: …, voice: …)`.
    @State private var model = AppModel()
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(model)
                .onOpenURL { model.open($0) }
                .onChange(of: scenePhase) { _, phase in
                    if phase == .active { model.wake() }
                }
        }
    }
}

struct RootView: View {
    @Environment(AppModel.self) private var model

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
            "Pair with another workspace?",
            isPresented: Binding(get: { model.pendingLink != nil }, set: { if !$0 { model.pendingLink = nil } }),
            presenting: model.pendingLink
        ) { _ in
            Button("Pair") { model.confirmPendingLink() }
            Button("Cancel", role: .cancel) { model.pendingLink = nil }
        } message: { link in
            Text("This iPhone is paired with \(model.workspace?.paired.hubName ?? "a workspace"). Pairing with \(link.hub) replaces it.")
        }
    }
}
