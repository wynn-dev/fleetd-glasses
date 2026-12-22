import AVFoundation
import FleetdKit
import SwiftUI
import VisionKit

/// The first screen: pair this iPhone with a workspace by its QR code, a pasted link, or the code typed by hand.
struct PairingView: View {
    @Environment(AppModel.self) private var model
    @State private var scanning = false
    @State private var typing = false

    private var canScan: Bool { DataScannerViewController.isSupported }
    private var busy: Bool { if case .pairing = model.pairing { true } else { false } }

    private var content: some View {
        VStack(alignment: .leading, spacing: 0) {
            Spacer(minLength: 40)
            Mark()
                .padding(.bottom, 28)
            Text("Your bots,\nhands-free.")
                .font(.system(size: 40, weight: .bold, design: .default))
                .tracking(-0.6)
                .foregroundStyle(Theme.label)
                .padding(.bottom, 14)
            VStack(alignment: .leading, spacing: 12) {
                Text("On fleetd cloud, choose **Open on your phone** in the desktop or web app. Scan the QR code here.")
                Text("Self-hosted? Run **fleetd pair** on your computer, then scan the code.")
            }
            .font(.body)
            .foregroundStyle(Theme.secondary)
            .fixedSize(horizontal: false, vertical: true)
            status
                .padding(.top, 24)
            Spacer(minLength: 32)
            actions
        }
        .padding(.horizontal, 28)
        .padding(.bottom, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    var body: some View {
        ViewThatFits(in: .vertical) {
            content
            ScrollView { content }
        }
        .background(Theme.thread)
        .sheet(isPresented: $scanning) {
            ScanSheet(found: { text in
                scanning = false
                take(text)
            }, close: { scanning = false })
        }
        .sheet(isPresented: $typing) {
            TypedCodeSheet()
                .presentationDetents([.medium, .large])
        }
        .sensoryFeedback(.error, trigger: model.pairing) { _, new in if case .failed = new { true } else { false } }
    }

    @ViewBuilder private var status: some View {
        switch model.pairing {
        case .pairing(let hub):
            HStack(spacing: 10) {
                ProgressView()
                Text("Pairing with \(hub)…")
                    .font(.subheadline)
                    .foregroundStyle(Theme.secondary)
            }
            .transition(.opacity)
        case .failed(let failure):
            Problem(message: failure.message, fix: failure.fix)
                .transition(.opacity.combined(with: .move(edge: .bottom)))
        case .idle:
            EmptyView()
        }
    }

    private var actions: some View {
        VStack(spacing: 12) {
            if canScan {
                Button {
                    model.pairing = .idle
                    scanning = true
                } label: {
                    Label("Scan Code", systemImage: "qrcode.viewfinder")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(Filled())
            }
            Button {
                take(UIPasteboard.general.string ?? "")
            } label: {
                Label("Paste Pairing Link", systemImage: "doc.on.clipboard")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(Filled(soft: canScan))
            Button("Enter Code Manually") {
                model.pairing = .idle
                typing = true
            }
            .font(.body.weight(.medium))
            .foregroundStyle(Theme.label)
            .frame(maxWidth: .infinity, minHeight: 44)
        }
        .disabled(busy)
    }

    /// A scanned or pasted text: a pairing link pairs; a code alone opens the typed form with it filled.
    private func take(_ text: String) {
        switch PairLink.pasted(text) {
        case .failure(let failure):
            model.pairing = .failed(failure)
        case .success(.link(let link)):
            Task { await model.pair(link) }
        case .success(.code(let code)):
            model.pairing = .idle
            TypedCodeSheet.prefill = code
            typing = true
        }
    }
}

/// The app's mark: two lenses, drawn plainly.
private struct Mark: View {
    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(Theme.accent)
            Image(systemName: "eyeglasses")
                .font(.system(size: 28, weight: .medium))
                .foregroundStyle(Theme.onAccent)
        }
        .frame(width: 60, height: 60)
        .accessibilityHidden(true)
    }
}

/// What went wrong, and what to do.
struct Problem: View {
    let message: String
    let fix: String?

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: "exclamationmark.circle.fill")
                .foregroundStyle(Theme.danger)
            VStack(alignment: .leading, spacing: 4) {
                Text(message)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Theme.label)
                if let fix {
                    Text(LocalizedStringKey(fix))
                        .font(.subheadline)
                        .foregroundStyle(Theme.secondary)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.danger.opacity(0.08), in: .rect(cornerRadius: 14, style: .continuous))
    }
}

/// The accent-filled capsule: the screen's one main action.
struct Filled: ButtonStyle {
    /// A second action beside the main one: the accent faintly, not filled.
    var soft = false
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.body.weight(.semibold))
            .foregroundStyle(soft ? Theme.label : Theme.onAccent)
            .padding(.vertical, 15)
            .padding(.horizontal, 20)
            .background((soft ? Theme.accentSoft : Theme.accent).opacity(enabled ? 1 : 0.35), in: .capsule)
            .opacity(configuration.isPressed ? 0.75 : 1)
            .scaleEffect(configuration.isPressed ? 0.98 : 1)
            .animation(.snappy(duration: 0.15), value: configuration.isPressed)
    }
}

/// The workspace's address and code, typed.
private struct TypedCodeSheet: View {
    /// A code found on the clipboard alone, to start from.
    @MainActor static var prefill: String?

    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var address = ""
    @State private var code = ""
    @FocusState private var field: Field?

