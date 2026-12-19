import AppKit
import Combine
import CryptoKit
import MarkdownRenderer

/// Owns one repo review: runs git, renders the diff, tracks which files are viewed,
/// and keeps comment anchors located as the working tree changes underneath.
///
/// The flow on every refresh: git → parse → per-file bodies (cached by patch) on a
/// background queue, then on main the bodies are wrapped with their Viewed state into
/// a ``Snapshot`` the web view diffs against what it last pushed.
@MainActor
final class ReviewModel: ObservableObject {
    struct RenderedFile: Equatable {
        let id: String
        /// Changes exactly when the file's `<details>` element must be replaced.
        let key: String
        let html: String
    }

    struct Snapshot: Equatable {
        var summary: String
        var files: [RenderedFile]
    }

    /// A commented line range to mark in the page.
    struct Marker: Equatable, Encodable {
        let thread: String
        let file: String
        let side: String
        let start: Int
        let end: Int
        let resolved: Bool
    }

    @Published private(set) var snapshot: Snapshot?
    @Published private(set) var markers: [Marker] = []
    @Published private(set) var base: GitRunner.Base?
    @Published private(set) var head: GitRunner.Head?
    @Published private(set) var error: String?
    @Published private(set) var isRefreshing = false

    let root: URL
    let store: CommentStore

    private let requestURL: URL
    private let worker: ReviewWorker
    private var watcher: RepoWatcher?
    private var storeSubscription: AnyCancellable?
    private var started = false
    private var inFlight = false
    private var pending = false

    private var result: ReviewWorker.Output?
    /// Path → the `changeDigest` the file had when it was marked viewed. A file whose
    /// changes have moved on since no longer matches and shows as unviewed again.
    private var viewed: [String: String]
    private var forceLoaded: Set<String> = []
    /// Path → the old-side lines the reader has revealed beyond the hunks. Old-side
    /// because the base stands still while the working tree is edited. Dropped when the
    /// base moves.
    private var expanded: [String: IndexSet] = [:]
    /// Path → lines kept revealed because an open comment is on them. Separate from
    /// `expanded` so that collapsing a file does not orphan its comments.
    private var pinned: [String: IndexSet] = [:]

    init(requestURL: URL) {
        self.requestURL = requestURL
        root = ReviewSession.repoRoot(forRequest: requestURL)
        store = CommentStore(repoRoot: root)
        worker = ReviewWorker(root: root, requestURL: requestURL)
        viewed = Self.loadViewed(root)
    }

    deinit {
        watcher?.stop()
    }

