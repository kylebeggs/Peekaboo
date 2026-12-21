import SwiftUI
import MarkdownRenderer

/// The native comment panel: lists threads, hosts the new-comment input, and
/// drives scroll-to-highlight. All persistence and anchoring live in `CommentStore`.
struct CommentsSidebar: View {
    @ObservedObject var store: CommentStore

    @State private var pendingText = ""
    @FocusState private var pendingFocused: Bool

    private var groups: (general: [CommentThread], inline: [CommentThread]) {
        CommentOrdering.grouped(store.threads, documentOrder: store.inlineDocumentOrder)
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            if store.pending != nil { pendingCard }
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 8) {
                        let ordered = groups
                        if ordered.general.isEmpty && ordered.inline.isEmpty && store.pending == nil {
                            emptyState
                        }
                        ForEach(ordered.general, id: \.id) { card($0) }
                        if !ordered.general.isEmpty && !ordered.inline.isEmpty {
                            Divider().padding(.vertical, 4)
                        }
                        ForEach(Array(ordered.inline.enumerated()), id: \.element.id) { index, thread in
                            // Diff reviews only: a label wherever the file changes.
                            if let file = thread.anchor?.location?.file,
                               index == 0 || ordered.inline[index - 1].anchor?.location?.file != file {
                                FileLabel(path: file)
                            }
                            card(thread)
                        }
                    }
                    .padding(8)
                }
                .onChange(of: store.selectedThreadID) { id in
                    guard let id else { return }
                    withAnimation { proxy.scrollTo(id, anchor: .center) }
                }
            }
        }
        .frame(minWidth: minSidebarWidth)
        .background(.background)
    }

    @ViewBuilder
    private func card(_ thread: CommentThread) -> some View {
        ThreadCard(
            store: store,
            thread: thread,
            isSelected: store.selectedThreadID == thread.id,
            isOutdated: store.outdatedIDs.contains(thread.id),
            elsewhere: store.elsewhere[thread.id])
            .id(thread.id)
    }

    private var header: some View {
        HStack {
            Text("Comments").font(.headline)
            Spacer()
            Button {
                store.beginGeneralComment()
                pendingFocused = true
            } label: {
                Label("Add general comment", systemImage: "plus.bubble")
            }
            .labelStyle(.iconOnly)
            .help("Add a general comment")
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
    }

    private var emptyState: some View {
        VStack(spacing: 6) {
            Image(systemName: "bubble.left.and.bubble.right")
                .font(.title)
                .foregroundStyle(.secondary)
            Text(store.isDiffReview
                 ? "Click a line number or select code to comment, or add a general comment."
                 : "Select text in the document to comment, or add a general comment.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .padding(.vertical, 24)
        .padding(.horizontal, 12)
    }

    private var pendingCard: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let anchor = store.pending?.anchor {
                QuoteView(anchor: anchor)
            } else {
                Label("General comment", systemImage: "doc.text")
                    .font(.caption).foregroundStyle(.secondary)
            }
            TextField("Comment…", text: $pendingText, axis: .vertical)
                .textFieldStyle(.roundedBorder)
                .lineLimit(2...6)
                .focused($pendingFocused)
            HStack {
                Spacer()
                Button("Cancel") {
                    store.cancelPending()
                    pendingText = ""
                }
                Button("Comment") {
                    store.commitPending(pendingText)
                    pendingText = ""
                }
                .keyboardShortcut(.return, modifiers: .command)
                .disabled(pendingText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(10)
        .background(Color.accentColor.opacity(0.08))
        .overlay(Divider(), alignment: .bottom)
        .onAppear { pendingFocused = true }
    }
}

// Cards hold the store without observing it: their inputs are the thread and these flags,
// so a store publish (selection, outdated set, document order) re-evaluates only the cards
// whose inputs actually changed instead of every card in the sidebar.
private struct ThreadCard: View {
    let store: CommentStore
    let thread: CommentThread
    let isSelected: Bool
    let isOutdated: Bool
    /// Where the thread lives when that is not the comparison on screen. Such a thread
    /// has no place in the page either, so it is shown the way an outdated one is.
    let elsewhere: String?

    private var isUnplaced: Bool { isOutdated || elsewhere != nil }

    @State private var replyText = ""
    @State private var isExpanded = false

    // Derived from status rather than stored, so a thread resolved from outside the app
    // (an agent editing the sidecar) collapses on reload just like one resolved here.
    private var isCollapsed: Bool { thread.status == .resolved && !isExpanded }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            headerRow
            quote
            if isCollapsed {
                preview
            } else {
                messages
                replyRow
                actionRow
            }
        }
        .padding(10)
        .background(cardBackground)
        .overlay(cardBorder)
        .opacity(thread.status == .resolved ? 0.7 : 1)
        .animation(.easeInOut(duration: 0.15), value: isCollapsed)
        .onTapGesture { store.selectThread(thread.id) }
        // Without this, expand → Reopen → Resolve would leave the resolved thread expanded.
        .onChange(of: thread.status) { _ in isExpanded = false }
    }

    @ViewBuilder private var headerRow: some View {
        HStack(spacing: 6) {
            if thread.status == .resolved {
                Button { isExpanded.toggle() } label: {
                    Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                        .frame(width: 12)
                }
                .buttonStyle(.borderless)
                .help(isExpanded ? "Collapse thread" : "Expand thread")
            }
            Image(systemName: thread.kind == .inline ? "text.quote" : "doc.text")
                .foregroundStyle(.secondary)
            if thread.status == .resolved {
                Tag(text: "resolved", color: .green)
            } else if let elsewhere, thread.kind == .inline {
                Tag(text: elsewhere, color: .blue)
            } else if isOutdated && thread.kind == .inline {
                Tag(text: "outdated", color: .orange)
            }
            Spacer()
            if thread.kind == .inline && !isUnplaced {
                Button { store.scrollTo(thread.id) } label: {
                    Image(systemName: "scope")
                }
                .buttonStyle(.borderless)
                .help("Jump to highlight")
            }
            // The action row (and its trash) is hidden while collapsed; surface delete here.
            if isCollapsed {
                deleteButton
            }
        }
    }

    @ViewBuilder private var quote: some View {
        if thread.kind == .inline, let anchor = thread.anchor {
            QuoteView(anchor: anchor, lineLimit: isCollapsed ? 1 : 3)
                .opacity(isUnplaced ? 0.5 : 1)
        }
    }

    // Native Text only: a rich body renders in a WKWebView, which can't be clamped to two lines.
    @ViewBuilder private var preview: some View {
        if let first = thread.messages.first {
            Group {
                if !CommentMarkdown.needsWebRendering(first.body),
                   let attributed = store.renderCache.attributedBody(for: first.body) {
                    Text(attributed)
                } else {
                    Text(first.body.split(whereSeparator: \.isWhitespace).joined(separator: " "))
                }
            }
            .font(.callout)
            .lineLimit(2)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var messages: some View {
        ForEach(Array(thread.messages.enumerated()), id: \.offset) { index, message in
            MessageView(store: store, threadID: thread.id, index: index, message: message)
        }
    }

    private var replyRow: some View {
        HStack(spacing: 6) {
            TextField("Reply…", text: $replyText, axis: .vertical)
                .textFieldStyle(.roundedBorder)
                .lineLimit(1...4)
            Button("Reply") {
                store.addReply(to: thread.id, body: replyText)
                replyText = ""
            }
            .disabled(replyText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
    }

    private var actionRow: some View {
        HStack {
            if thread.status == .open {
                Button("Resolve") { store.setStatus(.resolved, for: thread.id) }
            } else {
                Button("Reopen") { store.setStatus(.open, for: thread.id) }
            }
            Spacer()
            deleteButton
        }
        .font(.caption)
    }

    private var deleteButton: some View {
        Button(role: .destructive) { store.delete(thread.id) } label: {
            Image(systemName: "trash")
        }
        .buttonStyle(.borderless)
        .help("Delete comment")
    }

    private var cardBackground: some View {
        RoundedRectangle(cornerRadius: 8)
            .fill(isSelected ? Color.accentColor.opacity(0.12) : Color.secondary.opacity(0.06))
    }

    private var cardBorder: some View {
        RoundedRectangle(cornerRadius: 8)
            .stroke(isSelected ? Color.accentColor.opacity(0.6) : .clear, lineWidth: 1)
    }
}

private struct QuoteView: View {
    let anchor: CommentAnchor
    var lineLimit = 3

    var body: some View {
        Group {
            if let location = anchor.location {
                // A diff anchor quotes code: keep its line breaks and say where it is.
                VStack(alignment: .leading, spacing: 2) {
                    Text(Self.caption(location))
                        .font(.caption2)
                    Text(anchor.quote)
                        .font(.caption.monospaced())
                        .lineLimit(lineLimit)
                }
            } else {
                Text(anchor.quote.split(whereSeparator: \.isWhitespace).joined(separator: " "))
                    .font(.callout)
                    .italic()
                    .lineLimit(lineLimit)
            }
        }
        .padding(.leading, 8)
        .overlay(Rectangle().frame(width: 3).foregroundStyle(.secondary), alignment: .leading)
        .foregroundStyle(.secondary)
    }

    private static func caption(_ location: CommentLocation) -> String {
        let lines = location.endLine > location.line ? "\(location.line)–\(location.endLine)" : "\(location.line)"
        return "line \(lines)" + (location.side == .old ? " · before" : "")
    }
}

/// Heads a run of threads on the same file in a diff review.
private struct FileLabel: View {
    let path: String
    var body: some View {
        Text(path)
            .font(.caption.monospaced())
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .truncationMode(.head)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.top, 4)
            .padding(.horizontal, 2)
            .help(path)
    }
}

private struct MessageView: View {
    let store: CommentStore
    let threadID: String
    let index: Int
    let message: CommentMessage

    @State private var isEditing = false
    @State private var editText = ""
    @FocusState private var editFocused: Bool

    private var isEditable: Bool { message.speaker == CommentStore.localSpeaker }

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
                Text(message.speaker).font(.caption).bold()
                Text(message.timestamp).font(.caption2).foregroundStyle(.secondary)
                Spacer()
                if isEditable && !isEditing {
                    Button { beginEdit() } label: {
                        Image(systemName: "pencil")
                    }
                    .buttonStyle(.borderless)
                    .help("Edit comment")
                }
            }
            if isEditing {
                editor
            } else {
                CommentBodyView(text: message.body, cache: store.renderCache)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var editor: some View {
        VStack(alignment: .leading, spacing: 6) {
            TextField("Comment…", text: $editText, axis: .vertical)
                .textFieldStyle(.roundedBorder)
                .lineLimit(1...6)
                .focused($editFocused)
            HStack {
                Spacer()
                Button("Cancel") { isEditing = false }
                Button("Save") { commitEdit() }
                    .keyboardShortcut(.return, modifiers: .command)
                    .disabled(editText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            .font(.caption)
        }
    }

    private func beginEdit() {
        editText = message.body
        isEditing = true
        editFocused = true
    }

    private func commitEdit() {
        store.editMessage(in: threadID, at: index, body: editText)
        isEditing = false
    }
}

private struct Tag: View {
    let text: String
    let color: Color
    var body: some View {
        Text(text)
            .font(.caption2).bold()
            .padding(.horizontal, 6).padding(.vertical, 2)
            .background(Capsule().fill(color.opacity(0.18)))
            .foregroundStyle(color)
    }
}
