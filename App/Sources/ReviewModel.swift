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
    /// The branch shown in place of the working tree, without checking it out (a
    /// *peek*); nil for the working tree. Held for the life of the window only, so a
    /// review always reopens on the working tree.
    @Published private(set) var shownHead: String?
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
    /// The same, for a peek. Never saved: a look at another branch must not cost the
    /// working-tree review its marks, which `viewed.json` holds one set of.
    private var peekViewed: [String: String] = [:]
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
            revealedBase: base?.sha, previous: result?.signature, head: shownHead)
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
        // Only if it is still the selection: a run started before the reader picked
        // something else must not undo the pick.
        if let dropped = output.droppedHead, dropped == shownHead { shownHead = nil }
        if base?.sha != output.base.sha {
            expanded = [:]
            pinned = [:]
        }
        if result?.peek?.ref != output.peek?.ref { peekViewed = [:] }
        result = output
        base = output.base
        head = output.head

        let current = Dictionary(output.files.map { ($0.diff.path, $0.changeDigest) }, uniquingKeysWith: { first, _ in first })
        // The review file's header and `viewed.json` describe the working-tree review;
        // a peek leaves both as they are.
        if output.peek == nil {
            store.setDiffContext(DiffContext(repo: root.path, base: output.base.ref, baseSHA: output.base.sha))
            // Drop Viewed marks whose file changed or left the diff.
            let stillViewed = viewed.filter { current[$0.key] == $0.value }
            if stillViewed != viewed {
                viewed = stillViewed
                saveViewed()
            }
        }
        forceLoaded.formIntersection(current.keys)
        expanded = expanded.filter { current[$0.key] != nil }

        var notices: [String] = []
        if let notice = output.base.notice { notices.append(notice) }
        notices.append(contentsOf: output.notices)
        if let peek = output.peek {
            notices.append("Showing \(peek.ref) as committed, without checking it out. Comments made here are recorded against this branch.")
        }
        let previous = Dictionary(uniqueKeysWithValues: (snapshot?.files ?? []).map { ($0.id, $0) })
        snapshot = Snapshot(
            summary: DiffRenderer.summaryHTML(
                files: output.files.map(\.diff), base: output.base.label, head: output.head.label,
                notices: notices, refMenus: true),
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
        (result?.peek == nil ? viewed : peekViewed)[file.diff.path] == file.changeDigest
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
        if result?.peek == nil {
            viewed[file.diff.path] = viewedNow ? file.changeDigest : nil
            saveViewed()
        } else {
            peekViewed[file.diff.path] = viewedNow ? file.changeDigest : nil
        }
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
        guard let result, let file = result.files.first(where: { $0.id == fileID }),
              var anchor = DiffAnchors.anchor(in: file.shown, side: side, start: start, end: end) else { return }
        // On a peek neither side is what the review file's header says, so the thread
        // records the two commits itself.
        if let peek = result.peek {
            anchor.location?.comparison = Comparison(
                head: peek.ref, headSHA: peek.sha, base: result.base.ref, baseSHA: result.base.sha)
        }
        store.beginInlineComment(anchor)
    }

    // MARK: - Choosing what to compare

    /// The base the request file names; empty for the default branch.
    var requestedBase: String {
        ReviewSession.base(from: (try? String(contentsOf: requestURL, encoding: .utf8)) ?? "")
    }

    /// Compares against `ref` from now on (empty: the default branch). The request file
    /// is where the base lives, so this lasts exactly as `peekaboo diff <ref>` does.
    func selectBase(_ ref: String) {
        do {
            // In place, as the shell's `printf > file` does it: the file is an open
            // document, and replacing it by rename is a different event to the
            // document system than its contents changing.
            try Data((ref + "\n").utf8).write(to: requestURL)
        } catch {
            self.error = error.localizedDescription
            return
        }
        refresh()
    }

    /// Shows `ref`'s commits in place of the working tree, or the working tree for nil.
    func selectHead(_ ref: String?) {
        guard ref != shownHead else { return }
        shownHead = ref
        refresh()
    }

    /// The repo's branches and the name of the one checked out, for the menus.
    func branches(completion: @escaping @MainActor (GitRunner.Branches, _ checkedOut: String?) -> Void) {
        let git = GitRunner(root: root)
        DispatchQueue.global(qos: .userInitiated).async {
            let branches = git.branches()
            let checkedOut = git.head().branch
            DispatchQueue.main.async { completion(branches, checkedOut) }
        }
    }

    // MARK: - Anchors

    /// Locates every line-anchored thread in the current diff. Threads whose lines are
    /// found get a marker in the page and a position for the sidebar's ordering; the
    /// rest are reported as outdated. An open thread on lines outside the hunks (made
    /// after expanding) pins them, which takes one more refresh to show.
    ///
    /// A thread is only looked for in the comparison it was made on, which is a matter
    /// of branch *name*: the commits move as the branch is worked on, and the quote is
    /// what finds the lines again. A thread made on a peek therefore also belongs to
    /// the working tree once its branch is the one checked out, which is where the
    /// reader meets it again after an agent has checked the branch out to fix it.
    private func resolveAnchors() {
        guard let result else { return }
        let files = result.files
        let diffs = files.map(\.diff)
        var located: [(marker: Marker, fileIndex: Int)] = []
        var outdated: [String] = []
        var elsewhere: [String: String] = [:]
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
            let made = thread.anchor?.location?.comparison?.head
            guard made == result.peek?.ref || (result.peek == nil && made == result.head.branch) else {
                elsewhere[thread.id] = made ?? "working tree"
                continue
            }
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
        store.setOutdated(outdated, order: newMarkers.map(\.thread), elsewhere: elsewhere)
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
        /// A branch to show in place of the working tree; nil for the working tree.
        let head: String?
    }

    /// A branch shown without being checked out, and the commit it named at the time.
    struct Peek: Equatable {
        let ref: String
        let sha: String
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
        /// The new side: what is checked out, or the peeked branch.
        let head: GitRunner.Head
        /// Nil when the new side is the working tree.
        let peek: Peek?
        /// The branch that was asked for and is gone; the working tree is shown instead.
        let droppedHead: String?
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
        var notices: [String] = []
        var peek: Peek?
        var droppedHead: String?
        if let ref = input.head {
            if let sha = git.commit(of: ref) {
                peek = Peek(ref: ref, sha: sha)
            } else {
                droppedHead = ref
                notices.append("“\(ref)” no longer exists; showing the working tree.")
            }
        }
        let base = try git.resolveBase(requested, tip: peek?.sha ?? "HEAD")
        let head = peek.map { GitRunner.Head(branch: $0.ref, sha: $0.sha) } ?? git.head()
        let raw = try git.diff(against: base.sha, to: peek?.sha)

        // Untracked files are part of the working tree, not of any commit.
        var untracked = try peek == nil ? git.untrackedPaths() : []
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
        // itself untouched, and the header would then keep naming the old commit. So is
        // the base's name (two refs can share a merge-base) and whether this is a peek
        // (a branch can hold exactly what the working tree does).
        let shown = peek.map { "peek " + $0.ref + " " + $0.sha } ?? "tree"
        hasher.update(data: Data([base.ref, base.sha, head.label, shown, raw].joined(separator: "\n").utf8))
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

            let (old, new) = contents(diff, base: base, tip: peek?.sha, force: force)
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
        return Output(base: base, head: head, peek: peek, droppedHead: droppedHead,
                      files: files, notices: notices, signature: signature)
    }

    private static func describe(_ lines: IndexSet) -> String {
        lines.rangeView.map { "\($0.lowerBound)-\($0.upperBound)" }.joined(separator: ",")
    }

    /// The new side comes from the commit `tip`, or from disk when there is none.
    private func contents(_ diff: FileDiff, base: GitRunner.Base, tip: String?, force: Bool) -> (old: String?, new: String?) {
        var old: String?
        var new: String?
        if renderer.wantsContents(diff, forceLoad: force) {
            if let path = diff.oldPath, Self.isRegularFile(diff.oldMode) {
                old = git.contents(of: path, at: base.sha)
            }
            if let path = diff.newPath, Self.isRegularFile(diff.newMode) {
                if let tip {
                    new = git.contents(of: path, at: tip)
                } else {
                    new = try? String(contentsOf: git.root.appendingPathComponent(path), encoding: .utf8)
                }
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
