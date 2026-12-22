import AVKit
import FleetdKit
import ImageIO
import Photos
import SwiftUI

/// Pictures ready to draw. The one place a bubble looks before its first frame, so a known picture never flashes a
/// placeholder.
@MainActor enum Pictures {
    private static let cache: NSCache<NSString, UIImage> = {
        let cache = NSCache<NSString, UIImage>()
        cache.totalCostLimit = 120 << 20
        return cache
    }()

    static func held(_ picture: Picture, in workspace: Workspace) -> UIImage? {
        if let ready = cache.object(forKey: key(picture, workspace)) { return ready }
        // One the phone kept from before, or just sent.
        guard let image = workspace.heldImage(picture.attachmentId).flatMap(UIImage.init(data:)) else { return nil }
        return keep(image.preparingForDisplay() ?? image, of: picture, in: workspace)
    }

    /// Lets go of every picture: the workspace they are of was left.
    static func forget() { cache.removeAllObjects() }

    /// Its own workspace's: another gives the same id to another picture.
    private static func key(_ picture: Picture, _ workspace: Workspace) -> NSString { "\(workspace.paired.hub)\n\(workspace.paired.key)\n\(picture.attachmentId)" as NSString }

    private static func keep(_ image: UIImage, of picture: Picture, in workspace: Workspace) -> UIImage {
        cache.setObject(image, forKey: key(picture, workspace), cost: Int(image.size.width * image.scale * image.size.height * image.scale) * 4)
        return image
    }

    /// The picture from the workspace, decoded off the main thread; nil when it can't be had.
    static func load(_ picture: Picture, in workspace: Workspace, project: ProjectRef) async -> UIImage? {
        if let held = held(picture, in: workspace) { return held }
        guard let data = await workspace.image(picture.attachmentId, in: project), let image = UIImage(data: data) else { return nil }
        return keep(await image.byPreparingForDisplay() ?? image, of: picture, in: workspace)
    }

    /// The box a picture keeps from its first frame: its own shape inside the most a chat gives it. One this wide or
    /// tall that it would be a sliver is cropped; one of unknown size gets a plain landscape box.
    static func box(_ picture: Picture, most: CGSize = CGSize(width: 260, height: 340)) -> CGSize {
        guard let width = picture.width, let height = picture.height, width > 0, height > 0 else { return CGSize(width: min(240, most.width), height: min(180, most.height)) }
        let shape = min(max(CGFloat(width) / CGFloat(height), 0.5), 2.6)
        let scale = min(most.width / shape, most.height)
        return CGSize(width: (scale * shape).rounded(), height: scale.rounded())
    }
}

/// One picture with its caption, or several side by side. A tap opens them full screen.
struct PictureBubble: View {
    let pictures: [Picture]
    let workspace: Workspace
    let project: ProjectRef
    @State private var opened: Picture?
    @Namespace private var zoom

    var body: some View {
        Group {
            if pictures.count == 1 {
                one(pictures[0], Pictures.box(pictures[0]))
            } else {
                ViewThatFits(in: .horizontal) {
                    strip
                    ScrollView(.horizontal) { strip.scrollTargetLayout() }
                        .scrollIndicators(.hidden)
                        .scrollTargetBehavior(.viewAligned)
                }
            }
        }
        .fullScreenCover(item: $opened) { picture in
            PictureViewer(pictures: pictures, first: picture, workspace: workspace, project: project)
                .navigationTransition(.zoom(sourceID: picture.id, in: zoom))
        }
    }

    private var strip: some View {
        HStack(alignment: .top, spacing: 6) {
            ForEach(pictures) { one($0, Pictures.box($0, most: CGSize(width: 240, height: 200))) }
        }
    }

    private func one(_ picture: Picture, _ box: CGSize) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Button { opened = picture } label: {
                PictureBox(picture: picture, workspace: workspace, project: project, box: box)
                    .matchedTransitionSource(id: picture.id, in: zoom) { $0.clipShape(.rect(cornerRadius: 18, style: .continuous)) }
            }
            .buttonStyle(CardPress())
            .accessibilityLabel(picture.caption ?? "Picture")
            .accessibilityHint("Opens it full screen")
            if let caption = picture.caption {
                Text(caption)
                    .font(.footnote)
                    .foregroundStyle(Theme.secondary)
                    .lineLimit(pictures.count == 1 ? 3 : 1)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 6)
                    .accessibilityHidden(true)
            }
        }
        .frame(width: box.width, alignment: .leading)
    }
}

