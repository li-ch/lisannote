import AppKit
import PDFKit
import UniformTypeIdentifiers
import LisannoteCore

/// Minimal zero-chrome window hosting the PDF canvas, floating Find pill (only on Cmd+F),
/// disk-change alert pill (keeping PDF frozen), and brief confirmation toast.
final class MainWindowController: NSWindowController, NSWindowDelegate, NSPopoverDelegate, AnnotatingPDFViewDelegate, NSTextFieldDelegate {
    private static let lisannoteUTType: UTType =
        UTType(exportedAs: "com.lisannote.document", conformingTo: .zip)

    let pdfView = AnnotatingPDFView()

    /// The user-facing file opened (`.pdf` or `.lisannote`). Used for session restore, Consolidate output, and Save As defaults.
    private var sourceDocumentURL: URL?
    /// The actual PDF file currently rendered (equals `sourceDocumentURL` for raw `.pdf`, or extracted temp PDF for `.lisannote`).
    private var renderedPDFURL: URL?
    /// Display filename of the PDF (e.g., `paper.pdf`).
    private var pdfDisplayName: String = "document.pdf"
    /// Whether the opened file is a `.lisannote` bundle (disables raw PDF disk watching & SyncTeX).
    private var isOpenedFromBundle: Bool = false
    /// Tracks whether annotations have unsaved edits since last Save As / load.
    private var hasUnsavedChanges: Bool = false

    private var annotations: [Annotation] = []
    private var pageLayoutCache: [Int: PageLayout] = [:]
    private var outlines: [OutlineItem] = []

    private var activePopover: NSPopover?
    private var pendingDraftContext: (page: Int, rects: [PDFBox], quote: String, location: AnnotationLocation)?
    private var lastAppActivationTime: TimeInterval = 0

    // Disk change monitoring (keeps displayed PDF frozen and alerts user)
    private var fileWatcher: DispatchSourceFileSystemObject?
    private var fileWatcherFD: Int32 = -1
    private var pollTimer: Timer?
    private var lastKnownModDate: Date?
    private var lastKnownFileSize: UInt64?

    // Minimal overlays (all hidden by default)
    private var emptyStateLabel: NSTextField!
    private var changeBannerView: NSVisualEffectView!
    private var toastView: NSVisualEffectView!
    private var toastLabel: NSTextField!
    private var toastTimer: Timer?

    // Floating Find bar (shown only on Cmd+F)
    private var findBarView: NSVisualEffectView!
    private var findField: NSTextField!
    private var findCountLabel: NSTextField!
    private var findMatches: [PDFSelection] = []
    private var currentFindIndex: Int = -1