    private enum Field { case address, code }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("devbox:4790", text: $address)
                        .keyboardType(.URL)
                        .textContentType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .focused($field, equals: .address)
                        .submitLabel(.next)
                        .onSubmit { field = .code }
                } header: {
                    Text("Workspace address")
                } footer: {
                    Text("The address `fleetd pair` prints, like http://devbox:4790.")
                }
                Section {
                    TextField("ABCD-2345", text: $code)
                        .font(.body.monospaced())
                        .textInputAutocapitalization(.characters)
                        .autocorrectionDisabled()
                        .focused($field, equals: .code)
                        .submitLabel(.go)
                        .onSubmit(submit)
                } header: {
                    Text("Pairing code")
                } footer: {
                    Text("A code works once, for 15 minutes.")
                }
                if case .failed(let failure) = model.pairing {
                    Section {
                        Problem(message: failure.message, fix: failure.fix)
                            .listRowInsets(EdgeInsets())
                            .listRowBackground(Color.clear)
                    }
                }
            }
            .navigationTitle("Enter Code")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", role: .cancel) { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    if case .pairing = model.pairing {
                        ProgressView()
                    } else {
                        Button("Pair", action: submit)
                            .disabled(address.trimmingCharacters(in: .whitespaces).isEmpty || code.trimmingCharacters(in: .whitespaces).isEmpty)
                    }
                }
            }
            .onAppear {
                if let prefill = Self.prefill {
                    code = prefill
                    Self.prefill = nil
                }
                field = address.isEmpty ? .address : .code
            }
        }
    }

    private func submit() {
        Task {
            await model.pair(.workspace(hub: address, code: code))
            if model.workspace != nil { dismiss() }
        }
    }
}

/// The camera, reading QR codes until one is a fleetd pairing link; without camera access, the way to it and to the
/// other ways in.
private struct ScanSheet: View {
    let found: (String) -> Void
    let close: () -> Void
    @State private var problem: String?
    /// Whether the camera can be read: nil while asking.
    @State private var camera: Bool?

    var body: some View {
        ZStack(alignment: .bottom) {
            switch camera {
            case true?:
                Scanner(read: { text in
                    if PairLink.isPairLink(text) {
                        found(text)
                    } else {
                        problem = "That isn't a fleetd pairing code."
                    }
                }, unavailable: { camera = false })
                .ignoresSafeArea()
                Text(problem ?? "Point the camera at the QR code your workspace shows.")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.white)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 18)
                    .padding(.vertical, 12)
                    .glassEffect(.regular.tint(.black.opacity(0.3)), in: .capsule)
                    .padding(.bottom, 40)
                    .padding(.horizontal, 24)
            case false?:
                noCamera
            case nil:
                Color.clear
            }
        }
        .background(.black)
        .task { camera = await Self.cameraAllowed() }
    }

    private var noCamera: some View {
        VStack(alignment: .leading, spacing: 14) {
            Image(systemName: "camera.fill")
                .font(.title2)
                .foregroundStyle(.white.opacity(0.6))
            Text("The camera is off for this app")
                .font(.title3.weight(.semibold))
                .foregroundStyle(.white)
            Text("Turn on Camera for fleetd Glasses in Settings to scan the code, or paste the pairing link or enter the code instead.")
                .font(.body)
                .foregroundStyle(.white.opacity(0.7))
                .fixedSize(horizontal: false, vertical: true)
            VStack(spacing: 10) {
                Button {
                    if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
                } label: {
                    Text("Open Settings").frame(maxWidth: .infinity)
                }
                .buttonStyle(Option(primary: true))
                Button(action: close) {
                    Text("Paste or Enter Code").frame(maxWidth: .infinity)
                }
                .buttonStyle(Option(primary: false))
            }
            .padding(.top, 10)
        }
        .padding(28)
        .frame(maxHeight: .infinity, alignment: .center)
        .environment(\.colorScheme, .dark)
    }

    /// Asks for the camera the first time; false once it was refused, or the scanner can't run here.
    private static func cameraAllowed() async -> Bool {
        var status = AVCaptureDevice.authorizationStatus(for: .video)
        if status == .notDetermined {
            status = await AVCaptureDevice.requestAccess(for: .video) ? .authorized : .denied
        }
        return status == .authorized && DataScannerViewController.isAvailable
    }
}

private struct Scanner: UIViewControllerRepresentable {
    let read: (String) -> Void
    /// The camera stopped or couldn't start (access taken away, in use elsewhere).
    let unavailable: () -> Void

    func makeUIViewController(context: Context) -> DataScannerViewController {
        let scanner = DataScannerViewController(recognizedDataTypes: [.barcode(symbologies: [.qr])], qualityLevel: .balanced, isHighlightingEnabled: true)
        scanner.delegate = context.coordinator
        do {
            try scanner.startScanning()
        } catch {
            Task { @MainActor in unavailable() }
        }
        return scanner
    }

    func updateUIViewController(_ controller: DataScannerViewController, context: Context) {}

    func makeCoordinator() -> Coordinator { Coordinator(read: read, unavailable: unavailable) }

    final class Coordinator: NSObject, DataScannerViewControllerDelegate {
        let read: (String) -> Void
        let unavailable: () -> Void
        private var last: String?

        init(read: @escaping (String) -> Void, unavailable: @escaping () -> Void) {
            self.read = read
            self.unavailable = unavailable
        }

        func dataScanner(_ dataScanner: DataScannerViewController, becameUnavailableWithError error: DataScannerViewController.ScanningUnavailable) {
            unavailable()
        }

        func dataScanner(_ dataScanner: DataScannerViewController, didAdd addedItems: [RecognizedItem], allItems: [RecognizedItem]) {
            for item in addedItems {
                guard case .barcode(let code) = item, let text = code.payloadStringValue, text != last else { continue }
                last = text
                read(text)
                return
            }
        }
    }
}
