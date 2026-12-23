---
name: peekaboo-review
description: >-
  Read and act on Peekaboo review comments, in either of two forms: (1) a Markdown
  document with its review sidecar (the hidden `.<base>.review.md` file beside
  it), or (2) a git repository's local diff review (`<repo>/.peekaboo/review.md`,
  written when the user reviews changes with `peekaboo diff`, like a local GitHub
  PR review). Review the document or address the diff comments, and reply to /
  resolve / reopen / add review comments by editing the review file.
  TRIGGER when: user invokes /peekaboo-review, points at a .md file and asks to
  review it, read or respond to its Peekaboo / review comments, resolve or reopen
  a thread, or add an inline or general comment; mentions a Peekaboo review
  sidecar; or says they left comments on the diff / reviewed your changes in
  Peekaboo / asks you to address their review comments and the repo has a
  `.peekaboo/review.md`.
  DO NOT TRIGGER when: the target file ends in `.review.md` (it IS a review file,
  never reviewed on its own); the user wants YOU to perform a fresh code or PR
  review with no Peekaboo review file involved (use /code-review or /review); or
  the request is unrelated to Peekaboo review comments.
user_invocable: true
allowed-tools: Read, Edit, Write, Bash, Glob, Grep
---

# Peekaboo Review

Peekaboo is a macOS Markdown viewer in which a human reads a `.md` document and
leaves review comments. Those comments are persisted to a hidden sidecar file
next to the document, not into the document itself. This skill reads the document
and its sidecar, reviews the document on its merits while accounting for existing
comments, and — on request — replies to threads (as `Claude`), resolves/reopens
threads, and adds new comments by editing the sidecar.

**The review lives in the sidecar. Never modify the source document unless the
user explicitly asks you to.** (This rule is for document reviews. A repo diff
review exists so that you change the code; see the next section.)

## Repo diff reviews (`.peekaboo/review.md`)

`peekaboo diff` shows a repository's changes as a side-by-side diff, and the user comments on lines of it the way they would on a GitHub pull request. Those threads land in **`<repo root>/.peekaboo/review.md`** (find the root with `git rev-parse --show-toplevel`). The folder ignores itself, so it never appears in `git status`; leave its other files (`viewed.json`, `*.pkbreview`) alone.

The file uses the same grammar as a document sidecar (sections 2 and 4 below, and `references/sidecar-format.md`), with two additions:

- A header block under the marker records what the diff is against: `base_sha` is the commit on the **old** side; the **new** side is the working tree, uncommitted and untracked files included.
- Each inline thread's `<!-- pkb -->` block also carries `file`, `side` (`old` or `new`), `line` and `end_line`. The blockquote is the whole line or lines commented on.

```
<!-- pkb-review
repo: "/Users/you/dev/my-project"
base: "origin/main"
base_sha: "328c1155e0aa…"
-->

## inline · open · #a1b2c3
>         guard let url = sidecarURL else { return }
<!-- pkb
file: "App/Sources/CommentStore.swift"
side: new
line: 134
end_line: 134
prefix: "    private func save() {"
suffix: "        let text = …"
-->

**You** · 2026-11-24 10:12
This drops the header block on save.
```

**The quote is the truth; the line number is a hint.** `line` was right when the comment was written, and every edit since (yours included) may have moved the code. Locate a comment by finding its quoted lines in the file, near `line`, using `prefix`/`suffix` (the neighbouring lines) to pick between repeats. For `side: new` read the working-tree file; for `side: old` the comment is about code that was removed or changed, so read it with `git show <base_sha>:<file>`.

**A thread with a `head` key was made on another branch.** The user can look at a branch's diff without checking it out, and a comment made there is about that branch, not the working tree. Its `<!-- pkb -->` block then carries four more keys after `end_line`, and for that thread they replace the header:

```
head: "feature-x"
head_sha: "9f2c41d0…"
base: "origin/main"
base_sha: "77aa01c3…"
```

Read its `side: new` lines with `git show <head_sha>:<file>` and its `side: old` lines with `git show <base_sha>:<file>`, using the thread's own `base_sha`. The change it asks for belongs on branch `head`. Check `git branch --show-current` first: if that branch is checked out, fix it in the working tree as usual; if it is not, do not edit the working tree as though it were. Say so in your reply and let the user decide whether to switch branches. A thread without `head` is about the working tree, whatever is checked out.

When the user asks you to address their review:

1. Read `.peekaboo/review.md` and list the **open** threads. Resolved ones are settled.
2. For each, find the code, decide what the comment asks for, and make the change (or, if you disagree or need a decision, say so in the reply instead of guessing).
3. Reply in the thread as `Claude`, saying what you did and where. Leave the thread `open` unless the user asked you to resolve: they resolve after checking the change in the diff, as a reviewer does on GitHub.

Peekaboo is usually open while you work and refreshes as you save. A thread whose quoted line you changed will show as "outdated" there; that is expected, so name the new location in your reply.