/// A picture in a box that never changes size.
private struct PictureBox: View {
    let picture: Picture
    let workspace: Workspace
    let project: ProjectRef
    let box: CGSize
    @State private var image: UIImage?
    @State private var missing = false

    init(picture: Picture, workspace: Workspace, project: ProjectRef, box: CGSize) {
        self.picture = picture
        self.workspace = workspace
        self.project = project
        self.box = box
        _image = State(initialValue: Pictures.held(picture, in: workspace))
    }

    var body: some View {
        Theme.bubble
            .overlay {
                if let image {
                    Image(uiImage: image).resizable().scaledToFill().transition(.opacity)
                } else if missing {
                    VStack(spacing: 6) {
                        Image(systemName: "photo").font(.title2)
                        Text("Couldn't load").font(.caption)
                    }
                    .foregroundStyle(Theme.secondary)
                }
            }
            .frame(width: box.width, height: box.height)
            .clipShape(.rect(cornerRadius: 18, style: .continuous))
            .contentShape(.rect)
            .task {
                guard image == nil else { return }
                let loaded = await Pictures.load(picture, in: workspace, project: project)
                guard !Task.isCancelled else { return }
                withAnimation(.easeOut(duration: 0.18)) {
                    image = loaded
                    missing = loaded == nil
                }
            }
    }
}

/// A short clip: its first picture with a play mark. A tap plays it full screen.
struct ClipCard: View {
    let clip: Picture
    let workspace: Workspace
    let project: ProjectRef

    var body: some View {
        PictureBubble(pictures: [clip], workspace: workspace, project: project)
            .overlay(alignment: .topLeading) {
                let box = Pictures.box(clip)
                Image(systemName: "play.fill")
                    .font(.title3)
                    .foregroundStyle(.white)
                    .frame(width: 48, height: 48)
                    .background(.black.opacity(0.45), in: .circle)
                    .frame(width: box.width, height: box.height)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
    }
}

// MARK: - Full screen

/// Pictures full screen: pinch or double tap to zoom, swipe to the next, drag down to leave, share and save.
struct PictureViewer: View {
    let pictures: [Picture]
    let workspace: Workspace
    let project: ProjectRef
    @State private var shown: String?
    @State private var files = PictureFiles()
    @State private var tries = 0
    @State private var bare = false
    @State private var saved: String?
    @State private var problem: String?
    @Environment(\.dismiss) private var dismiss

    init(pictures: [Picture], first: Picture, workspace: Workspace, project: ProjectRef) {
        self.pictures = pictures
        self.workspace = workspace
        self.project = project
        _shown = State(initialValue: first.id)
    }

    private var current: Picture { pictures.first { $0.id == shown } ?? pictures[0] }

    var body: some View {
        ScrollView(.horizontal) {
            LazyHStack(spacing: 0) {
                ForEach(pictures) { picture in
                    PicturePage(picture: picture, file: files.ready[picture.id], failed: files.failed.contains(picture.id), workspace: workspace, project: project, again: { tries += 1 }) { withAnimation(.smooth(duration: 0.2)) { bare.toggle() } }
                        .containerRelativeFrame(.horizontal)
                }
            }
            .scrollTargetLayout()
        }
        .scrollTargetBehavior(.paging)
        .scrollPosition(id: $shown)
        .scrollIndicators(.hidden)
        .scrollDisabled(pictures.count == 1)
        .ignoresSafeArea()
        .background(.black)
        .overlay(alignment: .topTrailing) {
            button("xmark", "Close") { dismiss() }
                .padding(.horizontal, 16)
                .padding(.top, 4)
                .opacity(bare ? 0 : 1)
        }
        .overlay(alignment: .bottom) {
            controls.opacity(bare ? 0 : 1)
        }
        .environment(\.colorScheme, .dark)
        .statusBarHidden(bare)
        // Again when asked to, and by itself once the workspace is back.
        .task(id: "\(current.id) \(tries) \(workspace.phase == .live)") { await files.load(current, in: workspace, project: project) }
        .problem("Couldn't save the picture", $problem)
        .sensoryFeedback(.success, trigger: saved) { _, now in now != nil }
    }

