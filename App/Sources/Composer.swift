import FleetdKit
import PhotosUI
import SwiftUI

/// Writing to a lead: words, photos (from the glasses, the library or the clipboard), a reply to one of its bubbles, or
/// the mic for a spoken message. What is written is the workspace's draft, so it is there again after leaving.
struct Composer: View {
    let workspace: Workspace
    let ref: ProjectRef
    let botTitle: String
    /// The lead's newest message asks something to answer in words.
    var asked = false
    /// The chat's: while writing, the ask tray folds to one line.
    @Binding var writing: Bool
    @Environment(AppModel.self) private var model
    @State private var picked: [PhotosPickerItem] = []
    @State private var picking = false
    /// Photos being read and shrunk, on their way into the draft.
    @State private var reading = 0
    @State private var problem: String?
    @State private var sent = 0

    /// What sits over the field comes once there is room for it and goes at once, so it never crosses the words.
    private static let above = AnyTransition.asymmetric(insertion: .opacity.animation(.smooth(duration: 0.15).delay(0.12)), removal: .identity)

    private var draft: Draft { workspace.drafts[ref] ?? Draft() }
    private var listening: Bool { model.handsFree.listening }
    private var room: Int { max(0, Draft.mostPhotos - draft.photos.count - reading) }

    var body: some View {
        let draft = draft
        VStack(alignment: .leading, spacing: 8) {
            if let problem {
                Text(problem)
                    .font(.footnote)
                    .foregroundStyle(Theme.danger)
                    .padding(.horizontal, 24)
            }
            GlassEffectContainer(spacing: 8) {
                HStack(alignment: .bottom, spacing: 8) {
                    attach
                    VStack(alignment: .leading, spacing: 0) {
                        if let reply = draft.reply {
                            Replying(quote: reply.quote) { change { $0.reply = nil } }
                                .transition(Self.above)
                        }
                        if !draft.photos.isEmpty || reading > 0 {
                            Photos(photos: draft.photos, reading: reading) { id in change { $0.photos.removeAll { $0.id == id } } }
                                .transition(Self.above)
                        }
                        HStack(alignment: .bottom, spacing: 4) {
                            field(draft)
                            action(draft)
                                .padding(5)
                        }
                    }
                    .glassEffect(.regular.interactive(), in: .rect(cornerRadius: 22, style: .continuous))
                }
            }
            .padding(.horizontal, 12)
            .padding(.bottom, 8)
        }
        .photosPicker(isPresented: $picking, selection: $picked, maxSelectionCount: max(1, room), selectionBehavior: .ordered, matching: .images)
        .onChange(of: picked) { _, items in
            guard !items.isEmpty else { return }
            picked = []
            take(items.map { item in { try? await item.loadTransferable(type: Data.self) } })
        }
        .sensoryFeedback(.impact(weight: .light), trigger: sent)
        .onChange(of: ref) { problem = nil }
    }

    private func field(_ draft: Draft) -> some View {
        let prompt = listening ? "Listening…" : asked ? "Answer \(botTitle)" : "Message \(botTitle)"
        return MessageField(text: draft.text, read: { self.draft.text }, write: { words in change(animated: false) { $0.text = words } }, writing: $writing, label: prompt) { pictures in
            take(pictures.map { picture in { await picture.picture() } })
        }
        .disabled(listening)
        .overlay(alignment: .topLeading) {
            // Gone with the first letter, never fading under it.
            Text(prompt)
                .foregroundStyle(Theme.secondary)
                .lineLimit(1)
                .padding(.vertical, 11)
                .opacity(draft.text.isEmpty ? 1 : 0)
                .animation(nil, value: draft.text.isEmpty)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
        .padding(.leading, 16)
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
                .contentShape(.circle)
        }
        .glassEffect(.regular.interactive(), in: .circle)
        .disabled(room == 0)
        .accessibilityLabel("Add a photo")
    }

