import AppKit
import SwiftUI

/// Shows the start window whenever the app is activated with nothing to open: a bare
/// launch, or a Dock click with no windows up.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private let startWindow = StartWindowController()

    // Not `applicationOpenUntitledFile`: SwiftUI's own delegate never forwards it.
    func applicationDidFinishLaunching(_ notification: Notification) {
        // False when the launch is opening a document or restoring windows.
        guard notification.userInfo?[NSApplication.launchIsDefaultUserInfoKey] as? Bool ?? true else { return }
        showStartWindow()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        guard !hasVisibleWindows, !sender.windows.contains(where: \.isMiniaturized) else { return true }
        showStartWindow()
        return false
    }

    func showStartWindow() { startWindow.show() }
}

/// An AppKit window rather than a SwiftUI `Window` scene: a scene is opened by SwiftUI at
/// every launch, including one that is opening a document.
@MainActor
final class StartWindowController {
    private lazy var window = makeWindow()

    func show() {
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    private func makeWindow() -> NSWindow {
        let window = NSWindow(contentViewController: NSHostingController(rootView: StartView()))
        window.title = "Welcome to Peekaboo"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.styleMask = [.titled, .closable, .fullSizeContentView]
        window.isMovableByWindowBackground = true
        window.isReleasedWhenClosed = false
        window.isRestorable = false
        // With "prefer tabs: always" set, documents would otherwise open as tabs of this window.
        window.tabbingMode = .disallowed
        window.center()
        // Closes once a document is up, not when a button is clicked: cancelling the
        // panel, or picking a folder that is not a repository, comes back here.
        NotificationCenter.default.addObserver(
            forName: NSWindow.didBecomeMainNotification, object: nil, queue: .main
        ) { [weak window] note in
            MainActor.assumeIsolated {
                guard let window, let other = note.object as? NSWindow, other !== window,
                      !NSDocumentController.shared.documents.isEmpty else { return }
                window.close()
            }
        }
        return window
    }
}

private struct StartView: View {
    var body: some View {
        VStack(spacing: 24) {
            VStack(spacing: 8) {
                Image(nsImage: NSApp.applicationIconImage)
                    .resizable()
                    .frame(width: 96, height: 96)
                    .accessibilityHidden(true)
                Text("Peekaboo")
                    .font(.largeTitle.bold())
            }
            VStack(spacing: 10) {
                StartButton(title: "Open File…", detail: "Read and comment on a Markdown or source file",
                            symbol: "doc.richtext") {
                    NSDocumentController.shared.openDocument(nil)
                }
                StartButton(title: "Review Repository…", detail: "Review a git folder’s changes as a diff",
                            symbol: "arrow.triangle.branch") {
                    ReviewSession.chooseRepository()
                }
            }
        }
        .padding(.horizontal, 36)
        .padding(.top, 40)
        .padding(.bottom, 36)
        .frame(width: 440)
    }
}

private struct StartButton: View {
    let title: String
    let detail: String
    let symbol: String
    let action: () -> Void
    @State private var isHovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 14) {
                Image(systemName: symbol)
                    .font(.title2)
                    .foregroundStyle(Color.accentColor)
                    .frame(width: 28)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.headline)
                    Text(detail).font(.callout).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
            }
            .padding(14)
            .background(RoundedRectangle(cornerRadius: 10).fill(Color.primary.opacity(isHovering ? 0.1 : 0.05)))
            .contentShape(RoundedRectangle(cornerRadius: 10))
        }
        .buttonStyle(.plain)
        .onHover { isHovering = $0 }
    }
}
