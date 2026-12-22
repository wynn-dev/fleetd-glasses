import Foundation

/// A pull request as the workspace reads it from GitHub (`pr_get`).
public struct PullRequest: Equatable, Sendable {
    public enum State: String, Sendable { case open, draft, merged, closed }
    public enum Checks: String, Sendable { case passing, failing, pending }

    public let title: String
    public let state: State?
    public let url: URL?
    public let author: String?
    public let checks: Checks?
    public let additions: Int?
    public let deletions: Int?
    public let changedFiles: Int?

    public init(title: String, state: State?, url: URL? = nil, author: String? = nil, checks: Checks? = nil, additions: Int? = nil, deletions: Int? = nil, changedFiles: Int? = nil) {
        self.title = title
        self.state = state
        self.url = url
        self.author = author
        self.checks = checks
        self.additions = additions
        self.deletions = deletions
        self.changedFiles = changedFiles
    }
}

/// An agent's task (`task_get`).
public struct AgentWork: Equatable, Sendable {
    public enum State: String, Sendable {
        case queued, running, idle, done, failed, cancelled

        /// Whether it is finished for good: an idle agent may go on.
        public var isOver: Bool { self == .done || self == .failed || self == .cancelled }
    }

    public let title: String
    public let state: State?
    public let startedAt: Date?
    public let endedAt: Date?
    public let queuedReason: String?
    /// The last words of its result.
    public let result: String?
    public let pullRequest: URL?
}

/// A report's version, whole (`artifact_get`).
public struct Report: Equatable, Sendable {
    public let title: String
    public let content: String
    /// Markdown, drawn natively; anything else (a web page) isn't.
    public let isMarkdown: Bool
    public let by: String?
    public let at: Date?
}

/// What opening a preview gave: an address good once, or why there is none.
public enum PreviewAnswer: Equatable, Sendable {
    case open(URL)
    case stopped(why: String?, restartable: Bool)
}

/// A file a pull request changes, without its lines.
public struct ChangedFile: Decodable, Equatable, Sendable, Identifiable {
    public let path: String
    public let additions: Int
    public let deletions: Int

    public var id: String { path }
}

/// What the chat's cards read from the workspace, each only when it is on screen or tapped. A live one is kept half a
/// minute, so a row that scrolls back shows it at once.
@MainActor public final class CardReads {
    private let hub: HubCalling
    private let now: () -> Date
    private let root: URL
    private let folder: URL
    private var erased = false
    private var pullRequests: [PullRequestRef: (at: Date, value: PullRequest)] = [:]
    private var agents: [String: (at: Date, value: AgentWork)] = [:]
    private var reports: [String: Report] = [:]

    /// How long what was read counts as live.
    public static let fresh: TimeInterval = 30

    /// Where opened files are kept: the app's caches, which the system empties when it needs room.
    public nonisolated static var home: URL { .cachesDirectory.appending(path: "ChatFiles", directoryHint: .isDirectory) }

    /// `folder`: this pairing's own place in `root`, so another workspace's file is never taken for one of its own.
    init(hub: HubCalling, root: URL = CardReads.home, folder: String, now: @escaping () -> Date = Date.init) {
        self.hub = hub
        self.root = root
        self.folder = root.appending(path: folder, directoryHint: .isDirectory)
        self.now = now
    }

    // MARK: Live state

    /// What was last read of it, however old: what a card draws in its first frame.
    public func known(_ ref: PullRequestRef) -> PullRequest? { pullRequests[key(ref)]?.value }

    public func known(agent taskId: String) -> AgentWork? { agents[taskId]?.value }

    /// The pull request now; nil when the workspace can't read it.
    public func read(_ ref: PullRequestRef) async -> PullRequest? {
        let key = key(ref)
        if let had = pullRequests[key], now().timeIntervalSince(had.at) < Self.fresh { return had.value }
        guard let out = try? await hub.call("pr_get", PullRequestInput(repo: ref.repo, number: ref.number), as: PullRequestOutput.self) else { return pullRequests[key]?.value }
        pullRequests[key] = (now(), out.value)
        return out.value
    }

    public func read(agent taskId: String) async -> AgentWork? {
        if let had = agents[taskId], now().timeIntervalSince(had.at) < Self.fresh { return had.value }
        guard let out = try? await hub.call("task_get", TaskGetInput(taskId: taskId), as: TaskGetOutput.self) else { return agents[taskId]?.value }
        agents[taskId] = (now(), out.task.value)
        return out.task.value
    }

