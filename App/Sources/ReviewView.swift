import SwiftUI
import MarkdownRenderer

// The whole window frame, title bar included. Applied explicitly when the window
// appears: AppKit sizes a new document window from the last one it showed and ignores
// the scene's `defaultSize`, so a review would otherwise open at the markdown window's
// narrower frame.
let reviewWindowSize = NSSize(width: 2081, height: 1437)

// The comments sidebar's opening width, also placed by hand: the diff's layout priority
// makes `HSplitView` open the sidebar at its minimum width, whatever its ideal.
let reviewSidebarWidth = 460.0

/// Window content for a repo review: the split diff on the left, the same comments
/// sidebar documents use on the right.
struct ReviewView: View {
    @StateObject private var model: ReviewModel
    @State private var window = WeakWindow()
    @AppStorage("pageZoom") private var pageZoom = 1.0
    @AppStorage("showReviewComments") private var showComments = true

    init(requestURL: URL) {
        _model = StateObject(wrappedValue: ReviewModel(requestURL: requestURL))
    }

    var body: some View {
        HSplitView {
            // The diff takes every spare point: two columns of code need the width far
            // more than a column of comments does.
            content
                .frame(minWidth: 520, maxWidth: .infinity, maxHeight: .infinity)
                .layoutPriority(1)
            if showComments {
                CommentsSidebar(store: model.store)
                    .frame(minWidth: minSidebarWidth, idealWidth: reviewSidebarWidth, maxWidth: reviewSidebarWidth, maxHeight: .infinity)
                    .onAppear { applyDefaultSidebarWidth() }
            }
        }
        .frame(minWidth: 640, minHeight: 360)
        .navigationTitle(model.root.lastPathComponent)
        .navigationSubtitle(subtitle)
        .toolbar {
            Button {
                NSWorkspace.shared.activateFileViewerSelecting([model.root])
            } label: {
                Label("Show in Finder", systemImage: "folder")
            }
            .help("Show the repository in Finder")
            Button {
                model.refresh()
            } label: {
                Label("Refresh", systemImage: "arrow.clockwise")
            }
            .help("Re-run the diff")
            Button {
                pageZoom = Zoom.zoomedOut(pageZoom)
            } label: {
                Label("Zoom Out", systemImage: "minus.magnifyingglass")
            }
            .help("Zoom Out")
            Button {
                pageZoom = Zoom.zoomedIn(pageZoom)
            } label: {
                Label("Zoom In", systemImage: "plus.magnifyingglass")
            }
            .help("Zoom In")
            Button {
                showComments.toggle()
            } label: {
                Label("Comments", systemImage: "text.bubble")
            }
            .help(showComments ? "Hide comments" : "Show comments")
        }
        .focusedSceneValue(\.refreshReview, RefreshReviewAction { model.refresh() })
        .background(WindowAccessor { resolved in
            window.value = resolved
            if let resolved {
                applyDefaultSize(to: resolved)
                applyDefaultSidebarWidth()
            }
        })
        // Coming back to the window is the moment the reader wants current state; it
        // also picks up a base changed by re-running `peekaboo diff <base>`.
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { note in
            if let key = note.object as? NSWindow, key === window.value { model.refresh() }
        }
        .onChange(of: model.store.pending) { pending in
            if pending != nil { showComments = true }
        }
        .onChange(of: model.store.selectedThreadID) { id in
            if id != nil { showComments = true }
        }
        .task { model.start() }
    }

    /// Resizes about the top-left corner, shrinking to fit a smaller screen.
    private func applyDefaultSize(to window: NSWindow) {
        guard !window.styleMask.contains(.fullScreen) else { return }
        var frame = window.frame
        let top = frame.maxY
        frame.size = reviewWindowSize
        if let visible = window.screen?.visibleFrame {
            frame.size.width = min(frame.size.width, visible.width)
            frame.size.height = min(frame.size.height, visible.height)
            frame.origin.x = min(max(frame.origin.x, visible.minX), visible.maxX - frame.size.width)
            frame.origin.y = min(max(top - frame.size.height, visible.minY), visible.maxY - frame.size.height)
        } else {
            frame.origin.y = top - frame.size.height
        }
        window.setFrame(frame, display: true)
    }

    /// Runs when the window resolves and each time the sidebar is shown again. Deferred a
    /// turn because the split view has not laid out its panes when either caller runs.
    private func applyDefaultSidebarWidth() {
        DispatchQueue.main.async {
            guard let split = window.value?.contentView?.firstDescendant(NSSplitView.self),
                  split.arrangedSubviews.count == 2 else { return }
            split.setPosition(split.bounds.width - split.dividerThickness - reviewSidebarWidth, ofDividerAt: 0)
        }
    }

    private var subtitle: String {
        guard let base = model.base else { return "" }
        let on = model.head.map { "on \($0.label) " } ?? ""
        return "\(on)against \(base.label)"
    }

    @ViewBuilder private var content: some View {
        // The web view stays mounted once there is something to show: an error from a
        // later refresh (say, mid-rebase) must not throw away the page and its scroll
        // position, so it is laid over the top instead.
        ZStack(alignment: .top) {
            if model.snapshot != nil {
                DiffWebView(model: model)
            } else if model.error == nil {
                ProgressView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            if let error = model.error {
                Label(error, systemImage: "exclamationmark.triangle")
                    .font(.callout)
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(.regularMaterial)
            }
        }
    }
}

private extension NSView {
    func firstDescendant<T: NSView>(_ type: T.Type) -> T? {
        for view in subviews {
            if let match = (view as? T) ?? view.firstDescendant(type) { return match }
        }
        return nil
    }
}
