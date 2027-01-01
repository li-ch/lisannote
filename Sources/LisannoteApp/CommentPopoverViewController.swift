import AppKit
import LisannoteCore

/// Custom NSTextView that keeps Enter for newlines, saves on Cmd+Enter or Ctrl+Enter, and discards on Esc.
final class CommentTextView: NSTextView {
    var onSaveShortcut: (() -> Void)?
    var onCancelShortcut: (() -> Void)?

    override func keyDown(with event: NSEvent) {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        let isReturn = event.keyCode == 36 || event.keyCode == 76 // Return or Numpad Enter
        let isEscape = event.keyCode == 53

        if isReturn && (flags.contains(.command) || flags.contains(.control)) {
            onSaveShortcut?()
            return
        }

        if isEscape {
            onCancelShortcut?()
            return
        }

        // Plain Enter (and Shift/Option+Enter) behaves normally and inserts a newline.
        super.keyDown(with: event)
    }
}

/// Compact floating popover for creating, editing, or deleting a single annotation's comment.
final class CommentPopoverViewController: NSViewController {
    private let locationSummary: String
    private let fullQuote: String
    private let quotePreview: String
    private let initialComment: String
    private let isExisting: Bool

    var onSave: ((String) -> Void)?
    var onDelete: (() -> Void)?
    var onCancel: (() -> Void)?

    private var textView: CommentTextView!
    private var saveButton: NSButton!
    private var deleteButton: NSButton!

    init(
        location: AnnotationLocation,
        quote: String,
        initialComment: String,
        isExisting: Bool
    ) {
        var parts = ["Page \(location.page)"]
        if let col = location.column {
            parts.append("Col \(col)")
        }
        parts.append("Para \(location.paragraph)")
        parts.append("Line \(location.line)")
        self.locationSummary = parts.joined(separator: ", ")

        let trimmed = quote.trimmingCharacters(in: .whitespacesAndNewlines)
        self.fullQuote = trimmed
        if trimmed.count > 90 {
            self.quotePreview = "\"\(trimmed.prefix(87))...\""
        } else {
            self.quotePreview = "\"\(trimmed)\""
        }
        self.initialComment = initialComment
        self.isExisting = isExisting
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func loadView() {
        let root = NSView(frame: NSRect(x: 0, y: 0, width: 340, height: 196))
        self.view = root

        // Location label
        let locLabel = NSTextField(labelWithString: locationSummary)
        locLabel.font = NSFont.systemFont(ofSize: 11, weight: .semibold)
        locLabel.textColor = .secondaryLabelColor
        locLabel.translatesAutoresizingMaskIntoConstraints = false

        // Quote preview label
        let quoteLabel = NSTextField(labelWithString: quotePreview)
        quoteLabel.font = NSFont.systemFont(ofSize: 11, weight: .regular)
        quoteLabel.textColor = .tertiaryLabelColor
        quoteLabel.lineBreakMode = .byTruncatingTail
        quoteLabel.maximumNumberOfLines = 1
        quoteLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        quoteLabel.translatesAutoresizingMaskIntoConstraints = false

        // Minimal borderless icon button beside the quote preview to copy quoted text into the editor
        let insertQuoteBtn = NSButton(frame: .zero)
        insertQuoteBtn.target = self
        insertQuoteBtn.action = #selector(handleInsertQuote)
        insertQuoteBtn.isBordered = false
        insertQuoteBtn.bezelStyle = .inline
        insertQuoteBtn.contentTintColor = .secondaryLabelColor
        insertQuoteBtn.toolTip = "Copy quoted text into comment"
        if let sym = NSImage(systemSymbolName: "arrow.down.doc", accessibilityDescription: "Copy quoted text into comment") {
            let cfg = NSImage.SymbolConfiguration(pointSize: 11, weight: .regular)
            insertQuoteBtn.image = sym.withSymbolConfiguration(cfg)
            insertQuoteBtn.imagePosition = .imageOnly
        } else {
            insertQuoteBtn.title = "↓"
            insertQuoteBtn.font = NSFont.systemFont(ofSize: 11)
        }
        insertQuoteBtn.isHidden = fullQuote.isEmpty
        insertQuoteBtn.setContentHuggingPriority(.required, for: .horizontal)
        insertQuoteBtn.translatesAutoresizingMaskIntoConstraints = false

        // Scrollable Enter-resistant text editor
        let scrollView = NSScrollView()
        scrollView.hasVerticalScroller = true
        scrollView.borderType = .bezelBorder
        scrollView.autohidesScrollers = true
        scrollView.translatesAutoresizingMaskIntoConstraints = false

        let tv = CommentTextView(frame: NSRect(x: 0, y: 0, width: 316, height: 100))
        tv.isEditable = true
        tv.isSelectable = true
        tv.isRichText = false
        tv.importsGraphics = false
        tv.allowsUndo = true
        tv.font = NSFont.systemFont(ofSize: 13)
        tv.textContainerInset = NSSize(width: 6, height: 6)
        tv.isVerticallyResizable = true
        tv.isHorizontallyResizable = false
        tv.autoresizingMask = [.width]
        tv.textContainer?.widthTracksTextView = true
        tv.string = initialComment
        tv.onSaveShortcut = { [weak self] in
            self?.triggerSave()
        }
        tv.onCancelShortcut = { [weak self] in
            self?.onCancel?()
        }
        self.textView = tv
        scrollView.documentView = tv

        // Shortcut hint
        let hintLabel = NSTextField(labelWithString: "⌃↵ / ⌘↵ Save  ·  Esc Cancel")
        hintLabel.font = NSFont.systemFont(ofSize: 10)
        hintLabel.textColor = .tertiaryLabelColor
        hintLabel.translatesAutoresizingMaskIntoConstraints = false

        // Smaller Delete button
        let delBtn = NSButton(title: "Delete", target: self, action: #selector(handleDelete))
        delBtn.bezelStyle = .rounded
        delBtn.controlSize = .small
        delBtn.font = NSFont.systemFont(ofSize: 11)
        delBtn.contentTintColor = .systemRed
        delBtn.isHidden = !isExisting
        delBtn.translatesAutoresizingMaskIntoConstraints = false
        self.deleteButton = delBtn

        // Larger primary Save button
        let saveBtn = NSButton(title: "Save", target: self, action: #selector(handleSave))
        saveBtn.bezelStyle = .rounded
        saveBtn.controlSize = .regular
        saveBtn.font = NSFont.systemFont(ofSize: 13, weight: .medium)
        // Do NOT set keyEquivalent = "\r" so plain Enter inserts newlines inside the text view.
        saveBtn.keyEquivalent = ""
        saveBtn.translatesAutoresizingMaskIntoConstraints = false
        self.saveButton = saveBtn

        root.addSubview(locLabel)
        root.addSubview(quoteLabel)
        root.addSubview(insertQuoteBtn)
        root.addSubview(scrollView)
        root.addSubview(hintLabel)
        root.addSubview(delBtn)
        root.addSubview(saveBtn)

        NSLayoutConstraint.activate([
            locLabel.topAnchor.constraint(equalTo: root.topAnchor, constant: 10),
            locLabel.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 12),
            locLabel.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -12),

            quoteLabel.topAnchor.constraint(equalTo: locLabel.bottomAnchor, constant: 2),
            quoteLabel.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 12),
            quoteLabel.trailingAnchor.constraint(equalTo: insertQuoteBtn.leadingAnchor, constant: -6),

            insertQuoteBtn.centerYAnchor.constraint(equalTo: quoteLabel.centerYAnchor),
            insertQuoteBtn.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -12),
            insertQuoteBtn.widthAnchor.constraint(equalToConstant: 18),
            insertQuoteBtn.heightAnchor.constraint(equalToConstant: 18),

            scrollView.topAnchor.constraint(equalTo: quoteLabel.bottomAnchor, constant: 8),
            scrollView.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 12),
            scrollView.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -12),
            scrollView.heightAnchor.constraint(greaterThanOrEqualToConstant: 96),

