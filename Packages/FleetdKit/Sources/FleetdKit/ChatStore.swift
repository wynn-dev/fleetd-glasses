import Foundation

/// What this phone keeps of its workspace, so a chat opens on its last messages and nothing written is lost: the bots,
/// each chat's newest messages and pictures, the drafts, and the messages not sent yet.
///
/// Files are encrypted by iOS until the phone is first unlocked after a restart (the glasses talk to a locked phone in
/// a pocket, so no stricter), are left out of backups, and go when the workspace is disconnected.
public final class ChatStore: Sendable {
    /// Messages kept of each chat: more than any phone shows at once.
    static let keptMessages = 60
    static let keptPictures = 96 << 20

    private let root: URL
    private let folder: URL
    /// One write at a time, in order, off the main thread.
    private let queue = DispatchQueue(label: "sh.fleetd.glasses.chats", qos: .utility)

    /// The app's own place for them.
    public static var home: URL { URL.applicationSupportDirectory.appending(path: "Workspace", directoryHint: .isDirectory) }

    /// What is kept of the workspace at `hub`. Another workspace's things, if any, go.
    public init(hub: String, root: URL = ChatStore.home) {
        self.root = root
        folder = root.appending(path: Self.fileName(hub), directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var place = root
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? place.setResourceValues(values)
        let folder = folder
        queue.async {
            for other in Self.files(in: root) where other.lastPathComponent != folder.lastPathComponent { try? FileManager.default.removeItem(at: other) }
            Self.trimPictures(in: folder)
        }
    }

    /// Deletes everything kept, of any workspace, once what was being written is done.
    public func erase() {
        queue.sync { try? FileManager.default.removeItem(at: root) }
    }

    /// Waits for what was handed over to be on disk: the app is about to be suspended.
    public func flush() {
        queue.sync {}
    }

    // MARK: - Bots

    struct Bots: Codable {
        var bots: [Bot]
        var me: String?
    }

    func bots() -> Bots? { read(Bots.self, folder.appending(path: "bots.json")) }

    func keep(_ bots: Bots) { write(bots, to: folder.appending(path: "bots.json")) }

    // MARK: - Messages

    /// A chat's newest messages as the workspace sent them: read again with whatever this version of the app knows.
    struct Page: Codable {
        var messages: [JSONValue]
        var moreBefore: Bool
    }

    func page(_ ref: ProjectRef) -> (messages: [HubMessage], moreBefore: Bool)? {
        struct Kept: Decodable {
            let messages: [Lossy]
            let moreBefore: Bool
            struct Lossy: Decodable {
                let message: HubMessage?
                init(from decoder: Decoder) { message = try? HubMessage(from: decoder) }
            }
        }
        guard let kept = read(Kept.self, chat(ref).appending(path: "messages.json")) else { return nil }
        return (kept.messages.compactMap(\.message), kept.moreBefore)
    }

    func keep(_ page: Page, of ref: ProjectRef) { write(page, to: chat(ref).appending(path: "messages.json")) }

    // MARK: - What the person wrote

    struct Written: Sendable {
        var draft = Draft()
        var outgoing: [OutgoingMessage] = []
    }

    private struct Paper: Codable {
        struct Picture: Codable { let id, name, mime: String }
        struct Row: Codable {
            let id, text: String
            let photos: [Picture]
            let reply: Reply?
            let sentAt: Date
            let failure: String?
            let failedAfter: Int?
            let uploaded: [String: String]
            let answering: Set<String>?
        }
        /// Which chat it is for: its folder's name doesn't read back.
        let ref: ProjectRef
        let text: String
        let photos: [Picture]
        let reply: Reply?
        let outgoing: [Row]
    }

    /// Every chat's draft and unsent messages.
    func written() -> [ProjectRef: Written] {
        var all: [ProjectRef: Written] = [:]
        for chat in Self.files(in: folder) {
            guard let paper = read(Paper.self, chat.appending(path: "written.json")) else { continue }
            func photos(_ kept: [Paper.Picture]) -> [Photo] {
                kept.compactMap { picture in
                    (try? Data(contentsOf: chat.appending(path: "\(picture.id).photo"))).map { Photo(id: picture.id, data: $0, name: picture.name, mime: picture.mime) }
                }
            }
            all[paper.ref] = Written(
                draft: Draft(text: paper.text, photos: photos(paper.photos), reply: paper.reply),
                outgoing: paper.outgoing.map { row in
                    var message = OutgoingMessage(id: row.id, text: row.text, photos: photos(row.photos), reply: row.reply, sentAt: row.sentAt)
                    message.failure = row.failure
                    message.failedAfter = row.failedAfter
                    message.uploaded = row.uploaded
                    message.answering = row.answering
                    // On its way when the app went: the workspace may have it, and its id tells.
                    message.waiting = row.failure == nil
                    return message
                }
            )
        }
        return all
    }

    func keep(_ written: Written, of ref: ProjectRef) {
        let chat = chat(ref)
        queue.async {
            let file = chat.appending(path: "written.json")
            let photos = written.draft.photos + written.outgoing.flatMap(\.photos)
            for photo in photos {
                let file = chat.appending(path: "\(photo.id).photo")
                if !FileManager.default.fileExists(atPath: file.path()) { Self.save(photo.data, to: file) }
            }
            if written.draft.isEmpty, written.outgoing.isEmpty {
                try? FileManager.default.removeItem(at: file)
            } else {
                func pictures(_ photos: [Photo]) -> [Paper.Picture] { photos.map { Paper.Picture(id: $0.id, name: $0.name, mime: $0.mime) } }
                let paper = Paper(ref: ref, text: written.draft.text, photos: pictures(written.draft.photos), reply: written.draft.reply, outgoing: written.outgoing.map {
                    Paper.Row(id: $0.id, text: $0.text, photos: pictures($0.photos), reply: $0.reply, sentAt: $0.sentAt, failure: $0.failure, failedAfter: $0.failedAfter, uploaded: $0.uploaded, answering: $0.answering)
                })
                if let data = try? JSONEncoder().encode(paper) { Self.save(data, to: file) }
            }
            let kept = Set(photos.map { "\($0.id).photo" })
            for old in Self.files(in: chat) where old.pathExtension == "photo" && !kept.contains(old.lastPathComponent) { try? FileManager.default.removeItem(at: old) }
        }
    }

    // MARK: - Pictures

    func picture(_ key: String) -> Data? { try? Data(contentsOf: pictures.appending(path: Self.fileName(key))) }

    func keep(picture: Data, as key: String) {
        let file = pictures.appending(path: Self.fileName(key))
        queue.async { Self.save(picture, to: file) }
    }

    /// The oldest pictures go once there are too many.
    private static func trimPictures(in folder: URL) {
        let keys: Set<URLResourceKey> = [.fileSizeKey, .contentModificationDateKey]
        let files = files(in: folder.appending(path: "pictures")).compactMap { file -> (url: URL, bytes: Int, at: Date)? in
            guard let values = try? file.resourceValues(forKeys: keys) else { return nil }
            return (file, values.fileSize ?? 0, values.contentModificationDate ?? .distantPast)
        }
        var bytes = 0
        for file in files.sorted(by: { $0.at > $1.at }) {
            bytes += file.bytes
            if bytes > keptPictures { try? FileManager.default.removeItem(at: file.url) }
        }
    }

    // MARK: - Files

    private var pictures: URL { folder.appending(path: "pictures", directoryHint: .isDirectory) }

    private func chat(_ ref: ProjectRef) -> URL {
        folder.appending(path: Self.fileName("\(ref.machineId)~\(ref.projectId)"), directoryHint: .isDirectory)
    }

    /// A name as a file's: everything but letters and digits escaped.
    static func fileName(_ name: String) -> String {
        name.addingPercentEncoding(withAllowedCharacters: .alphanumerics)?.replacing("%", with: "_") ?? "_"
    }

    private static func files(in folder: URL) -> [URL] {
        (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
    }

    private func read<T: Decodable>(_ type: T.Type, _ file: URL) -> T? {
        (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode(type, from: $0) }
    }

    private func write(_ value: some Encodable & Sendable, to file: URL) {
        queue.async {
            if let data = try? JSONEncoder().encode(value) { Self.save(data, to: file) }
        }
    }

    /// Whole or not at all.
    private static func save(_ data: Data, to file: URL) {
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }
}