    @ViewBuilder private func action(_ draft: Draft) -> some View {
        if draft.isSendable || reading > 0 {
            Button(action: send) {
                Image(systemName: "arrow.up")
                    .font(.system(size: 16, weight: .bold))
                    .foregroundStyle(Theme.onAccent)
                    .frame(width: 34, height: 34)
                    .background(Theme.accent.opacity(reading > 0 ? 0.35 : 1), in: .circle)
                    .contentShape(.circle.inset(by: -6))
            }
            .disabled(reading > 0)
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
                    .contentShape(.circle.inset(by: -6))
            }
            .opacity(model.voice.isAvailable ? 1 : 0.35)
            .disabled(!model.voice.isAvailable)
            .accessibilityLabel(listening ? "Stop listening" : "Speak a message")
            .transition(.scale.combined(with: .opacity))
        }
    }

    private func change(animated: Bool = true, _ body: (inout Draft) -> Void) {
        var draft = draft
        body(&draft)
        // The mic becomes the send button with the first letter, and back with the last.
        let turns = draft.isSendable != self.draft.isSendable
        withAnimation(animated || turns ? .smooth(duration: 0.2) : nil) { workspace.write(draft, to: ref) }
    }

    private func send() {
        guard draft.isSendable, reading == 0 else { return }
        problem = nil
        sent += 1
        withAnimation(.smooth(duration: 0.25)) { workspace.send(draft, to: ref) }
    }

    /// Push-to-talk: what is heard goes through the hands-free loop, a message to this lead or a command.
    private func toggleListening() {
        problem = nil
        model.handsFree.talk()
    }

    // MARK: - Photos

    private func glassesPhoto() async {
        do {
            if let data = try await model.glasses.capturePhoto() { change { $0.photos.append(Photo(jpeg: data, name: "Glasses.jpg")) } }
        } catch {
            problem = error.localizedDescription
        }
    }

    /// Adds pictures to the draft in their order, as many as one message carries.
    private func take(_ pictures: [@MainActor () async -> Data?]) {
        problem = pictures.count > room ? "A message carries up to \(Draft.mostPhotos) photos." : nil
        let pictures = pictures.prefix(room)
        let ref = ref
        withAnimation(.smooth(duration: 0.2)) { reading += pictures.count }
        Task {
            for picture in pictures {
                let photo = await picture().flatMapAsync(Self.jpeg)
                withAnimation(.smooth(duration: 0.2)) {
                    reading -= 1
                    if let photo {
                        // Into the chat it was added to, whichever is open now.
                        var draft = workspace.drafts[ref] ?? Draft()
                        draft.photos.append(Photo(jpeg: photo))
                        workspace.write(draft, to: ref)
                    } else {
                        problem = "That photo couldn't be read."
                    }
                }
            }
        }
    }

    /// A photo shrunk to 2048 px a side, as JPEG: plenty for a lead to read, quick to send. Off the main thread.
    @concurrent nonisolated static func jpeg(_ data: Data) async -> Data? {
        guard let image = UIImage(data: data) else { return nil }
        let side = max(image.size.width, image.size.height)
        let scale = min(1, 2048 / max(side, 1))
        let size = CGSize(width: image.size.width * scale, height: image.size.height * scale)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let shrunk = UIGraphicsImageRenderer(size: size, format: format).image { _ in image.draw(in: CGRect(origin: .zero, size: size)) }
        return shrunk.jpegData(compressionQuality: 0.82)
    }
}

private extension Data? {
    func flatMapAsync(_ body: (Data) async -> Data?) async -> Data? {
        guard let self else { return nil }
        return await body(self)
    }
}

private extension NSItemProvider {
    /// Its picture's bytes, as they were copied.
    @MainActor func picture() async -> Data? {
        await withCheckedContinuation { done in
            _ = loadDataRepresentation(for: .image) { data, _ in done.resume(returning: data) }
        }
    }
}

/// The bubble being answered, over the words.
private struct Replying: View {
    let quote: String
    let cancel: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "arrowshape.turn.up.left.fill")
                .font(.caption)
                .foregroundStyle(Theme.secondary)
            Text(quote.isEmpty ? "Earlier message" : quote)
                .font(.subheadline)
                .foregroundStyle(Theme.secondary)
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button(action: cancel) {
                Image(systemName: "xmark")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(Theme.secondary)
                    .frame(width: 24, height: 24)
                    .background(Theme.accentSoft, in: .circle)
                    .contentShape(.circle.inset(by: -10))
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Don't reply to it")
        }
        .padding(.leading, 16)
        .padding(.trailing, 10)
        .padding(.top, 10)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Replying to: \(quote)")
    }
}

/// The photos going with the message.
private struct Photos: View {
    let photos: [Photo]
    let reading: Int
    let remove: (String) -> Void

    var body: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 8) {
                ForEach(photos) { photo in
                    Attached(photo: photo) { remove(photo.id) }
                }
                ForEach(0..<reading, id: \.self) { _ in
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .fill(Theme.accentSoft)
                        .frame(width: 72, height: 72)
                        .overlay { ProgressView() }
                }
            }
            .padding(.horizontal, 10)
            .padding(.top, 10)
        }
        .scrollIndicators(.hidden)
        .defaultScrollAnchor(.trailing, for: .sizeChanges)
        .clipShape(.rect(topLeadingRadius: 22, topTrailingRadius: 22, style: .continuous))
    }
}

private struct Attached: View {
    let photo: Photo
    let remove: () -> Void
    @State private var image: UIImage?

    var body: some View {
        Color.clear
            .overlay {
                if let image {
                    Image(uiImage: image).resizable().scaledToFill()
                } else {
                    Theme.accentSoft
                }
            }
            .frame(width: 72, height: 72)
            .clipShape(.rect(cornerRadius: 14, style: .continuous))
            .overlay(alignment: .topTrailing) {
                Button(action: remove) {
                    Image(systemName: "xmark")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(.white)
                        .frame(width: 20, height: 20)
                        .background(.black.opacity(0.55), in: .circle)
                        .padding(4)
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Remove the photo")
            }
            .task(id: photo.id) {
                guard let whole = UIImage(data: photo.data), whole.size.width > 0, whole.size.height > 0 else { return }
                let scale = 216 / min(whole.size.width, whole.size.height)
                image = await whole.byPreparingThumbnail(ofSize: CGSize(width: whole.size.width * scale, height: whole.size.height * scale))
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Photo to send")
    }
}