    /// First refresh plus the live-refresh watcher. Idempotent.
    func start() {
        guard !started else { return }
        started = true
        watcher = RepoWatcher(root: root) { [weak self] in self?.refresh() }
        // Anchors are re-resolved when threads change (a comment added here, or a
        // reply/resolve written by an agent), not only when the diff does.
        storeSubscription = store.$threads
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.resolveAnchors() }
        refresh()
    }

    // MARK: - Refresh

    /// Re-runs git and re-renders whatever changed. Calls made while one is running
    /// collapse into a single follow-up run, so a burst of file events (a build, a
    /// branch switch) costs at most two.
    func refresh() {
        guard !inFlight else {
            pending = true
            return
        }
        inFlight = true
        isRefreshing = true
        let input = ReviewWorker.Input(
            forceLoaded: forceLoaded, revealed: expanded.merging(pinned) { $0.union($1) },
            revealedBase: base?.sha, previous: result?.signature)
        worker.run(input) { [weak self] outcome in
            guard let self else { return }
            self.inFlight = false
            self.isRefreshing = false
            switch outcome {
            case .failure(let failure):
                self.error = failure.localizedDescription
            case .success(nil):
                break // nothing changed since the last run
            case .success(let output?):
                self.error = nil
                self.adopt(output)
            }
            if self.pending {
                self.pending = false
                self.refresh()
            }
        }
    }

    private func adopt(_ output: ReviewWorker.Output) {
        if base?.sha != output.base.sha {
            expanded = [:]
            pinned = [:]
        }
        result = output
        base = output.base
        head = output.head
        store.setDiffContext(DiffContext(repo: root.path, base: output.base.ref, baseSHA: output.base.sha))

        // Drop Viewed marks whose file changed or left the diff.
        let current = Dictionary(output.files.map { ($0.diff.path, $0.changeDigest) }, uniquingKeysWith: { first, _ in first })
        let stillViewed = viewed.filter { current[$0.key] == $0.value }
        if stillViewed != viewed {
            viewed = stillViewed
            saveViewed()
        }
        forceLoaded.formIntersection(current.keys)
        expanded = expanded.filter { current[$0.key] != nil }

        var notices: [String] = []
        if let notice = output.base.notice { notices.append(notice) }
        notices.append(contentsOf: output.notices)
        let previous = Dictionary(uniqueKeysWithValues: (snapshot?.files ?? []).map { ($0.id, $0) })
        snapshot = Snapshot(
            summary: DiffRenderer.summaryHTML(files: output.files.map(\.diff), base: output.base.label, head: output.head.label, notices: notices),
            files: output.files.map { file in
                let key = self.key(for: file)
                // Reuse the assembled element when nothing about it changed: the
                // strings are large and `==` on the snapshot is how the web view
                // decides what to send.
                if let old = previous[file.id], old.key == key { return old }
                return RenderedFile(id: file.id, key: key, html: DiffRenderer.fileHTML(
                    file.diff, id: file.id, body: file.body, viewed: isViewed(file), context: contextControl(file)))
            })
        resolveAnchors()
    }

    private func isViewed(_ file: ReviewWorker.File) -> Bool {
        viewed[file.diff.path] == file.changeDigest
    }

    private func key(for file: ReviewWorker.File) -> String {
        file.bodyKey + "|" + contextControl(file).rawValue + (isViewed(file) ? "|viewed" : "")
    }

    private func contextControl(_ file: ReviewWorker.File) -> DiffRenderer.ContextControl {
        if expanded[file.diff.path] != nil { return .collapse }
        return file.canExpandAll ? .expand : .none
    }

    // MARK: - Page actions

    /// The page toggled a file's Viewed checkbox (and has already collapsed or opened
    /// it). Returns the file's new key so the web view can record the element as
    /// current instead of replacing it with an identical one.
    func setViewed(_ viewedNow: Bool, fileID: String) -> String? {
        guard let file = result?.files.first(where: { $0.id == fileID }) else { return nil }
        viewed[file.diff.path] = viewedNow ? file.changeDigest : nil
        saveViewed()
        let key = key(for: file)
        if let index = snapshot?.files.firstIndex(where: { $0.id == fileID }) {
            snapshot?.files[index] = RenderedFile(id: fileID, key: key, html: DiffRenderer.fileHTML(
                file.diff, id: fileID, body: file.body, viewed: viewedNow, context: contextControl(file)))
        }
        return key
    }

    /// "Load diff" on a file that was too large to render by default.
    func loadFile(_ fileID: String) {
        guard let file = result?.files.first(where: { $0.id == fileID }) else { return }
        forceLoaded.insert(file.diff.path)
        refresh()
    }

    /// An expand button: reveals `oldLines` of a file, by old-side number.
    func expand(fileID: String, oldLines: ClosedRange<Int>) {
        guard let file = result?.files.first(where: { $0.id == fileID }) else { return }
        expanded[file.diff.path, default: IndexSet()].insert(integersIn: oldLines)
        refresh()
    }

    /// "Expand all": reveals everything, including lines that leave the hunks later.
    func expandAll(fileID: String) {
        guard let file = result?.files.first(where: { $0.id == fileID }), file.canExpandAll else { return }
        expanded[file.diff.path] = ReviewWorker.allLines
        refresh()
    }

    /// Back to git's own context, except around open comments.
    func collapse(fileID: String) {
        guard let file = result?.files.first(where: { $0.id == fileID }) else { return }
        expanded[file.diff.path] = nil
        refresh()
    }

    /// Starts a comment on lines `start...end` of one side of a file.
    func beginComment(fileID: String, side: DiffSide, start: Int, end: Int) {
        guard let file = result?.files.first(where: { $0.id == fileID }),
              let anchor = DiffAnchors.anchor(in: file.shown, side: side, start: start, end: end) else { return }
        store.beginInlineComment(anchor)
    }

    // MARK: - Anchors

    /// Locates every line-anchored thread in the current diff. Threads whose lines are
    /// found get a marker in the page and a position for the sidebar's ordering; the
    /// rest are reported as outdated. An open thread on lines outside the hunks (made
    /// after expanding) pins them, which takes one more refresh to show.
    private func resolveAnchors() {
        guard let files = result?.files else { return }
        let diffs = files.map(\.diff)
        var located: [(marker: Marker, fileIndex: Int)] = []
        var outdated: [String] = []
        var pins: [String: IndexSet] = [:]
        var whole: [Int: FileDiff] = [:]
        func full(_ index: Int) -> FileDiff? {
            if let known = whole[index] { return known }
            guard let old = files[index].old else { return nil }
            let diff = diffs[index].revealing(ReviewWorker.allLines, old: old)
            whole[index] = diff
            return diff
        }
        for thread in store.inlineThreads {
            guard let anchor = thread.anchor, let found = DiffAnchors.resolve(anchor, in: diffs, full: full) else {
                outdated.append(thread.id)
                continue
            }
            if !found.hidden.isEmpty {
                let file = files[found.fileIndex]
                if thread.status == .open {
                    pins[file.diff.path, default: IndexSet()].formUnion(found.hidden)
                } else if !file.shown.lines(on: found.side).contains(where: { $0.number == found.line }) {
                    // Settled and folded away: not worth reopening the code for.
                    outdated.append(thread.id)
                    continue
                }
            }
            located.append((Marker(
                thread: thread.id, file: files[found.fileIndex].id, side: found.side.rawValue,
                start: found.line, end: found.endLine, resolved: thread.status == .resolved), found.fileIndex))
        }
        located.sort { ($0.fileIndex, $0.marker.start) < ($1.fileIndex, $1.marker.start) }
        let newMarkers = located.map(\.marker)
        if newMarkers != markers { markers = newMarkers }
        store.setOutdated(outdated, order: newMarkers.map(\.thread))
        if pins != pinned {
            pinned = pins
            refresh()
        }
    }

    // MARK: - Viewed persistence

    private static func viewedURL(_ root: URL) -> URL {
        root.appendingPathComponent(ReviewSession.directoryName, isDirectory: true)
            .appendingPathComponent("viewed.json")
    }

    private static func loadViewed(_ root: URL) -> [String: String] {
        guard let data = try? Data(contentsOf: viewedURL(root)),
              let decoded = try? JSONDecoder().decode([String: String].self, from: data) else { return [:] }
        return decoded
    }

    private func saveViewed() {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(viewed) else { return }
        try? data.write(to: Self.viewedURL(root), options: .atomic)
    }
}