    private func key(_ ref: PullRequestRef) -> PullRequestRef { PullRequestRef(repo: ref.repo, number: ref.number) }

    // MARK: A pull request's changes

    /// Its changed files, the first hundred, and how many there are.
    public func files(of ref: PullRequestRef) async throws(HubError) -> (files: [ChangedFile], total: Int) {
        let out = try await hub.call("pr_files", PullRequestInput(repo: ref.repo, number: ref.number), as: ChangedFilesOutput.self)
        return (out.files, out.total)
    }

    /// A page of one file's diff, from `offset`; `next` is where the following one starts. No lines when GitHub shows none.
    public func diff(of path: String, in ref: PullRequestRef, from offset: Int = 0) async throws(HubError) -> (lines: [DiffLine], next: Int?) {
        let out = try await hub.call("pr_diff", DiffInput(repo: ref.repo, number: ref.number, path: path, offset: offset, limit: 400), as: DiffOutput.self)
        return (out.lines, out.nextOffset)
    }

    // MARK: Files

    /// Deletes every opened file, of any workspace; one still on its way isn't kept.
    func erase() {
        erased = true
        try? FileManager.default.removeItem(at: root)
    }

    /// The file whole, on this phone under its own name, to preview or share: read in pieces, and kept.
    public func file(_ file: Picture, in project: ProjectRef, progress: @MainActor (Double) -> Void = { _ in }) async throws(HubError) -> URL {
        let place = folder.appending(path: Self.safe(file.attachmentId), directoryHint: .isDirectory)
        if let name = try? FileManager.default.contentsOfDirectory(atPath: place.path).first {
            return place.appending(path: name)
        }
        var data = Data()
        var name = file.name
        while true {
            let out = try await hub.call("attachment_get", FileInput(projectRef: project, attachmentId: file.attachmentId, offset: data.count, length: attachmentPartBytes), as: FileOutput.self, timeout: .seconds(120))
            guard let piece = Data(base64Encoded: out.dataB64) else { throw HubError(code: "unreadable", message: "The workspace sent a file this app can't read.") }
            name = out.name ?? name
            // Without an offset it is the file whole, from a workspace that sends no pieces.
            if let offset = out.offset {
                guard offset == data.count else { throw HubError(code: "unreadable", message: "The file didn't arrive whole. Try again.") }
                data += piece
            } else {
                data = piece
            }
            if out.offset == nil || data.count >= out.bytes { break }
            guard !piece.isEmpty, data.count <= attachmentMaxBytes else { throw HubError(code: "unreadable", message: "The file didn't arrive whole. Try again.") }
            progress(Double(data.count) / Double(out.bytes))
            if Task.isCancelled { throw HubError(code: "cancelled", message: "Stopped.") }
        }
        guard !erased else { throw HubError(code: "cancelled", message: "Stopped.") }
        do {
            try FileManager.default.createDirectory(at: place, withIntermediateDirectories: true)
            let url = place.appending(path: Self.safe(name ?? "File"))
            // Whole or not at all.
            try data.write(to: url, options: .atomic)
            return url
        } catch {
            throw HubError(code: "storage", message: "This iPhone couldn't keep the file. Check its free space.")
        }
    }

    /// A name as one path component: a file's own name never leads out of its folder.
    static func safe(_ name: String) -> String {
        let clean = String(name.map { "/\\:\0".contains($0) || $0.isNewline ? "-" : $0 }).trimmingCharacters(in: .whitespaces)
        return clean.isEmpty || clean.allSatisfy { $0 == "." } ? "File" : String(clean.prefix(120))
    }

    // MARK: Reports

    /// A report, whole. One named by its version never changes, so it is read once.
    public func report(_ ref: ReportRef, in project: ProjectRef) async throws(HubError) -> Report {
        let key = "\(project.machineId)/\(project.projectId)/\(ref.name)@\(ref.version ?? 0)"
        if ref.version != nil, let had = reports[key] { return had }
        let out = try await hub.call("artifact_get", ReportInput(projectRef: project, name: ref.name, version: ref.version), as: ReportOutput.self, timeout: .seconds(60))
        let report = Report(title: out.artifact.title, content: out.content, isMarkdown: out.artifact.format == "md", by: out.artifact.by, at: out.artifact.at.flatMap(Timestamp.date))
        if ref.version != nil { reports[key] = report }
        return report
    }