            hintLabel.topAnchor.constraint(equalTo: scrollView.bottomAnchor, constant: 6),
            hintLabel.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 12),

            delBtn.centerYAnchor.constraint(equalTo: saveBtn.centerYAnchor),
            delBtn.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 12),

            saveBtn.topAnchor.constraint(equalTo: hintLabel.bottomAnchor, constant: 6),
            saveBtn.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -12),
            saveBtn.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -10),
            saveBtn.widthAnchor.constraint(greaterThanOrEqualToConstant: 76)
        ])
    }

    override func viewDidAppear() {
        super.viewDidAppear()
        view.window?.makeFirstResponder(textView)
        textView.setSelectedRange(NSRange(location: (textView.string as NSString).length, length: 0))
    }

    @objc private func handleInsertQuote() {
        guard !fullQuote.isEmpty else { return }
        let range = textView.selectedRange()
        let current = textView.string as NSString
        var insertion = fullQuote
        if range.location > 0 && range.location <= current.length {
            let prevChar = current.substring(with: NSRange(location: range.location - 1, length: 1))
            if prevChar != "\n" && prevChar != " " && prevChar != "\t" {
                insertion = "\n" + fullQuote
            }
        }
        textView.insertText(insertion, replacementRange: range)
        view.window?.makeFirstResponder(textView)
    }

    @objc private func handleSave() {
        triggerSave()
    }

    @objc private func handleDelete() {
        onDelete?()
    }

    private func triggerSave() {
        onSave?(textView.string)
    }
}