    private var controls: some View {
        VStack(spacing: 14) {
            if let caption = current.caption {
                Text(caption).font(.subheadline).foregroundStyle(.white).multilineTextAlignment(.center).lineLimit(4).shadow(color: .black.opacity(0.6), radius: 4)
            }
            HStack {
                if let file = files.ready[current.id] {
                    ShareLink(item: file) { symbol("square.and.arrow.up") }.buttonStyle(.plain).glassEffect(.regular.interactive(), in: .circle).accessibilityLabel("Share")
                } else {
                    symbol("square.and.arrow.up").opacity(0.4).glassEffect(.regular, in: .circle).accessibilityHidden(true)
                }
                Spacer()
                if pictures.count > 1, let at = pictures.firstIndex(of: current) {
                    Text("\(at + 1) of \(pictures.count)").font(.subheadline.monospacedDigit()).foregroundStyle(.white)
                    Spacer()
                }
                button(saved == current.id ? "checkmark" : "arrow.down.to.line", saved == current.id ? "Saved" : "Save to Photos") { save() }
                    .disabled(files.ready[current.id] == nil || saved == current.id)
            }
        }
        .padding(.horizontal, 16)
        .padding(.bottom, 4)
    }

    private func symbol(_ icon: String) -> some View {
        Image(systemName: icon).font(.body.weight(.semibold)).foregroundStyle(.white).contentTransition(.symbolEffect(.replace)).frame(width: 44, height: 44).contentShape(.circle)
    }

    private func button(_ icon: String, _ label: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) { symbol(icon) }.buttonStyle(.plain).glassEffect(.regular.interactive(), in: .circle).accessibilityLabel(label)
    }

    private func save() {
        let picture = current
        guard let file = files.ready[picture.id] else { return }
        Task {
            if let why = await PhotoSaver.save(file, video: picture.isVideo) { problem = why } else { withAnimation { saved = picture.id } }
        }
    }
}

/// The pictures of a full screen viewer, whole: those on this phone, and those that couldn't be had.
@MainActor @Observable final class PictureFiles {
    private(set) var ready: [String: URL] = [:]
    private(set) var failed: Set<String> = []

    func load(_ picture: Picture, in workspace: Workspace, project: ProjectRef) async {
        guard ready[picture.id] == nil else { return }
        failed.remove(picture.id)
        do throws(HubError) {
            ready[picture.id] = try await workspace.cards.file(picture, in: project)
        } catch {
            if !Task.isCancelled { failed.insert(picture.id) }
        }
    }
}

extension Picture {
    var isVideo: Bool { mime?.hasPrefix("video/") == true }
}

private enum PhotoSaver {
    /// Adds the file to Photos; why not, when it can't.
    nonisolated static func save(_ file: URL, video: Bool) async -> String? {
        guard await PHPhotoLibrary.requestAuthorization(for: .addOnly) == .authorized else { return "Allow adding photos for Glasses in Settings." }
        do {
            try await PHPhotoLibrary.shared().performChanges {
                PHAssetCreationRequest.forAsset().addResource(with: video ? .video : .photo, fileURL: file, options: nil)
            }
            return nil
        } catch {
            return "Photos didn't take this file."
        }
    }
}

private struct PicturePage: View {
    let picture: Picture
    /// The picture whole, once it is on this phone.
    let file: URL?
    let failed: Bool
    let workspace: Workspace
    let project: ProjectRef
    let again: () -> Void
    let tapped: () -> Void
    @State private var image: UIImage?

    init(picture: Picture, file: URL?, failed: Bool, workspace: Workspace, project: ProjectRef, again: @escaping () -> Void, tapped: @escaping () -> Void) {
        self.picture = picture
        self.file = file
        self.failed = failed
        self.again = again
        self.workspace = workspace
        self.project = project
        self.tapped = tapped
        _image = State(initialValue: Pictures.held(picture, in: workspace))
    }