Two rules specific to this file, because the app rewrites the whole thing whenever the user comments:

- **Re-read it immediately before every edit**, and make targeted edits only (append a reply, flip one status word). Never write the whole file back from an earlier read.
- Do not change the header block or an existing thread's quote or `<!-- pkb -->` block.

To add an inline comment of your own on the diff (the working-tree one: leave the `head` keys out), the anchor needs all four location keys, the quote must be the exact full line(s) from that side (no `+`/`-` markers), and the line must be visible in the diff (changed, or within three lines of a change); otherwise it shows as outdated.

## 1. Locate the sidecar

For a document, the sidecar is a hidden dot-file in the **same directory**.
Derive its name: drop the document's last path extension, ensure the name starts
with a single leading dot, then append `.review.md`.

- `foo.md` → `.foo.review.md`
- `a.b.md` → `.a.b.review.md` (only the final extension is stripped)
- `.secret.md` → `.secret.review.md` (already hidden — not double-dotted)

A file ending in `.review.md` is itself a sidecar — never review it as a
document. If the sidecar doesn't exist yet, there are simply no comments; you'll
create it when adding the first comment (see step 4).

## 2. Read and parse

Read the document, then read the sidecar if it exists. A sidecar looks like:

```
# Review · draft.md

<!-- peekaboo-review v1 -->

## inline · open · #a1b2c3
> the exact selected text
<!-- pkb
prefix: "before "
suffix: " after"
-->
**You** · 2026-06-17 14:30
Too vague — add an example.
```

- Title line, a blank line, then the `<!-- peekaboo-review v1 -->` marker.
- Each `## <kind> · <status> · #<id>` starts a thread (`kind` = `inline` or
  `general`; `status` = `open` or `resolved`).
- An `inline` thread anchors to a span of document text via the blockquote and
  the hidden `<!-- pkb -->` block; a `general` thread is document-level.
- Under each thread, `**<speaker>** · <timestamp>` lines start messages.

**Before making any edit, read `references/sidecar-format.md`** — it is the
authoritative format and contains copy-ready templates with the correct
separator character.

## 3. Review the document

Review the document on its merits. Fold the existing threads in:

- **Open** threads are the human's outstanding asks — address them or speak to
  them in your review.
- **Resolved** threads are settled — treat them as done, don't relitigate.

Present your review to the user. Only touch the sidecar when the user asks you to
respond, resolve, or add comments.

## 4. Edit the sidecar

All edits go in the sidecar, using the templates in
`references/sidecar-format.md`. Paste the separator and structure from those
templates rather than hand-typing them.

- **Reply to a thread** — append a `**Claude** · <timestamp>` message to the END
  of the target thread (after its last message, before the next `## ` header or
  at EOF), preceded by one blank line. Never rewrite existing human messages.
- **Resolve / reopen** — flip the thread header's status: `open` ↔ `resolved`.
  Change only that word.
- **Add a general comment** — append a new `## general · open · #<id>` thread at
  EOF. If the sidecar doesn't exist, create it first with the title + blank line
  + marker (empty-sidecar template).
- **Add an inline comment** — confirm the exact `quote` appears in the document,
  then pick `prefix`/`suffix` long enough that `prefix + quote + suffix` locates
  the span **uniquely**. Build the `> ` blockquote, the `<!-- pkb -->` anchor with
  JSON-encoded `prefix`/`suffix`, and the first message.

Helpers (Bash):

- Timestamp: `date "+%Y-%m-%d %H:%M"`
- New id: `uuidgen | tr 'A-Z' 'a-z' | tr -d '-' | cut -c1-6`
- Quote uniqueness: `grep -F -c '<quote>' <document>` — if it returns more than
  `1`, extend `prefix`/`suffix` until the surrounding window is unambiguous.

## Critical rules

- **Separator is the middle dot `·` (U+00B7)** — everywhere one appears (title,
  thread headers, message headers). Never a period `.` or a bullet `•`/`・`. Copy
  it from the templates.
- **A message header is only recognized when the text after `·` leads with an
  ISO date** (`\d{4}-\d{2}-\d{2}`). So a `**bold** ·` run inside a body is safe —
  but to start a real new message you must lead with a real date.
- **Preserve the title line, the blank line, and the marker exactly.**
- Keep every thread and message round-trippable (`## inline|general ·
  open|resolved · #<id>`; `**name** · <iso-date> <time>`). Peekaboo watches the
  file and live-reloads, so a malformed thread is **silently dropped**.

## Verify before finishing

After any edit, re-read the sidecar (or grep it) and confirm:

- Every thread header matches `## (inline|general) · (open|resolved) · #…` and
  every message header leads with `**name** · <ISO date> `.
- Separators are `·`, not `.` or `•` — e.g. `rg -n '·' <sidecar>` shows the
  middle dot in every separator position, and there are no stray `.`/`•`
  separators in headers.
- The title line and `<!-- peekaboo-review v1 -->` marker are intact.
- Any new inline `quote` matches the document verbatim.