/// The background half of a refresh. All state here is touched only on `queue`.
final class ReviewWorker {
    struct Input {
        let forceLoaded: Set<String>
        /// Path → old-side lines to show beyond the hunks, valid only for `revealedBase`:
        /// against another base the numbers would name other lines.
        let revealed: [String: IndexSet]
        let revealedBase: String?
        /// Signature of the last adopted output; a run that reproduces it reports "no change".
        let previous: String?
    }

    struct File {
        let id: String
        /// As git gave it.
        let diff: FileDiff
        /// `diff` with the revealed context added: what `body` displays.
        let shown: FileDiff
        /// The old side's contents, when the file was rendered and has one.
        let old: String?
        let canExpandAll: Bool
        let changeDigest: String
        let body: String
        /// Identifies `body`: the file's patch, whether it was force-loaded, and what
        /// extra context it shows.
        let bodyKey: String
    }

    /// Every line of any file; revealing clips it to the file at hand.
    static let allLines = IndexSet(integersIn: 1..<Int(Int32.max))

    struct Output {
        let base: GitRunner.Base
        let head: GitRunner.Head
        let files: [File]
        let notices: [String]
        let signature: String
    }

    /// Untracked files beyond this many are not listed; a stray build directory that
    /// is not ignored should not turn a review into ten thousand "added" files.
    private static let untrackedLimit = 200
    private static let untrackedByteLimit = 1024 * 1024

    private let queue = DispatchQueue(label: "com.kylebeggs.peekaboo.review", qos: .userInitiated)
    private let git: GitRunner
    private let requestURL: URL
    private let renderer = DiffRenderer()
    private var rendered: [String: File] = [:]

    init(root: URL, requestURL: URL) {
        git = GitRunner(root: root)
        self.requestURL = requestURL
    }

    func run(_ input: Input, completion: @escaping @MainActor (Result<Output?, Error>) -> Void) {
        queue.async { [self] in
            let outcome = autoreleasepool { Result { try perform(input) } }
            DispatchQueue.main.async { completion(outcome) }
        }
    }

