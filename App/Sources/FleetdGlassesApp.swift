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
                    // The tests connect the simulated glasses themselves: there is one pair.
                    guard ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil else { return }
                    // Simulated glasses, or real ones set up before, connect by themselves.
                    if model.glasses.isSimulated || GlassesLayer.wasSetUp { await model.glasses.connect() }
                }
                .onChange(of: scenePhase) { _, phase in
                    if phase == .active { model.wake() } else if phase == .background { model.rest() }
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
        .task(id: model.workspace?.phase == .live) { await model.watchLink() }
    }
}
