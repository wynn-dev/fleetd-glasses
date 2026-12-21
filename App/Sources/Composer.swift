import FleetdKit
import PhotosUI
import SwiftUI

/// Writing to a lead: words, a photo (from the glasses or the library), or the mic for a spoken message.
struct Composer: View {
    let workspace: Workspace
    let ref: ProjectRef
    let botTitle: String
    /// The lead's newest message asks something to answer in words.
    var asked = false
    @Environment(AppModel.self) private var model
    @State private var text = ""
    @State private var photo: Photo?
    @State private var picked: PhotosPickerItem?
    @State private var picking = false
    @State private var listening = false
    @State private var problem: String?
    @State private var sent = 0
    /// The chat's: while writing, the ask tray folds to one line.
    var focused: FocusState<Bool>.Binding

    private var trimmed: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var canSend: Bool { !trimmed.isEmpty || photo != nil }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let problem {
                Text(problem)
                    .font(.footnote)
                    .foregroundStyle(Theme.danger)
                    .padding(.horizontal, 20)
            }
            if let photo, let image = UIImage(data: photo.data) {
                Attached(image: image) { self.photo = nil }
                    .padding(.horizontal, 16)
            }
            HStack(alignment: .bottom, spacing: 8) {
                attach
                HStack(alignment: .bottom, spacing: 4) {
                    TextField(listening ? "Listening…" : asked ? "Answer \(botTitle)" : "Message \(botTitle)", text: $text, axis: .vertical)
                        .lineLimit(1...6)
                        .focused(focused)
                        .padding(.leading, 16)
                        .padding(.vertical, 11)
                        .disabled(listening)
                    action
                        .padding(4)
                }
                .glassEffect(.regular, in: .rect(cornerRadius: 22, style: .continuous))
            }
            .padding(.horizontal, 12)
            .padding(.bottom, 8)
        }
        .photosPicker(isPresented: $picking, selection: $picked, matching: .images)
        .onChange(of: picked) { _, item in
            guard let item else { return }
            picked = nil
            Task { await take(item) }
        }
        .sensoryFeedback(.impact(weight: .light), trigger: sent)
    }

    private var attach: some View {
        Menu {
            Button("Photo from Glasses", systemImage: "eyeglasses") { Task { await glassesPhoto() } }
                .disabled(!model.glasses.status.isConnected)
            Button("Photo Library", systemImage: "photo.on.rectangle") { picking = true }
        } label: {
            Image(systemName: "plus")
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(Theme.label)
                .frame(width: 44, height: 44)
                .glassEffect(.regular.interactive(), in: .circle)
        }
        .accessibilityLabel("Add a photo")
    }

    @ViewBuilder private var action: some View {
        if canSend {
            Button(action: send) {
                Image(systemName: "arrow.up")
                    .font(.system(size: 16, weight: .bold))
                    .foregroundStyle(Theme.onAccent)
                    .frame(width: 34, height: 34)
                    .background(Theme.accent, in: .circle)
            }
            .accessibilityLabel("Send")
            .transition(.scale.combined(with: .opacity))
        } else {
            Button(action: toggleListening) {
                Image(systemName: listening ? "stop.fill" : "mic.fill")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(listening ? Theme.onAccent : Theme.label)
                    .frame(width: 34, height: 34)
                    .background(listening ? Theme.danger : .clear, in: .circle)
                    .symbolEffect(.pulse, isActive: listening)
            }
            .opacity(model.voice.isAvailable ? 1 : 0.35)
            .disabled(!model.voice.isAvailable)
            .accessibilityLabel(listening ? "Stop listening" : "Speak a message")
            .transition(.scale.combined(with: .opacity))
        }
    }

    private func send() {
        guard canSend else { return }
        let words = trimmed
        let photo = photo
        text = ""
        self.photo = nil
        problem = nil
        sent += 1
        Task { await workspace.send(words, photo: photo, to: ref) }
    }

    /// Speaks a message: what is heard goes straight to the lead, hands-free.
    private func toggleListening() {
        if listening {
            model.voice.stopListening()
            return
        }
        problem = nil
        listening = true
        Task {
            defer { listening = false }
            do {
                guard let heard = try await model.voice.listen()?.trimmingCharacters(in: .whitespacesAndNewlines), !heard.isEmpty else { return }
                text = heard
                send()
            } catch {
                problem = error.localizedDescription
            }
        }
    }

    private func glassesPhoto() async {
        do {
            if let data = try await model.glasses.capturePhoto() { photo = Photo(jpeg: data, name: "Glasses.jpg") }
        } catch {
            problem = error.localizedDescription
        }
    }

    private func take(_ item: PhotosPickerItem) async {
        guard let data = try? await item.loadTransferable(type: Data.self), let image = UIImage(data: data) else {
            problem = "That photo couldn't be read."
            return
        }
        photo = Photo(jpeg: Self.jpeg(image))
    }

    /// A photo shrunk to 2048 px a side, as JPEG: plenty for a lead to read, quick to send.
    static func jpeg(_ image: UIImage) -> Data {
        let side = max(image.size.width, image.size.height)
        let scale = min(1, 2048 / max(side, 1))
        let size = CGSize(width: image.size.width * scale, height: image.size.height * scale)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let shrunk = UIGraphicsImageRenderer(size: size, format: format).image { _ in image.draw(in: CGRect(origin: .zero, size: size)) }
        return shrunk.jpegData(compressionQuality: 0.82) ?? Data()
    }
}

private struct Attached: View {
    let image: UIImage
    let remove: () -> Void

    var body: some View {
        Image(uiImage: image)
            .resizable()
            .scaledToFill()
            .frame(width: 72, height: 72)
            .clipShape(.rect(cornerRadius: 14, style: .continuous))
            .overlay(alignment: .topTrailing) {
                Button(action: remove) {
                    Image(systemName: "xmark")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(Theme.onAccent)
                        .frame(width: 22, height: 22)
                        .background(Theme.accent, in: .circle)
                }
                .offset(x: 6, y: -6)
                .accessibilityLabel("Remove the photo")
            }
    }
}