    private func perform(_ input: Input) throws -> Output? {
        // Re-read every time: `peekaboo diff <other-base>` rewrites the request file
        // while this window is open, and the next refresh should follow it.
        let requested = ReviewSession.base(from: (try? String(contentsOf: requestURL, encoding: .utf8)) ?? "")
        let base = try git.resolveBase(requested)
        let head = git.head()
        let raw = try git.diff(against: base.sha)

        var notices: [String] = []
        var untracked = try git.untrackedPaths()
        if untracked.count > Self.untrackedLimit {
            notices.append("\(untracked.count - Self.untrackedLimit) more untracked files are not shown.")
            untracked = Array(untracked.prefix(Self.untrackedLimit))
        }
        let untrackedDiffs = untracked.map { path -> FileDiff in
            let url = git.root.appendingPathComponent(path)
            let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            let data = size <= Self.untrackedByteLimit ? try? Data(contentsOf: url) : nil
            return UnifiedDiff.untracked(path: path, contents: data)
        }

        var hasher = SHA256()
        // The head is hashed too: committing or switching branches can leave the diff
        // itself untouched, and the header would then keep naming the old commit.
        hasher.update(data: Data((base.sha + "\n" + head.label + "\n" + raw).utf8))
        for diff in untrackedDiffs { hasher.update(data: Data(diff.digest.utf8)) }
        for path in input.forceLoaded.sorted() { hasher.update(data: Data(("!" + path).utf8)) }
        let revealed = input.revealedBase == base.sha ? input.revealed : [:]
        for (path, lines) in revealed.sorted(by: { $0.key < $1.key }) {
            hasher.update(data: Data(("+" + path + "\n" + Self.describe(lines)).utf8))
        }
        let signature = hasher.finalize().map { String(format: "%02x", $0) }.joined()
        if signature == input.previous { return nil }

        let diffs = (UnifiedDiff.parse(raw) + untrackedDiffs).sorted { $0.path < $1.path }
        var budget = DiffRenderer.highlightBudget
        var seen: [String: Int] = [:]
        var live: Set<String> = []
        let files = diffs.map { diff -> File in
            // The id is the element's DOM id, so it must be stable across refreshes
            // (hence the path, not the position) and unique (a type change yields two
            // blocks for one path).
            var id = "f" + SHA256.hash(data: Data(diff.path.utf8)).prefix(8).map { String(format: "%02x", $0) }.joined()
            seen[id, default: 0] += 1
            if let count = seen[id], count > 1 { id += "-\(count)" }
            live.insert(id)

            let extra = revealed[diff.path] ?? IndexSet()
            // Expanded context counts towards the row limit, but a file that is being
            // read must not turn into "Large diffs are not rendered" for it.
            let force = input.forceLoaded.contains(diff.path) || !extra.isEmpty
            let bodyKey = diff.digest + (force ? "|loaded" : "") + (extra.isEmpty ? "" : "|" + Self.describe(extra))
            if let cached = rendered[id], cached.bodyKey == bodyKey { return cached }

            let (old, new) = contents(diff, base: base, force: force)
            let shown = old.map { diff.revealing(extra, old: $0) } ?? diff
            let body = renderer.body(for: shown, old: old, new: new, forceLoad: force, budget: &budget)
            let file = File(id: id, diff: diff, shown: shown, old: old,
                            canExpandAll: DiffRenderer.canExpandAll(shown, old: old),
                            changeDigest: diff.changeDigest, body: body.html, bodyKey: bodyKey)
            // A body that missed out on highlighting only because this refresh's
            // budget ran out is not cached, so the next refresh tries again.
            rendered[id] = body.highlightDeferred ? nil : file
            return file
        }
        rendered = rendered.filter { live.contains($0.key) }
        return Output(base: base, head: head, files: files, notices: notices, signature: signature)
    }

    private static func describe(_ lines: IndexSet) -> String {
        lines.rangeView.map { "\($0.lowerBound)-\($0.upperBound)" }.joined(separator: ",")
    }

    private func contents(_ diff: FileDiff, base: GitRunner.Base, force: Bool) -> (old: String?, new: String?) {
        var old: String?
        var new: String?
        if renderer.wantsContents(diff, forceLoad: force) {
            if let path = diff.oldPath, Self.isRegularFile(diff.oldMode) {
                old = git.contents(of: path, at: base.sha)
            }
            if let path = diff.newPath, Self.isRegularFile(diff.newMode) {
                new = try? String(contentsOf: git.root.appendingPathComponent(path), encoding: .utf8)
            }
        }
        return (old, new)
    }

    /// Symlinks and submodules have a "content" that is a path or a commit id, not
    /// source to highlight. A nil mode is an untracked file, which is always regular.
    private static func isRegularFile(_ mode: String?) -> Bool {
        mode == nil || mode == "100644" || mode == "100755"
    }
}
