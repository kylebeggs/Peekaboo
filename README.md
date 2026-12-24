<p align="center">
  <img src="App/Assets.xcassets/AppIcon.appiconset/app-icon-512.png" alt="Peekaboo" width="128">
</p>

# Peekaboo

**Read Markdown, comment on it inline, and review your local git changes like a pull request, all in one native macOS app.**

- 📖 **[Markdown viewer](#read-markdown)** — GitHub-style rendering with math, diagrams, and live reload, plus Finder Quick Look previews
- 💬 **[Inline comments on documents](#comment-on-documents)** — select any text and start a thread on it
- 🔍 **[Local repo reviews](#review-a-repos-changes)** — a side-by-side diff of your branch and uncommitted work, with comments on any line, before you push anything
- 🤖 **[Built for coding agents](#hand-comments-to-claude-code)** — comments are plain Markdown files that Claude Code can read, act on, and reply to while you watch

```bash
peekaboo notes.md    # read and comment on a document
peekaboo diff        # review the current repo's changes
```

Everything stays on your Mac: no account, no server, and rendering works offline. Only images a document itself links from the web need a connection.

## What it does

### Read Markdown

Peekaboo renders Markdown the way you'd see it on GitHub, in a real app window or straight from Finder: select a file and press space.

- **GitHub-Flavored Markdown** — tables, task lists, strikethrough, autolinks, footnotes, alerts (`> [!NOTE]`), emoji shortcodes, and heading links
- **Math** via KaTeX — `$inline$`, `$$display$$`, and ` ```math ` fences, with a MathJax fallback
- **Mermaid diagrams** (app only, not Quick Look)
- **Syntax highlighting** for fenced code blocks and whole source files (`.py`, `.swift`, `.jl`, …)
- **Obsidian extras** — wikilinks (`[[Note]]`, `[[Note#Heading|alias]]`, `![[image]]`), foldable callouts, and YAML front matter shown as a table
- **Live reload** — edit in any editor and the window updates on save, keeping your scroll position
- **Built-in editor** — a toolbar toggle switches between the rendered page and the raw Markdown, which saves as you type
- **Light and dark mode**, following the system appearance

### Comment on documents

- **Inline comments** — select text in the rendered page and click **Comment**. The passage is highlighted, and the thread appears in a sidebar beside it.
- **General comments** — for feedback on the document as a whole.
- **Threads** — reply, edit, resolve, reopen, or jump from a comment to the text it is about.
- **Comments follow the text** — they stay attached as the document changes around them, and are marked *outdated* if the quoted text itself changes.

Commenting never changes the document. Threads are saved beside it in a hidden file, `.<name>.review.md`.

### Review a repo's changes

Run `peekaboo diff` inside a git repository to review its changes the way you would a pull request, without pushing anything:

- **What it compares** — the point where your branch left the default branch, against the working tree. Uncommitted edits and new untracked files are included: it is what the PR would contain if you committed right now. Pass a ref to compare against something else: `peekaboo diff HEAD~3`.
- **Switch branches** — click either branch name at the top to change the base, or to look at another branch's changes without checking it out.
- **Expand context** — the arrows on each `@@` bar show 20 more lines above or below, and **Expand all** in a file's header shows the whole file. **Collapse** puts it back; lines with an open comment stay visible.
- **Viewed** — tick a file's Viewed box to collapse it. If that file's changes later differ, it un-views itself, as on GitHub.
- **Comments** — click a line number, or select some code and press **Comment**. Threads appear in the sidebar, grouped by file.
- **Live** — the window follows the working tree, so edits show up as they are saved, without losing your place or your collapsed files.

Comments are stored in `<repo>/.peekaboo/review.md`. A comment stays attached to its lines as the code moves; if the commented line itself is rewritten, the thread is marked *outdated*. The `.peekaboo/` folder ignores itself, so it never shows up in `git status`.

### Hand comments to Claude Code

Comments on documents and on diffs are both saved as plain Markdown, meant to be read and answered by a coding agent. Leave your comments in Peekaboo, then run `/peekaboo-review` in Claude Code or just ask it to address them. On a diff it changes the code; on a document it leaves the text alone unless you ask for edits. Either way it can reply in the same threads, and the open window picks that up live.

The `peekaboo-review` skill in this repo teaches Claude Code the format. To install it for all your projects, run this from the Peekaboo folder:

```bash
mkdir -p ~/.claude/skills
cp -R Skills/peekaboo-review ~/.claude/skills/
```

## Install

There is no prebuilt download; you build it on your own Mac, which takes a minute or so. You need:

- macOS 13 or later
- The full [Xcode](https://developer.apple.com/xcode/) app, version 15 or later (the Command Line Tools alone are not enough). No Apple Developer account is needed: the app is signed locally.
- [Homebrew](https://brew.sh), to install [XcodeGen](https://github.com/yonaskolb/XcodeGen)

```bash
brew install xcodegen
git clone https://github.com/kylebeggs/Peekaboo.git
cd Peekaboo
./Scripts/build.sh
./Scripts/install.sh
```

`build.sh` generates the Xcode project and builds the app; the first run also downloads the Swift dependencies. `install.sh` copies the app to `/Applications` (replacing any earlier copy), registers the Quick Look extension, and installs the `peekaboo` command.

To update, quit Peekaboo, run `git pull`, and run both scripts again.

### Installing with Claude Code

Clone the repo, start `claude` inside it, and paste:

> Install Peekaboo on this Mac by following the Install section of README.md. Check the prerequisites first, and ask me before installing anything that is missing or running anything with sudo. Then go through "Verify the install" and tell me about any step I have to do by hand.

### Verify the install

```bash
ls -d /Applications/Peekaboo.app                       # the app is installed
pluginkit -m -i com.kylebeggs.Peekaboo.QuickLook       # prints a line once Quick Look has registered
peekaboo README.md                                     # opens this file in the app
```

Then select a Markdown file in Finder and press space: it should appear rendered, not as raw text.

### Make it the default Markdown app

Peekaboo does not take over `.md` files on its own. To have double-click open them in it, select a `.md` file in Finder, choose **File > Get Info**, pick Peekaboo under **Open with**, and click **Change All…**.

### Troubleshooting

| Problem | Fix |
| --- | --- |
| `xcodebuild` says it requires Xcode | `sudo xcode-select -s /Applications/Xcode.app`, then `sudo xcodebuild -runFirstLaunch` |
| The build fails with missing files or packages | Delete the build folder, `/tmp/peekaboo-dd` (macOS periodically clears old files out of `/tmp`), and build again |
| Quick Look still shows raw text | Open Peekaboo once, then run `qlmanage -r && qlmanage -r cache`. If that doesn't help, check that Peekaboo is enabled under Quick Look in the Extensions section of System Settings, and that no other Markdown Quick Look extension is |
| `peekaboo: command not found` | `install.sh` puts the command in `/opt/homebrew/bin` or `/usr/local/bin`, whichever is writable; make sure that folder is on your `PATH` |

### Uninstall

Quit Peekaboo, then delete `/Applications/Peekaboo.app` and the `peekaboo` command (`which peekaboo` shows where it is).

## Usage

| To | Do this |
| --- | --- |
| Get to the start window | Open Peekaboo on its own, or **Window > Welcome to Peekaboo** (⇧⌘1); it offers **Open File…** and **Review Repository…** |
| Open a file | `peekaboo file.md`, or right-click it in Finder and choose **Open With > Peekaboo** |
| Comment on a document | Select text and click **Comment** |
| Preview in Finder | Select the file and press space |
| Review a repo's changes | `peekaboo diff` inside the repo, or **File > Review Repository…** (⇧⌘R) |
| Comment on a diff | Click a line number, or select code and click **Comment** |
| Zoom | ⌘+, ⌘−, and ⌘0 |
| Use the full window width | ⌥⌘F |

Markdown files are `.md`, `.markdown`, `.mdown`, `.mkd`, and `.mkdn`.

## Under the hood

- **`App/`** — the SwiftUI app: a `WKWebView` displays the rendered HTML and a file watcher drives live reload. Diff reviews shell out to `git` for the diff itself.
- **`QuickLook/`** — the sandboxed, read-only Quick Look extension. Its pages contain no JavaScript, which is why Mermaid diagrams appear only in the app.
- **`Packages/MarkdownRenderer/`** — the rendering engine both share: a UI-free Swift package that turns Markdown into one self-contained HTML document.

Documents over 2 MB skip math and syntax highlighting to stay within Quick Look's memory budget.

## Development

`Peekaboo.xcodeproj` is generated from `project.yml` by XcodeGen, so change `project.yml` rather than the project. [`CLAUDE.md`](CLAUDE.md) covers the architecture and the constraints worth knowing before changing anything; Claude Code reads it automatically.

Tests live in the Swift package:

```bash
cd Packages/MarkdownRenderer
swift test                                          # all tests
swift test --filter MarkdownRendererTests/testTable # a single test
swift run markdown-render-cli file.md > out.html    # render a file to HTML
```

If the checkout is in iCloud Drive or another synced folder, add `--scratch-path /tmp/peekaboo-spm` to the `swift` commands so build products stay out of it.

```
App/                        SwiftUI app
QuickLook/                  Quick Look extension
Packages/MarkdownRenderer/  shared rendering engine and markdown-render-cli
Scripts/                    build.sh, install.sh, the peekaboo command, make-icons.sh
Skills/                     Claude Code skill for answering review comments
Design/                     source SVG art for the icons
project.yml                 XcodeGen project spec
```

Regenerating the icons with `Scripts/make-icons.sh` also needs `rsvg-convert` (`brew install librsvg`).

## License

Peekaboo is released under the [MIT License](LICENSE). It builds on KaTeX, highlight.js, Mermaid, github-markdown-css, gemoji, Octicons, swift-cmark, MathJaxSwift, and Yams. Their licenses are in [`THIRD_PARTY_LICENSES.md`](THIRD_PARTY_LICENSES.md).