    var body: some View {
        Group {
            if picture.isVideo, let file {
                ClipPlayer(file: file)
            } else if file != nil || image != nil && !(picture.isVideo && failed) {
                ZoomingPicture(image: image, file: file, tapped: tapped)
            } else if failed {
                VStack(spacing: 16) {
                    Label("Couldn't load", systemImage: picture.isVideo ? "video" : "photo").font(.headline).foregroundStyle(.white)
                    Button("Try again", action: again).buttonStyle(.bordered).tint(.white)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .accessibilityLabel(picture.caption ?? "Picture")
        .task { if image == nil { image = await Pictures.load(picture, in: workspace, project: project) } }
    }
}

private struct ClipPlayer: View {
    @State private var player: AVPlayer

    init(file: URL) { _player = State(initialValue: AVPlayer(url: file)) }

    var body: some View {
        VideoPlayer(player: player).onAppear { player.play() }.onDisappear { player.pause() }
    }
}

/// A picture that pinches and pans as Photos does. A moving one (GIF) plays.
private struct ZoomingPicture: UIViewRepresentable {
    let image: UIImage?
    let file: URL?
    let tapped: () -> Void

    func makeUIView(context: Context) -> ZoomView { ZoomView(tapped: tapped) }

    func updateUIView(_ view: ZoomView, context: Context) {
        view.tapped = tapped
        if let file { view.show(file) } else if let image { view.show(image) }
        // The preview stands in until the whole file is read.
        if view.picture.image == nil, let image { view.show(image) }
    }

    static func dismantleUIView(_ view: ZoomView, coordinator: ()) { view.stop() }
}

private final class ZoomView: UIScrollView, UIScrollViewDelegate {
    let picture = UIImageView()
    var tapped: () -> Void
    private var file: URL?
    private var playing: Playing?
    private var laidOut = CGSize.zero

    /// Whether a moving picture still plays, as its frames ask between them.
    private final class Playing { var on = true }

    init(tapped: @escaping () -> Void) {
        self.tapped = tapped
        super.init(frame: .zero)
        delegate = self
        maximumZoomScale = 5
        showsVerticalScrollIndicator = false
        showsHorizontalScrollIndicator = false
        contentInsetAdjustmentBehavior = .never
        picture.contentMode = .scaleAspectFit
        picture.isAccessibilityElement = true
        picture.accessibilityTraits = .image
        addSubview(picture)
        let twice = UITapGestureRecognizer(target: self, action: #selector(zoom(_:)))
        twice.numberOfTapsRequired = 2
        let once = UITapGestureRecognizer(target: self, action: #selector(tap))
        once.require(toFail: twice)
        addGestureRecognizer(twice)
        addGestureRecognizer(once)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    func show(_ image: UIImage) {
        guard file == nil, picture.image !== image else { return }
        picture.image = image
        setNeedsLayout()
    }

    func show(_ url: URL) {
        guard file != url else { return }
        file = url
        let source = CGImageSourceCreateWithURL(url as CFURL, nil)
        if let source, CGImageSourceGetCount(source) > 1, !UIAccessibility.isReduceMotionEnabled {
            let playing = Playing()
            self.playing = playing
            CGAnimateImageAtURLWithBlock(url as CFURL, nil) { [weak self] _, frame, stop in
                MainActor.assumeIsolated {
                    guard playing.on, let self else { stop.pointee = true; return }
                    let first = self.picture.image == nil
                    self.picture.image = UIImage(cgImage: frame)
                    if first { self.setNeedsLayout() }
                }
            }
            return
        }
        Task { [weak self] in
            // At most 4096 points a side: sharp at full zoom, and a huge photo can't fill the memory.
            guard let whole = await Self.decode(url) else { return }
            self?.picture.image = whole
            self?.setNeedsLayout()
        }
    }

    private nonisolated static func decode(_ url: URL) async -> UIImage? {
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceThumbnailMaxPixelSize: 4096, kCGImageSourceShouldCacheImmediately: true]
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil), let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        return UIImage(cgImage: image)
    }

    func stop() { playing?.on = false }

    override func layoutSubviews() {
        super.layoutSubviews()
        if laidOut != bounds.size {
            laidOut = bounds.size
            zoomScale = 1
            picture.frame = CGRect(origin: .zero, size: bounds.size)
            contentSize = bounds.size
        }
        center()
    }

    /// The picture fills its view with bars around it: zoomed in, only as much of them shows as is left over.
    private func center() {
        guard let size = picture.image?.size, size.width > 0, size.height > 0, bounds.width > 0 else { return }
        let fit = min(bounds.width / size.width, bounds.height / size.height) * zoomScale
        let bars = CGSize(width: (contentSize.width - size.width * fit) / 2, height: (contentSize.height - size.height * fit) / 2)
        let spare = CGSize(width: max(0, (bounds.width - size.width * fit) / 2), height: max(0, (bounds.height - size.height * fit) / 2))
        contentInset = UIEdgeInsets(top: spare.height - bars.height, left: spare.width - bars.width, bottom: spare.height - bars.height, right: spare.width - bars.width)
    }

    func viewForZooming(in scrollView: UIScrollView) -> UIView? { picture }
    func scrollViewDidZoom(_ scrollView: UIScrollView) { center() }

    @objc private func tap() { tapped() }

    @objc private func zoom(_ gesture: UITapGestureRecognizer) {
        if zoomScale > 1.01 { setZoomScale(1, animated: true); return }
        let at = gesture.location(in: picture)
        let size = CGSize(width: bounds.width / 2.5, height: bounds.height / 2.5)
        zoom(to: CGRect(x: at.x - size.width / 2, y: at.y - size.height / 2, width: size.width, height: size.height), animated: true)
    }
}