    init() {
        let initialRect = NSRect(x: 0, y: 0, width: 920, height: 1080)
        let window = NSWindow(
            contentRect: initialRect,
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.title = "lisannote"
        window.appearance = NSAppearance(named: .aqua)
        window.backgroundColor = .white
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.titlebarSeparatorStyle = .none
        window.isOpaque = true
        window.center()
        window.isReleasedWhenClosed = false
        super.init(window: window)
        window.delegate = self
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleAppDidBecomeActive),
            name: NSApplication.didBecomeActiveNotification,
            object: nil
        )
        setupUI()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
        stopWatchingFile()
    }

    @objc private func handleAppDidBecomeActive() {
        lastAppActivationTime = ProcessInfo.processInfo.systemUptime
    }

    private func setupUI() {
        guard let contentView = window?.contentView else { return }

        pdfView.annotDelegate = self
        pdfView.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(pdfView)

        NSLayoutConstraint.activate([
            pdfView.topAnchor.constraint(equalTo: contentView.topAnchor),
            pdfView.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),
            pdfView.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            pdfView.trailingAnchor.constraint(equalTo: contentView.trailingAnchor)
        ])

        setupEmptyState(in: contentView)
        setupChangeBanner(in: contentView)
        setupFindBar(in: contentView)
        setupToast(in: contentView)
    }

    private func setupEmptyState(in container: NSView) {
        let label = NSTextField(labelWithString: "Drop a PDF or .lisannote file here, or right-click to Open")
        label.font = NSFont.systemFont(ofSize: 15, weight: .regular)
        label.textColor = NSColor(calibratedWhite: 0.45, alpha: 1.0)
        label.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(label)
        NSLayoutConstraint.activate([
            label.centerXAnchor.constraint(equalTo: container.centerXAnchor),
            label.centerYAnchor.constraint(equalTo: container.centerYAnchor)
        ])
        self.emptyStateLabel = label
    }

    private func setupChangeBanner(in container: NSView) {
        let banner = NSVisualEffectView()
        banner.material = .hudWindow
        banner.blendingMode = .withinWindow
        banner.state = .active
        banner.wantsLayer = true
        banner.layer?.cornerRadius = 8
        banner.isHidden = true
        banner.translatesAutoresizingMaskIntoConstraints = false

        let msg = NSTextField(labelWithString: "PDF changed on disk")
        msg.font = NSFont.systemFont(ofSize: 12, weight: .medium)
        msg.translatesAutoresizingMaskIntoConstraints = false

        let reloadBtn = NSButton(title: "Reload", target: self, action: #selector(reloadCurrentPDF))
        reloadBtn.bezelStyle = .rounded
        reloadBtn.controlSize = .small
        reloadBtn.translatesAutoresizingMaskIntoConstraints = false

        let dismissBtn = NSButton(title: "Dismiss", target: self, action: #selector(dismissChangeBanner))
        dismissBtn.bezelStyle = .rounded
        dismissBtn.controlSize = .small
        dismissBtn.translatesAutoresizingMaskIntoConstraints = false

        banner.addSubview(msg)
        banner.addSubview(reloadBtn)
        banner.addSubview(dismissBtn)
        container.addSubview(banner)

        NSLayoutConstraint.activate([
            banner.topAnchor.constraint(equalTo: container.topAnchor, constant: 34),
            banner.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -16),

            msg.leadingAnchor.constraint(equalTo: banner.leadingAnchor, constant: 12),
            msg.centerYAnchor.constraint(equalTo: banner.centerYAnchor),

            reloadBtn.leadingAnchor.constraint(equalTo: msg.trailingAnchor, constant: 10),
            reloadBtn.topAnchor.constraint(equalTo: banner.topAnchor, constant: 6),
            reloadBtn.bottomAnchor.constraint(equalTo: banner.bottomAnchor, constant: -6),

            dismissBtn.leadingAnchor.constraint(equalTo: reloadBtn.trailingAnchor, constant: 6),
            dismissBtn.trailingAnchor.constraint(equalTo: banner.trailingAnchor, constant: -10),
            dismissBtn.centerYAnchor.constraint(equalTo: reloadBtn.centerYAnchor)
        ])

        self.changeBannerView = banner
    }

    private func setupFindBar(in container: NSView) {
        let bar = NSVisualEffectView()
        bar.material = .hudWindow
        bar.blendingMode = .withinWindow
        bar.state = .active
        bar.wantsLayer = true
        bar.layer?.cornerRadius = 8
        bar.isHidden = true
        bar.translatesAutoresizingMaskIntoConstraints = false

        let field = NSTextField()
        field.placeholderString = "Find…"
        field.font = NSFont.systemFont(ofSize: 12)
        field.focusRingType = .none
        field.delegate = self
        field.translatesAutoresizingMaskIntoConstraints = false

        let countLabel = NSTextField(labelWithString: "")
        countLabel.font = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        countLabel.textColor = .secondaryLabelColor
        countLabel.translatesAutoresizingMaskIntoConstraints = false

        let prevBtn = NSButton(title: "‹", target: self, action: #selector(findPrevious))
        prevBtn.bezelStyle = .rounded
        prevBtn.controlSize = .small
        prevBtn.translatesAutoresizingMaskIntoConstraints = false

        let nextBtn = NSButton(title: "›", target: self, action: #selector(findNext))
        nextBtn.bezelStyle = .rounded
        nextBtn.controlSize = .small
        nextBtn.translatesAutoresizingMaskIntoConstraints = false

        let closeBtn = NSButton(title: "✕", target: self, action: #selector(hideFindBar))
        closeBtn.bezelStyle = .rounded
        closeBtn.controlSize = .small
        closeBtn.translatesAutoresizingMaskIntoConstraints = false

        bar.addSubview(field)
        bar.addSubview(countLabel)
        bar.addSubview(prevBtn)
        bar.addSubview(nextBtn)
        bar.addSubview(closeBtn)
        container.addSubview(bar)

        NSLayoutConstraint.activate([
            bar.topAnchor.constraint(equalTo: container.topAnchor, constant: 34),
            bar.centerXAnchor.constraint(equalTo: container.centerXAnchor),

            field.leadingAnchor.constraint(equalTo: bar.leadingAnchor, constant: 8),
            field.topAnchor.constraint(equalTo: bar.topAnchor, constant: 6),
            field.bottomAnchor.constraint(equalTo: bar.bottomAnchor, constant: -6),
            field.widthAnchor.constraint(equalToConstant: 200),

            countLabel.leadingAnchor.constraint(equalTo: field.trailingAnchor, constant: 8),
            countLabel.centerYAnchor.constraint(equalTo: field.centerYAnchor),

            prevBtn.leadingAnchor.constraint(equalTo: countLabel.trailingAnchor, constant: 6),
            prevBtn.centerYAnchor.constraint(equalTo: field.centerYAnchor),

            nextBtn.leadingAnchor.constraint(equalTo: prevBtn.trailingAnchor, constant: 4),
            nextBtn.centerYAnchor.constraint(equalTo: field.centerYAnchor),

            closeBtn.leadingAnchor.constraint(equalTo: nextBtn.trailingAnchor, constant: 6),
            closeBtn.trailingAnchor.constraint(equalTo: bar.trailingAnchor, constant: -8),
            closeBtn.centerYAnchor.constraint(equalTo: field.centerYAnchor)
        ])

        self.findBarView = bar
        self.findField = field
        self.findCountLabel = countLabel
    }

    private func setupToast(in container: NSView) {
        let toast = NSVisualEffectView()
        toast.material = .hudWindow
        toast.blendingMode = .withinWindow
        toast.state = .active
        toast.wantsLayer = true
        toast.layer?.cornerRadius = 8
        toast.alphaValue = 0
        toast.isHidden = true
        toast.translatesAutoresizingMaskIntoConstraints = false

        let label = NSTextField(labelWithString: "")
        label.font = NSFont.systemFont(ofSize: 12, weight: .medium)
        label.translatesAutoresizingMaskIntoConstraints = false

        toast.addSubview(label)
        container.addSubview(toast)

        NSLayoutConstraint.activate([
            toast.bottomAnchor.constraint(equalTo: container.bottomAnchor, constant: -20),
            toast.centerXAnchor.constraint(equalTo: container.centerXAnchor),
            label.topAnchor.constraint(equalTo: toast.topAnchor, constant: 7),
            label.bottomAnchor.constraint(equalTo: toast.bottomAnchor, constant: -7),
            label.leadingAnchor.constraint(equalTo: toast.leadingAnchor, constant: 14),
            label.trailingAnchor.constraint(equalTo: toast.trailingAnchor, constant: -14)
        ])

        self.toastView = toast
        self.toastLabel = label
    }

    // MARK: - Session Restore, Opening & Loading

    /// Restores the last annotated PDF/bundle and its latest autosaved annotations on app launch.
    func restorePreviousSessionIfAvailable() {
        guard let session = AutosaveStore.loadSession() else { return }
        let prevURL = URL(fileURLWithPath: session.sourcePath)
        guard FileManager.default.fileExists(atPath: prevURL.path) else {
            AutosaveStore.clearSession()
            return
        }
        performOpenFile(at: prevURL, matchingSession: session)
    }

    func openFile(at url: URL) {
        let targetPath = url.standardizedFileURL.path

        // Case 1: Switching from an already-open document to a different file.
        if let currentSource = sourceDocumentURL {
            let currentPath = currentSource.standardizedFileURL.path
            if currentPath != targetPath {
                if hasUnsavedChanges && !annotations.isEmpty {
                    let choice = promptSaveBeforeClearing(docName: currentSource.lastPathComponent, count: annotations.count)
                    switch choice {
                    case .save:
                        guard let rendered = renderedPDFURL,
                              saveBundleSynchronously(
                                  pdfURL: rendered,
                                  sourceURL: currentSource,
                                  displayName: pdfDisplayName,
                                  annotations: annotations
                              ) else {
                            return // User cancelled Save panel; keep current session.
                        }
                    case .discard:
                        break
                    case .cancel:
                        return
                    }
                }
                // Clear previous autosave whenever switching to a new PDF.
                AutosaveStore.clearSession()
                performOpenFile(at: url, matchingSession: nil)
                return
            } else {
                // Reopening the same file keeps current session.
                return
            }
        }

        // Case 2: Opening via Finder double-click / CLI while a previous dirty session exists on disk.
        if let prevSession = AutosaveStore.loadSession() {
            let prevPath = URL(fileURLWithPath: prevSession.sourcePath).standardizedFileURL.path
            if prevPath == targetPath {
                performOpenFile(at: url, matchingSession: prevSession)
                return
            }
            if prevSession.isDirty && !prevSession.document.annotations.isEmpty && FileManager.default.fileExists(atPath: prevPath) {
                let prevURL = URL(fileURLWithPath: prevPath)
                let choice = promptSaveBeforeClearing(docName: prevURL.lastPathComponent, count: prevSession.document.annotations.count)
                switch choice {
                case .save:
                    let prevPDFURL: URL
                    if prevURL.pathExtension.lowercased() == BundleArchiver.fileExtension,
                       let extracted = try? BundleArchiver.extractBundle(at: prevURL) {
                        prevPDFURL = extracted.pdfURL
                    } else {
                        prevPDFURL = prevURL
                    }
                    guard saveBundleSynchronously(
                        pdfURL: prevPDFURL,
                        sourceURL: prevURL,
                        displayName: prevSession.document.pdfFileName,
                        annotations: prevSession.document.annotations
                    ) else {
                        restorePreviousSessionIfAvailable()
                        return
                    }
                case .discard:
                    break
                case .cancel:
                    restorePreviousSessionIfAvailable()
                    return
                }
            }
            AutosaveStore.clearSession()
        }

        performOpenFile(at: url, matchingSession: nil)
    }

    private enum SavePromptChoice {
        case save
        case discard
        case cancel
    }

    private func promptSaveBeforeClearing(docName: String, count: Int) -> SavePromptChoice {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Save annotations for \"\(docName)\"?"
        let noun = count == 1 ? "annotation" : "annotations"
        alert.informativeText = "You have \(count) unsaved \(noun). Opening a new file will clear the current autosave."
        alert.addButton(withTitle: "Save…")
        alert.addButton(withTitle: "Discard")
        alert.addButton(withTitle: "Cancel")

        switch alert.runModal() {
        case .alertFirstButtonReturn: return .save
        case .alertSecondButtonReturn: return .discard
        default: return .cancel
        }
    }

    private func performOpenFile(at url: URL, matchingSession: AutosaveSession?) {
        let ext = url.pathExtension.lowercased()
        if ext == BundleArchiver.fileExtension {
            do {
                let extracted = try BundleArchiver.extractBundle(at: url)
                var bundledDoc: AnnotationDocument?
                if let jsonURL = extracted.annotationsURL,
                   let jsonData = try? Data(contentsOf: jsonURL) {
                    bundledDoc = try? AnnotationDocument.decodeJSON(from: jsonData)
                }
                loadPDF(
                    renderedURL: extracted.pdfURL,
                    sourceURL: url,
                    displayName: bundledDoc?.pdfFileName ?? extracted.pdfURL.lastPathComponent,
                    bundledAnnotations: bundledDoc,
                    matchingSession: matchingSession,
                    fromBundle: true
                )
                showToast("Opened \(url.lastPathComponent)")
            } catch {
                showError(error.localizedDescription)
            }
            return
        }

        if ext == "pdf" {
            loadPDF(
                renderedURL: url,
                sourceURL: url,
                displayName: url.lastPathComponent,
                bundledAnnotations: nil,
                matchingSession: matchingSession,
                fromBundle: false
            )
        }
    }

    private func loadPDF(
        renderedURL: URL,
        sourceURL: URL,
        displayName: String,
        bundledAnnotations: AnnotationDocument?,
        matchingSession: AutosaveSession?,
        fromBundle: Bool,
        preserveDestination: Bool = false
    ) {
        let savedPageIndex: Int?
        let savedScale = pdfView.scaleFactor
        if preserveDestination, let doc = pdfView.document, let curPage = pdfView.currentPage {
            savedPageIndex = doc.index(for: curPage)
        } else {
            savedPageIndex = nil
        }

        // Read PDF bytes into memory so the view stays frozen even if the file on disk is overwritten.
        guard let data = try? Data(contentsOf: renderedURL),
              let doc = PDFDocument(data: data) else {
            showError("Could not open PDF at \(renderedURL.path)")
            return
        }

        closeActivePopover(discardDraft: true)
        stopWatchingFile()

        self.sourceDocumentURL = sourceURL
        self.renderedPDFURL = renderedURL
        self.pdfDisplayName = displayName
        self.isOpenedFromBundle = fromBundle
        self.pageLayoutCache.removeAll()
        self.outlines = PDFTextExtractor.extractOutlines(from: doc)

        pdfView.document = doc
        pdfView.configureEmbeddedScrollView()
        emptyStateLabel.isHidden = true
        changeBannerView.isHidden = true
        window?.title = sourceURL.lastPathComponent

        if let savedIdx = savedPageIndex, savedIdx < doc.pageCount, let page = doc.page(at: savedIdx) {
            pdfView.scaleFactor = savedScale
            pdfView.go(to: page)
        } else {
            pdfView.autoScales = true
        }

        if !preserveDestination {
            if let session = matchingSession {
                if let bundled = bundledAnnotations, bundled.updatedAt > session.document.updatedAt {
                    annotations = bundled.annotations
                    hasUnsavedChanges = false
                } else {
                    annotations = session.document.annotations
                    hasUnsavedChanges = session.isDirty
                }
            } else if let bundled = bundledAnnotations {
                annotations = bundled.annotations
                hasUnsavedChanges = false
            } else {
                annotations = []
                hasUnsavedChanges = false
            }
            persistActiveSession()
        }

        pdfView.syncHighlights(annotations: annotations)
        if !fromBundle {
            startWatchingFile(at: renderedURL)
        }
    }

    /// Saves the single active session to app-internal storage (constant O(1) disk space).
    private func persistActiveSession() {
        guard let sourceURL = sourceDocumentURL else { return }
        let doc = AnnotationDocument(
            pdfFileName: pdfDisplayName,
            updatedAt: Date(),
            annotations: annotations
        )
        let session = AutosaveSession(
            sourcePath: sourceURL.standardizedFileURL.path,
            isDirty: hasUnsavedChanges,
            document: doc
        )
        do {
            try AutosaveStore.saveSession(session)
        } catch {
            showError("Autosave failed: \(error.localizedDescription)")
        }
    }

    // MARK: - File Watching (Frozen PDF + Alert Banner)

    private func startWatchingFile(at url: URL) {
        updateFileFingerprint(for: url)

        let fd = open(url.path, O_EVTONLY)
        if fd >= 0 {
            fileWatcherFD = fd
            let source = DispatchSource.makeFileSystemObjectSource(
                fileDescriptor: fd,
                eventMask: [.write, .rename, .delete, .attrib, .extend],
                queue: .main
            )
            source.setEventHandler { [weak self] in
                self?.checkForDiskChange()
            }
            source.setCancelHandler { [fd] in
                Darwin.close(fd)
            }
            fileWatcher = source
            source.resume()
        }

        pollTimer = Timer.scheduledTimer(withTimeInterval: 2.0, repeats: true) { [weak self] _ in
            self?.checkForDiskChange()
        }
    }

    private func stopWatchingFile() {
        fileWatcher?.cancel()
        fileWatcher = nil
        fileWatcherFD = -1
        pollTimer?.invalidate()
        pollTimer = nil
    }

    private func updateFileFingerprint(for url: URL) {
        if let attrs = try? FileManager.default.attributesOfItem(atPath: url.path) {
            lastKnownModDate = attrs[.modificationDate] as? Date
            lastKnownFileSize = attrs[.size] as? UInt64
        }
    }

    private func checkForDiskChange() {
        guard let url = renderedPDFURL, !isOpenedFromBundle,
              let attrs = try? FileManager.default.attributesOfItem(atPath: url.path) else {
            return
        }
        let mod = attrs[.modificationDate] as? Date
        let size = attrs[.size] as? UInt64
        if mod != lastKnownModDate || size != lastKnownFileSize {
            changeBannerView.isHidden = false
        }
    }

    @objc private func reloadCurrentPDF() {
        guard let rendered = renderedPDFURL, let source = sourceDocumentURL else { return }
        loadPDF(
            renderedURL: rendered,
            sourceURL: source,
            displayName: pdfDisplayName,
            bundledAnnotations: nil,
            matchingSession: nil,
            fromBundle: isOpenedFromBundle,
            preserveDestination: true
        )
        showToast("Reloaded \(source.lastPathComponent)")
    }

    @objc private func dismissChangeBanner() {
        changeBannerView.isHidden = true
        if let url = renderedPDFURL {
            updateFileFingerprint(for: url)
        }
    }

    // MARK: - Layout Resolution

    private func pageLayout(for page: PDFPage, pageNumber: Int) -> PageLayout {
        if let cached = pageLayoutCache[pageNumber] {
            return cached
        }
        let bounds = page.bounds(for: .mediaBox)
        let words = PDFTextExtractor.extractWords(from: page)
        let layout = LayoutEngine.analyzePage(
            page: pageNumber,
            pageWidth: Double(bounds.width),
            pageHeight: Double(bounds.height),
            words: words
        )
        pageLayoutCache[pageNumber] = layout
        return layout
    }

    // MARK: - AnnotatingPDFViewDelegate

    func pdfView(_ view: AnnotatingPDFView, didSelectNewText quote: String, page: PDFPage, rects: [CGRect], anchorRectInView: NSRect) {
        guard let doc = pdfView.document else { return }
        let pageIdx = doc.index(for: page)
        guard pageIdx != NSNotFound else { return }
        let pageNum = pageIdx + 1

        let pdfBoxes = rects.map {
            PDFBox(x: Double($0.origin.x), y: Double($0.origin.y), width: Double($0.size.width), height: Double($0.size.height))
        }
        let normalizedQuote = LayoutEngine.normalizeSelectedText(quote)
        let layout = pageLayout(for: page, pageNumber: pageNum)

        var synctexSrc: String?
        if let pdfURL = renderedPDFURL, !isOpenedFromBundle, let firstBox = pdfBoxes.first {
            let pageBounds = page.bounds(for: .mediaBox)
            synctexSrc = SyncTeXResolver.resolve(
                pdfURL: pdfURL,
                page: pageNum,
                point: (x: firstBox.midX, y: firstBox.midY),
                pageHeight: Double(pageBounds.height)
            )
        }

        let location = LayoutEngine.resolveLocation(
            page: pageNum,
            selectionRects: pdfBoxes,
            pageLayout: layout,
            outlines: outlines,
            synctexSource: synctexSrc
        )

        pendingDraftContext = (page: pageNum, rects: pdfBoxes, quote: normalizedQuote, location: location)
        showCommentPopover(
            location: location,
            quote: normalizedQuote,
            initialComment: "",
            existingID: nil,
            anchorRectInView: anchorRectInView
        )
    }

    func pdfView(_ view: AnnotatingPDFView, didClickAnnotationID id: UUID, anchorRectInView: NSRect) {
        guard let annot = annotations.first(where: { $0.id == id }) else { return }
        pendingDraftContext = nil
        showCommentPopover(
            location: annot.location,
            quote: annot.quote,
            initialComment: annot.comment,
            existingID: annot.id,
            anchorRectInView: anchorRectInView
        )
    }

    func pdfViewDidClickBlankCanvas(_ view: AnnotatingPDFView) {
        guard activePopover != nil else { return }
        if ProcessInfo.processInfo.systemUptime - lastAppActivationTime < 0.25 {
            return
        }
        closeActivePopover(discardDraft: true)
    }

    private func showCommentPopover(
        location: AnnotationLocation,
        quote: String,
        initialComment: String,
        existingID: UUID?,
        anchorRectInView: NSRect
    ) {
        closeActivePopover(discardDraft: existingID != nil)

        let vc = CommentPopoverViewController(
            location: location,
            quote: quote,
            initialComment: initialComment,
            isExisting: existingID != nil
        )

        let popover = NSPopover()
        popover.contentViewController = vc
        popover.behavior = .applicationDefined
        popover.animates = true
        popover.delegate = self

        vc.onSave = { [weak self] commentText in
            guard let self else { return }
            let trimmed = commentText.trimmingCharacters(in: .whitespacesAndNewlines)
            if let id = existingID {
                if let idx = self.annotations.firstIndex(where: { $0.id == id }) {
                    self.annotations[idx].comment = trimmed
                    self.annotations[idx].updatedAt = Date()
                }
            } else if let draft = self.pendingDraftContext {
                let newAnnot = Annotation(
                    page: draft.page,
                    rects: draft.rects,
                    quote: draft.quote,
                    comment: trimmed,
                    location: draft.location
                )
                self.annotations.append(newAnnot)
            }
            self.pendingDraftContext = nil
            self.hasUnsavedChanges = true
            self.pdfView.clearDraftHighlight()
            self.pdfView.syncHighlights(annotations: self.annotations)
            self.persistActiveSession()
            popover.performClose(nil)
        }

        vc.onDelete = { [weak self] in
            guard let self, let id = existingID else { return }
            self.annotations.removeAll { $0.id == id }
            self.hasUnsavedChanges = !self.annotations.isEmpty
            self.pdfView.syncHighlights(annotations: self.annotations)
            self.persistActiveSession()
            popover.performClose(nil)
        }

        vc.onCancel = { [weak self] in
            self?.closeActivePopover(discardDraft: true)
        }

        self.activePopover = popover
        let clampedAnchor = anchorRectInView.intersection(pdfView.bounds)
        let targetRect = clampedAnchor.isEmpty ? NSRect(x: pdfView.bounds.midX, y: pdfView.bounds.midY, width: 1, height: 1) : clampedAnchor
        popover.show(relativeTo: targetRect, of: pdfView, preferredEdge: .maxY)
    }

    private func closeActivePopover(discardDraft: Bool) {
        if let pop = activePopover {
            activePopover = nil
            pop.performClose(nil)
        }
        if discardDraft {
            pendingDraftContext = nil
            pdfView.clearDraftHighlight()
        }
    }

    func popoverDidClose(_ notification: Notification) {
        activePopover = nil
        pendingDraftContext = nil
        pdfView.clearDraftHighlight()
    }

    // MARK: - Context Menu Actions

    func pdfViewDidRequestOpen(_ view: AnnotatingPDFView) {
        showOpenPanel()
    }

    func pdfViewDidRequestSaveAsBundle(_ view: AnnotatingPDFView) {
        guard let pdfURL = renderedPDFURL, let sourceURL = sourceDocumentURL else { return }
        if saveBundleSynchronously(
            pdfURL: pdfURL,
            sourceURL: sourceURL,
            displayName: pdfDisplayName,
            annotations: annotations
        ) {
            hasUnsavedChanges = false
            persistActiveSession()
        }
    }

    @discardableResult
    private func saveBundleSynchronously(
        pdfURL: URL,
        sourceURL: URL,
        displayName: String,
        annotations: [Annotation]
    ) -> Bool {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [Self.lisannoteUTType]
        panel.allowsOtherFileTypes = false
        let baseName = sourceURL.deletingPathExtension().lastPathComponent
        panel.nameFieldStringValue = "\(baseName).\(BundleArchiver.fileExtension)"
        panel.directoryURL = sourceURL.deletingLastPathComponent()
        panel.title = "Save As .lisannote"

        guard panel.runModal() == .OK, var destURL = panel.url else {
            return false
        }
        if destURL.pathExtension.lowercased() != BundleArchiver.fileExtension {
            destURL = destURL.appendingPathExtension(BundleArchiver.fileExtension)
        }
        let doc = AnnotationDocument(
            pdfFileName: displayName,
            updatedAt: Date(),
            annotations: annotations
        )
        do {
            try BundleArchiver.createBundle(
                pdfURL: pdfURL,
                pdfDisplayName: displayName,
                document: doc,
                destinationURL: destURL
            )
            showToast("Saved \(destURL.lastPathComponent)")
            return true
        } catch {
            showError(error.localizedDescription)
            return false
        }
    }

    func pdfViewDidRequestConsolidate(_ view: AnnotatingPDFView) {
        guard let sourceURL = sourceDocumentURL else { return }
        let markdown = MarkdownConsolidator.consolidate(
            pdfFileName: pdfDisplayName,
            annotations: annotations
        )
        let outURL = sourceURL.deletingPathExtension().appendingPathExtension("review.md")
        do {
            try markdown.write(to: outURL, atomically: true, encoding: .utf8)
            showToast("Consolidated \(annotations.count) annotations → \(outURL.lastPathComponent)")
        } catch {
            showError("Failed to write \(outURL.lastPathComponent): \(error.localizedDescription)")
        }
    }

    func pdfViewDidRequestConsolidateToClipboard(_ view: AnnotatingPDFView) {
        guard sourceDocumentURL != nil else { return }
        let markdown = MarkdownConsolidator.consolidate(
            pdfFileName: pdfDisplayName,
            annotations: annotations
        )
        let clipboardText = "Save and address the comments.\n\n" + markdown
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(clipboardText, forType: .string)
        showToast("Copied \(annotations.count) annotations to clipboard")
    }

    func pdfView(_ view: AnnotatingPDFView, didDropFileURL url: URL) {
        openFile(at: url)
    }

    // MARK: - Open Dialog & Zoom / Find Commands

    @objc func showOpenPanel() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.pdf, Self.lisannoteUTType]
        panel.allowsMultipleSelection = false
        panel.title = "Open PDF or .lisannote File"
        panel.begin { [weak self] response in
            guard response == .OK, let url = panel.url else { return }
            self?.openFile(at: url)
        }
    }

    @objc func zoomIn() {
        pdfView.zoomIn(nil)
    }

    @objc func zoomOut() {
        pdfView.zoomOut(nil)
    }

    @objc func zoomToFit() {
        pdfView.autoScales = true
    }

    @objc func showFindBar() {
        guard pdfView.document != nil else { return }
        findBarView.isHidden = false
        window?.makeFirstResponder(findField)
        findField.selectText(nil)
    }

    @objc func hideFindBar() {
        findBarView.isHidden = true
        findMatches.removeAll()
        currentFindIndex = -1
        pdfView.highlightedSelections = nil
        window?.makeFirstResponder(pdfView)
    }

    @objc func findNext() {
        guard !findMatches.isEmpty else { return }
        currentFindIndex = (currentFindIndex + 1) % findMatches.count
        focusCurrentFindMatch()
    }

    @objc func findPrevious() {
        guard !findMatches.isEmpty else { return }
        currentFindIndex = (currentFindIndex - 1 + findMatches.count) % findMatches.count
        focusCurrentFindMatch()
    }

    private func focusCurrentFindMatch() {
        guard currentFindIndex >= 0 && currentFindIndex < findMatches.count else { return }
        let match = findMatches[currentFindIndex]
        pdfView.setCurrentSelection(match, animate: true)
        pdfView.scrollSelectionToVisible(nil)
        findCountLabel.stringValue = "\(currentFindIndex + 1)/\(findMatches.count)"
    }

    func controlTextDidChange(_ obj: Notification) {
        guard let field = obj.object as? NSTextField, field == findField,
              let doc = pdfView.document else { return }
        let query = field.stringValue
        if query.isEmpty {
            findMatches.removeAll()
            currentFindIndex = -1
            pdfView.highlightedSelections = nil
            findCountLabel.stringValue = ""
            return
        }
        findMatches = doc.findString(query, withOptions: .caseInsensitive)
        pdfView.highlightedSelections = findMatches
        if findMatches.isEmpty {
            currentFindIndex = -1
            findCountLabel.stringValue = "0/0"
        } else {
            currentFindIndex = 0
            focusCurrentFindMatch()
        }
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        if commandSelector == #selector(NSResponder.cancelOperation(_:)) {
            hideFindBar()
            return true
        }
        if commandSelector == #selector(NSResponder.insertNewline(_:)) {
            if NSApp.currentEvent?.modifierFlags.contains(.shift) == true {
                findPrevious()
            } else {
                findNext()
            }
            return true
        }
        return false
    }

    // MARK: - Toast & Error Alerts

    private func showToast(_ message: String) {
        toastTimer?.invalidate()
        toastLabel.stringValue = message
        toastView.isHidden = false
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.15
            toastView.animator().alphaValue = 1.0
        }
        toastTimer = Timer.scheduledTimer(withTimeInterval: 2.0, repeats: false) { [weak self] _ in
            guard let self else { return }
            NSAnimationContext.runAnimationGroup({ ctx in
                ctx.duration = 0.25
                self.toastView.animator().alphaValue = 0.0
            }, completionHandler: {
                self.toastView.isHidden = true
            })
        }
    }

    private func showError(_ message: String) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "lisannote"
        alert.informativeText = message
        alert.addButton(withTitle: "OK")
        alert.runModal()
    }
}
