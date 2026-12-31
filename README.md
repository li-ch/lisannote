<p align="center">
  <img src="Resources/AppIcon-1024.png" width="120" height="120" alt="lisannote icon" />
</p>

<h1 align="center">lisannote</h1>

<p align="center">
  A zero-chrome PDF annotation tool for academic paper writing and LLM-agent review workflows.<br/>
  <strong>MIT License</strong> · <strong>macOS 13+</strong> · <strong>Swift 5.9+ (zero dependencies)</strong>
</p>

## Why lisannote?

When revising a LaTeX paper with LLM coding/writing agents, standard PDF viewers trap your comments inside binary PDF layers or require heavy reference-manager imports. **lisannote** opens any local PDF directly with zero UI chrome, lets you drag-select text (or figure/table captions) to drop quick comments, and consolidates the entire review into a single structured Markdown document with **page, column, paragraph, page-relative line, section, and optional SyncTeX `.tex:line`** coordinates.

### Example Consolidated Output

```markdown
---
source_pdf: paper.pdf
annotations: 2
synctex: true
generated: 2026-12-31T12:00:00+08:00
---

# Review Annotations: paper.pdf

## 1. Page 1, Col 1, Paragraph 1, Line 1 — 1 Introduction
- **LaTeX Source:** `sections/intro.tex:14`
- **Quote:** "Modern latency-sensitive scale-out fabrics"
- **Comment:** should be scale up fabric

## 2. Page 5, Col 2, Paragraph 4, Line 27 — 4 Evaluation
- **LaTeX Source:** `sections/eval.tex:88`
- **Quote:** "Table 1: Throughput comparison"
- **Comment:**
  Add baseline numbers for RoCEv2.
  Report p99 alongside median.
```

## Features

- **Zero-chrome unified white UI**: No toolbar, outline sidebar, or annotation sidebar. Ignores macOS Dark Mode so the titlebar, margins, and overlay scrollbars blend cleanly with the paper.
- **Direct annotation**: Left-click and drag over any text (or table/figure caption) to open an anchored comment popover.
  - `Enter` inserts a newline; `Cmd+Enter` or `Ctrl+Enter` saves; `Esc` or clicking outside discards.
  - Annotated text stays lightly shaded in warm amber; click any highlight to edit or delete.
- **Minimal right-click menu**:
  - **Open…** — Open a `.pdf` or a `.lisannote` bundle.
  - **Save As…** — Export a self-contained `.lisannote` file (ZIP archive containing the PDF + `annotations.json`).
  - **Consolidate** — Write `<paper>.review.md` next to the opened file.
  - **Consolidate to Clipboard** — Copy the consolidated Markdown directly to the clipboard.
- **Two-column academic layout engine**: Automatically detects 1-column vs. 2-column pages, de-hyphenates line-wrapped quotes, maps outline section headings, and resolves exact `.tex:line` via `synctex` when `<paper>.synctex.gz` is present.
- **Single-slot session autosave**: Keeps only the active paper's state in `~/Library/Application Support/lisannote/session.json` (never clutters your paper's folder, O(1) storage). Relaunching restores your last paper; opening a new paper prompts to save before clearing.
- **Frozen on LaTeX recompile**: If the PDF changes on disk while you're reviewing, the displayed PDF stays frozen and alerts you with a `Reload / Dismiss` pill.
- **Shortcuts**: `Cmd+O` Open, `Cmd+F` minimal floating Find bar, `Cmd+`/`Cmd-`/`Cmd+0` zoom.

## Build & Install (macOS)

Requires macOS 13+ and Xcode Command Line Tools (`swift`). Zero third-party dependencies.

```bash
gh repo clone li-ch/lisannote
cd lisannote
chmod +x scripts/build_app.sh
./scripts/build_app.sh
```

Run directly without installing:

```bash
open -a build/lisannote.app /path/to/paper.pdf
```

Or install into `/Applications`:

```bash
cp -R build/lisannote.app /Applications/
```

Run core unit tests:

```bash
swift run lisannote-test
```

## Architecture

- **`Sources/LisannoteCore/`** — Pure `Foundation` library with zero AppKit/PDFKit coupling: JSON schema (`AnnotationDocument`), 1/2-column layout indexer, de-hyphenator, SyncTeX resolver, `.lisannote` bundler, single-slot `AutosaveStore`, and Markdown consolidator. Designed for straightforward reuse on Linux/Windows frontends.
- **`Sources/LisannoteApp/`** — Native macOS AppKit + PDFKit zero-chrome viewer (~530 KB binary).

## License

[MIT](LICENSE)
