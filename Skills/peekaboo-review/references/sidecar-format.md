# Peekaboo sidecar format — authoritative reference

This is the ground-truth spec for the review sidecar. The sidecar is
human-readable Markdown that ALSO round-trips losslessly through Peekaboo's
parser, so preserve its exact structure when editing. Peekaboo watches the file
and live-reloads, so a malformed thread is silently dropped — write valid
structure.

> The field separator is the Unicode **middle dot `·` (U+00B7)**, never a period
> `.` or a bullet `•`/`・`. It appears in the title, every thread header, and
> every message header. The copy-ready templates at the bottom contain the
> correct character — paste from them rather than typing the separator.

## Contents

- [Location & naming](#location--naming)
- [Overall shape](#overall-shape)
- [Thread header](#thread-header)
- [Inline thread body](#inline-thread-body)
- [General thread body](#general-thread-body)
- [Message header & body](#message-header--body)
- [Data model](#data-model)
- [Complete example](#complete-example)
- [Repo diff review file](#repo-diff-review-file)
- [Editing rules / gotchas](#editing-rules--gotchas)
- [Copy-ready templates](#copy-ready-templates)

## Location & naming

For a document `foo.md`, the sidecar is a HIDDEN dot-file in the SAME directory.
Derive the name: take the document filename, drop its last path extension, ensure
it starts with a single leading dot, then append `.review.md`.

| Document       | Sidecar              | Note                                      |
| -------------- | -------------------- | ----------------------------------------- |
| `foo.md`       | `.foo.review.md`     | drop `.md`, add leading dot               |
| `a.b.md`       | `.a.b.review.md`     | only the final extension is stripped      |
| `.secret.md`   | `.secret.review.md`  | already hidden — not double-dotted        |

A file ending in `.review.md` IS a sidecar and is never itself reviewed. A
missing sidecar simply means there are no comments yet; create it when adding
the first comment.

## Overall shape

```
# Review · <documentName>

<!-- peekaboo-review v1 -->

## <kind> · <status> · #<id>
...thread body...

## <kind> · <status> · #<id>
...thread body...
```

- Line 1: `# Review · ` followed by the document's filename (e.g. `draft.md`).
- Then a blank line, then the literal marker line `<!-- peekaboo-review v1 -->`.
- Then zero or more threads, each introduced by an H2 header.

Preserve the title line, the blank line, and the marker line exactly.

## Thread header

```
## <kind> · <status> · #<id>
```

- `<kind>`   = `inline` or `general`
- `<status>` = `open` or `resolved`
- `<id>`     = a short unique id. Peekaboo uses a 6-char lowercase UUID prefix
  like `a1b2c3`; any non-whitespace unique token is accepted by the parser.

## Inline thread body

An inline comment is anchored to a span of selected text in the document. Body =
blockquote + hidden anchor block + one or more messages:

1. A **blockquote** holding the EXACT quoted text from the document. Each line is
   prefixed with `> `; a bare `>` denotes a blank line within the quote, so
   multi-line / multi-paragraph quotes are preserved verbatim.
2. A hidden **anchor block** carrying the surrounding context used to
   disambiguate the quote when it appears more than once in the document:
   ```
   <!-- pkb
   prefix: "<text before the quote>"
   suffix: "<text after the quote>"
   -->
   ```
   `prefix`/`suffix` values are JSON-encoded strings — always single-line,
   double-quoted, with escapes. This keeps them valid YAML and safe regardless
   of contents. Either may be the empty string `""`.
3. One or more messages.

## General thread body

A document-level comment with no anchor. No blockquote, no `<!-- pkb -->` block —
just one or more messages.

## Message header & body

```
**<speaker>** · <timestamp>
<body line 1>
<body line 2>
...
```

- `<speaker>` = `You` for the human; use `Claude` when YOU (the agent) author a
  message.
- `<timestamp>` = format `yyyy-MM-dd HH:mm` (e.g. `2026-06-17 14:30`).
- A message header is ONLY recognized when the part after `·` starts with an ISO
  date (`\d{4}-\d{2}-\d{2}...`). This is deliberate: a `**bold** ·` run inside a
  body is NOT mistaken for a new message header. To start a real new message you
  must lead with a real date.
- Body is everything up to the next message header or next thread header.
  Internal blank lines, lists, and inline markdown are preserved;
  leading/trailing blank lines are trimmed. A message may have an empty body.

Multiple messages under one thread form a conversation (human asks, agent
replies). Append your reply as a new `**Claude** · <date time>` message block at
the end of the relevant thread.

## Data model

You edit the text, not these structs — they are just a mental model:

```
ReviewFile    { documentName: String, diff: DiffContext?, threads: [CommentThread] }
DiffContext   { repo, base, baseSHA }                              // repo diff reviews only
CommentThread { id, kind: inline|general, status: open|resolved,
                anchor: CommentAnchor?, messages: [CommentMessage] }
CommentAnchor { quote: String, prefix: String, suffix: String,   // inline only
                location: { file, side: old|new, line, endLine,     // diff reviews only
                            comparison: { head, headSHA, base, baseSHA }? }? }
CommentMessage { speaker: String, timestamp: String, body: String }
```

## Complete example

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

## general · resolved · #d4e5f6
**You** · 2026-06-17 14:40
Intro is too long overall.

**Claude** · 2026-06-17 16:00
Trimmed the intro to three sentences.
```

## Repo diff review file

A repo diff review (`<repo root>/.peekaboo/review.md`, created by `peekaboo diff`) is the same format with two additions. A document sidecar never has either, and a document sidecar's bytes are unaffected by them.

**Header block**, directly under the marker line. It says what the diff compares: the commit `base_sha` (old side) against the working tree (new side). `base` is the ref the user asked for; `base_sha` is its merge-base with `HEAD`. The title line names the repository folder instead of a document. Do not edit this block.

```
# Review · <repo folder name>

<!-- peekaboo-review v1 -->
<!-- pkb-review
repo: "<absolute path of the working tree>"
base: "<ref, e.g. origin/main>"
base_sha: "<full commit sha>"
-->
```

**Line location** on every inline thread, as four extra keys at the top of the `<!-- pkb -->` block:

| Key | Meaning |
| --- | --- |
| `file` | Path relative to the repo root (JSON-encoded string). For `side: old` it is the path at `base_sha`, which differs from the current one if the file was renamed. |
| `side` | `new` = the working tree; `old` = the file at `base_sha` (removed or pre-change lines). |
| `line`, `end_line` | 1-based line range on that side when the comment was written. A hint: the app re-locates the thread by its quote, and so should you. |

In a diff review the blockquote holds whole source lines, indentation included (the two characters `> ` are the only prefix), and `prefix`/`suffix` hold up to three neighbouring lines each, joined with `\n` inside the JSON string.

**Comparison**, on a thread made while the user was looking at a branch that was not checked out. Four more keys follow `end_line`, and for that thread they stand in for the header block: neither of its sides is the header's.

| Key | Meaning |
| --- | --- |
| `head` | The branch that was shown, e.g. `feature-x`. Its presence is what marks the thread as not being about the working tree. |
| `head_sha` | The commit `head` named when the comment was written: the thread's **new** side. Read it with `git show <head_sha>:<file>`. |
| `base` | The ref it was compared against. |
| `base_sha` | The merge-base of `head` and `base`: the thread's **old** side. Usually not the header's `base_sha`. |

The app shows such a thread in place only while that branch is on screen: when the user is looking at it again, or once it is the branch checked out. Elsewhere the thread is listed dimmed under the branch's name. A thread with no `head` is shown in place only in the working-tree view. Do not add or remove these keys on an existing thread.

The app decides whether a thread is still attached by searching the diff's visible lines for the quote and scoring each match by how much of `prefix`/`suffix` surrounds it. If the quoted line was edited, or it appears several times with no matching context, the thread is shown as **outdated**. Nothing in the file records that; it is recomputed on every refresh.

```
## inline · open · #a1b2c3
>         guard let url = sidecarURL else { return }
>         let text = ReviewFile(documentName: documentName, threads: threads).serialize()
<!-- pkb
file: "App/Sources/CommentStore.swift"
side: new
line: 134
end_line: 135
prefix: "    private func save() {"
suffix: "        lastWrittenText = text"
-->

**You** · 2026-11-24 10:12
This drops the header block on save.

**Claude** · 2026-11-24 10:31
Fixed: `save()` now passes the diff context through (CommentStore.swift, `save()`).
```

The app rewrites this whole file whenever the user adds, edits or resolves a comment, so re-read it immediately before each edit and change only what you mean to: append a reply, or flip one status word.

## Editing rules / gotchas

- Preserve the title line, the blank line, and the `<!-- peekaboo-review v1 -->`
  marker exactly.
- Use the middle dot `·` (U+00B7) everywhere a separator appears — never a
  period or bullet.
- When replying, append a `**Claude** · <yyyy-MM-dd HH:mm>` message to the END of
  the target thread; do not rewrite existing human messages.
- When you consider a thread addressed, you may flip its header status from
  `open` to `resolved`. To reopen, flip back to `open`.
- For a NEW inline comment supply the exact `quote` (verbatim document text) plus
  enough JSON-encoded `prefix`/`suffix` context to locate it unambiguously; for a
  NEW general comment, just a header + message.
- Every thread starts with `## inline|general · open|resolved · #<id>`; every
  message starts with `**name** · <iso-date time>`. Keep the file
  round-trippable or the app drops malformed threads.

## Copy-ready templates

Paste these and fill the `<...>` placeholders. The `·` separators below are the
correct U+00B7 character — copy them as-is.

**Empty sidecar** (when creating the first comment; `<documentName>` is the
document's filename, e.g. `draft.md`):

```
# Review · <documentName>

<!-- peekaboo-review v1 -->
```

**Claude reply** — append to the END of the target thread (after the last
message, before the next `## ` header or at EOF). Lead with the real date so the
header is recognized; precede it with one blank line:

```
**Claude** · <yyyy-MM-dd HH:mm>
<your reply body>
```

**New general thread** — append at EOF (precede with one blank line):

```
## general · open · #<id>
**Claude** · <yyyy-MM-dd HH:mm>
<your comment body>
```

**New inline thread** — append at EOF (precede with one blank line). `<quote>` is
verbatim document text (prefix each line with `> `, bare `>` for blank lines
within the quote); `<prefix>`/`<suffix>` are JSON-encoded strings (use `""` when
empty):

```
## inline · open · #<id>
> <quote line 1>
> <quote line 2>
<!-- pkb
prefix: "<prefix>"
suffix: "<suffix>"
-->
**Claude** · <yyyy-MM-dd HH:mm>
<your comment body>
```