    // MARK: Previews

    /// Opens a preview an agent shares; `restart` starts its server again first.
    public func open(_ preview: PreviewRef, restart: Bool = false) async throws(HubError) -> PreviewAnswer {
        let out = try await hub.call("share_link_open", PreviewInput(name: preview.name, restart: restart ? true : nil), as: PreviewOutput.self, timeout: .seconds(restart ? 90 : 30))
        guard out.stopped != true, let url = out.url.flatMap(URL.init), ["http", "https"].contains(url.scheme?.lowercased()) else {
            return .stopped(why: out.why, restartable: out.restartable == true)
        }
        return .open(url)
    }
}

/// The bot of this workspace a link names, by its id or by its title as lowercase hyphened words; nil for none or two.
extension Workspace {
    public func project(of report: ReportRef, from here: ProjectRef) -> ProjectRef? {
        guard let bot = report.bot else { return here }
        if let match = bots.first(where: { $0.ref.projectId == bot }) { return match.ref }
        let named = bots.filter { Self.slug($0.title) == bot.lowercased() }
        return named.count == 1 ? named[0].ref : nil
    }

    static func slug(_ title: String) -> String {
        var out = ""
        for c in title.lowercased() {
            if c.isASCII, c.isLetter || c.isNumber { out.append(c) } else if !out.isEmpty, out.last != "-" { out.append("-") }
            if out.count >= 40 { break }
        }
        while out.last == "-" { out.removeLast() }
        return out
    }
}

// MARK: - The calls

private struct PullRequestInput: Encodable {
    let repo: String
    let number: Int
}

private struct PullRequestOutput: Decodable {
    struct Row: Decodable {
        struct Author: Decodable { let login: String?; let title: String? }
        struct Checks: Decodable { let state: String? }
        let title: String
        let state: String?
        let url: String?
        let author: Author?
        let checks: Checks?
    }

    let pr: Row
    let additions: Int?
    let deletions: Int?
    let changedFiles: Int?

    var value: PullRequest {
        PullRequest(title: pr.title, state: pr.state.flatMap(PullRequest.State.init), url: pr.url.flatMap(URL.init), author: pr.author?.title ?? pr.author?.login, checks: pr.checks?.state.flatMap(PullRequest.Checks.init), additions: additions, deletions: deletions, changedFiles: changedFiles)
    }
}

private struct TaskGetInput: Encodable { let taskId: String }

private struct TaskGetOutput: Decodable {
    struct Row: Decodable {
        struct Result: Decodable { let tail: String?; let prUrl: String? }
        let title: String
        let state: String?
        let startedAt: String?
        let endedAt: String?
        let queuedReason: String?
        let result: Result?

        var value: AgentWork {
            AgentWork(title: title, state: state.flatMap(AgentWork.State.init), startedAt: startedAt.flatMap(Timestamp.date), endedAt: endedAt.flatMap(Timestamp.date), queuedReason: queuedReason, result: result?.tail, pullRequest: result?.prUrl.flatMap(URL.init))
        }
    }

    let task: Row
}

private struct ChangedFilesOutput: Decodable {
    let files: [ChangedFile]
    let total: Int
}

private struct DiffInput: Encodable {
    let repo: String
    let number: Int
    let path: String
    let offset: Int
    let limit: Int
}

private struct DiffOutput: Decodable {
    let lines: [DiffLine]
    let nextOffset: Int?
}

private struct FileInput: Encodable {
    let projectRef: ProjectRef
    let attachmentId: String
    let offset: Int
    let length: Int
}

private struct FileOutput: Decodable {
    let name: String?
    let bytes: Int
    let dataB64: String
    let offset: Int?
}

private struct ReportInput: Encodable {
    let projectRef: ProjectRef
    let name: String
    let version: Int?
}

private struct ReportOutput: Decodable {
    struct Version: Decodable {
        let title: String
        let format: String
        let by: String?
        let at: String?
    }

    let artifact: Version
    let content: String
}

private struct PreviewInput: Encodable {
    let name: String
    let restart: Bool?
}

private struct PreviewOutput: Decodable {
    let url: String?
    let stopped: Bool?
    let restartable: Bool?
    let why: String?
}
