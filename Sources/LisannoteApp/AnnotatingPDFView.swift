import AppKit
import PDFKit
import LisannoteCore

protocol AnnotatingPDFViewDelegate: AnyObject {
    func pdfView(_ view: AnnotatingPDFView, didSelectNewText quote: String, page: PDFPage, rects: [CGRect], anchorRectInView: NSRect)
    func pdfView(_ view: AnnotatingPDFView, didClickAnnotationID id: UUID, anchorRectInView: NSRect)
    func pdfViewDidClickBlankCanvas(_ view: AnnotatingPDFView)
    func pdfViewDidRequestOpen(_ view: AnnotatingPDFView)
    func pdfViewDidRequestSaveAsBundle(_ view: AnnotatingPDFView)
    func pdfViewDidRequestConsolidate(_ view: AnnotatingPDFView)
    func pdfViewDidRequestConsolidateToClipboard(_ view: AnnotatingPDFView)
    func pdfView(_ view: AnnotatingPDFView, didDropFileURL url: URL)
}

/// Zero-chrome PDFView: left-drag selects text -> comment popover, click shaded highlight -> edit popover,
/// right-click opens minimal context menu, supports drag-and-drop of .pdf or .lisannote files.
final class AnnotatingPDFView: PDFView {
    static let annotationPrefix = "lisannote:"
    static let highlightColor = NSColor(calibratedRed: 1.0, green: 0.84, blue: 0.25, alpha: 0.30)
    static let draftHighlightColor = NSColor(calibratedRed: 0.35, green: 0.68, blue: 1.0, alpha: 0.25)

    weak var annotDelegate: AnnotatingPDFViewDelegate?

    private var mouseDownPointInWindow: NSPoint?
    private var draftAnnotations: [(PDFPage, PDFAnnotation)] = []

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        configure()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        configure()
    }

    private func configure() {
        autoScales = true
        displayMode = .singlePageContinuous
        displayDirection = .vertical
        displaysPageBreaks = true
        pageShadowsEnabled = true
        pageBreakMargins = NSEdgeInsets(top: 10, left: 0, bottom: 10, right: 0)
        backgroundColor = .white
        appearance = NSAppearance(named: .aqua)
        registerForDraggedTypes([.fileURL])
        configureEmbeddedScrollView()
    }

    override func layout() {
        super.layout()
        configureEmbeddedScrollView()
    }

    /// Forces the internal NSScrollView to use floating overlay scrollbars inside the PDF
    /// and a pure white background, ignoring system light/dark theme and legacy scrollbar gutters.
    func configureEmbeddedScrollView() {
        guard let scrollView = findEmbeddedScrollView(in: self) else { return }
        scrollView.appearance = NSAppearance(named: .aqua)
        scrollView.backgroundColor = .white
        scrollView.drawsBackground = true
        scrollView.scrollerStyle = .overlay
        scrollView.scrollerKnobStyle = .dark
        scrollView.hasHorizontalScroller = false
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.contentView.backgroundColor = .white
    }

    private func findEmbeddedScrollView(in view: NSView) -> NSScrollView? {
        for sub in view.subviews {
            if let sv = sub as? NSScrollView {
                return sv
            }
            if let nested = findEmbeddedScrollView(in: sub) {
                return nested
            }
        }
        return nil
    }

    // MARK: - Drag and Drop

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        if extractDroppedFileURL(from: sender) != nil {
            return .copy
        }
        return []
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        guard let url = extractDroppedFileURL(from: sender) else { return false }
        annotDelegate?.pdfView(self, didDropFileURL: url)
        return true
    }

    private func extractDroppedFileURL(from info: NSDraggingInfo) -> URL? {
        guard let items = info.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [
            .urlReadingFileURLsOnly: true
        ]) as? [URL] else {
            return nil
        }
        return items.first {
            let ext = $0.pathExtension.lowercased()
            return ext == "pdf" || ext == BundleArchiver.fileExtension
        }
    }

    // MARK: - Mouse Interaction (Left-Drag Selection & Click Highlight)

    override func mouseDown(with event: NSEvent) {
        mouseDownPointInWindow = event.locationInWindow
        super.mouseDown(with: event)
    }

    override func mouseUp(with event: NSEvent) {
        super.mouseUp(with: event)

        let downPoint = mouseDownPointInWindow ?? event.locationInWindow
        let upPoint = event.locationInWindow
        let dragDistance = hypot(upPoint.x - downPoint.x, upPoint.y - downPoint.y)
        mouseDownPointInWindow = nil

        // 1. Check if the user dragged to select text.
        if let selection = currentSelection,
           let rawText = selection.string?.trimmingCharacters(in: .whitespacesAndNewlines),
           !rawText.isEmpty,
           dragDistance > 3.0 {
            let lineSelections = selection.selectionsByLine()
            guard let firstPage = selection.pages.first else { return }

            var rectsOnFirstPage: [CGRect] = []
            for lineSel in lineSelections {
                for p in lineSel.pages where p == firstPage {
                    let b = lineSel.bounds(for: p)
                    if b.width > 0.5 && b.height > 0.5 {
                        rectsOnFirstPage.append(b)
                    }
                }
            }
            if rectsOnFirstPage.isEmpty {
                let fallback = selection.bounds(for: firstPage)
                if !fallback.isEmpty {
                    rectsOnFirstPage.append(fallback)
                }
            }

            guard let anchorPDFRect = rectsOnFirstPage.first else { return }
            let anchorInView = convert(anchorPDFRect, from: firstPage)

            clearSelection()
            showDraftHighlight(page: firstPage, rects: rectsOnFirstPage)
            annotDelegate?.pdfView(
                self,
                didSelectNewText: rawText,
                page: firstPage,
                rects: rectsOnFirstPage,
                anchorRectInView: anchorInView
            )
            return
        }

        // 2. Otherwise, if it was a click (not a drag), check if the user clicked an existing highlight shade.
        if dragDistance <= 4.0 {
            let pointInView = convert(event.locationInWindow, from: nil)
            if let page = page(for: pointInView, nearest: false) {
                let pointOnPage = convert(pointInView, to: page)
                if let hit = findLisannoteHighlight(at: pointOnPage, on: page) {
                    let anchorInView = convert(hit.bounds, from: page)
                    annotDelegate?.pdfView(self, didClickAnnotationID: hit.id, anchorRectInView: anchorInView)
                    return
                }
            }
            annotDelegate?.pdfViewDidClickBlankCanvas(self)
        }
    }

    // MARK: - Highlight Rendering (Non-Destructive In-Memory PDFAnnotations)

    func syncHighlights(annotations: [Annotation]) {
        guard let doc = document else { return }
        clearAllLisannoteHighlights()

        for annot in annotations {
            let pageIndex = annot.page - 1
            guard pageIndex >= 0 && pageIndex < doc.pageCount,
                  let page = doc.page(at: pageIndex) else {
                continue
            }
            for rect in annot.rects {
                let cgRect = CGRect(x: rect.x, y: rect.y, width: rect.width, height: rect.height)
                let pdfAnnot = PDFAnnotation(bounds: cgRect, forType: .highlight, withProperties: nil)
                pdfAnnot.color = Self.highlightColor
                pdfAnnot.userName = "\(Self.annotationPrefix)\(annot.id.uuidString)"
                pdfAnnot.shouldPrint = false
                page.addAnnotation(pdfAnnot)
            }
        }
        setNeedsDisplay(bounds)
    }

    func showDraftHighlight(page: PDFPage, rects: [CGRect]) {
        clearDraftHighlight()
        for rect in rects {
            let pdfAnnot = PDFAnnotation(bounds: rect, forType: .highlight, withProperties: nil)
            pdfAnnot.color = Self.draftHighlightColor
            pdfAnnot.userName = "\(Self.annotationPrefix)draft"
            pdfAnnot.shouldPrint = false
            page.addAnnotation(pdfAnnot)
            draftAnnotations.append((page, pdfAnnot))
        }
        setNeedsDisplay(bounds)
    }

    func clearDraftHighlight() {
        for (page, annot) in draftAnnotations {
            page.removeAnnotation(annot)
        }
        draftAnnotations.removeAll()
        setNeedsDisplay(bounds)
    }

    private func clearAllLisannoteHighlights() {
        guard let doc = document else { return }
        for i in 0..<doc.pageCount {
            guard let page = doc.page(at: i) else { continue }
            let toRemove = page.annotations.filter {
                ($0.userName ?? "").hasPrefix(Self.annotationPrefix)
            }
            for item in toRemove {
                page.removeAnnotation(item)
            }
        }
        draftAnnotations.removeAll()
    }

    private func findLisannoteHighlight(at point: CGPoint, on page: PDFPage) -> (id: UUID, bounds: CGRect)? {
        for pdfAnnot in page.annotations.reversed() {
            guard let name = pdfAnnot.userName,
                  name.hasPrefix(Self.annotationPrefix),
                  name != "\(Self.annotationPrefix)draft" else {
                continue
            }
            if pdfAnnot.bounds.insetBy(dx: -2, dy: -2).contains(point) {
                let uuidStr = String(name.dropFirst(Self.annotationPrefix.count))
                if let uuid = UUID(uuidString: uuidStr) {
                    return (uuid, pdfAnnot.bounds)
                }
            }
        }
        return nil
    }

    // MARK: - Minimal Right-Click Context Menu

    override func menu(for event: NSEvent) -> NSMenu? {
        let menu = NSMenu(title: "lisannote")
        let hasDoc = (document != nil)

        let openItem = NSMenuItem(title: "Open…", action: #selector(contextOpen), keyEquivalent: "")
        openItem.target = self
        menu.addItem(openItem)

        let saveAsItem = NSMenuItem(title: "Save As…", action: #selector(contextSaveAsBundle), keyEquivalent: "")
        saveAsItem.target = self
        saveAsItem.isEnabled = hasDoc
        menu.addItem(saveAsItem)

        menu.addItem(NSMenuItem.separator())

        let consolidateItem = NSMenuItem(title: "Consolidate", action: #selector(contextConsolidate), keyEquivalent: "")
        consolidateItem.target = self
        consolidateItem.isEnabled = hasDoc
        menu.addItem(consolidateItem)

        let consolidateClipItem = NSMenuItem(title: "Consolidate to Clipboard", action: #selector(contextConsolidateToClipboard), keyEquivalent: "")
        consolidateClipItem.target = self
        consolidateClipItem.isEnabled = hasDoc
        menu.addItem(consolidateClipItem)

        return menu
    }

    @objc private func contextOpen() {
        annotDelegate?.pdfViewDidRequestOpen(self)
    }

    @objc private func contextSaveAsBundle() {
        annotDelegate?.pdfViewDidRequestSaveAsBundle(self)
    }

    @objc private func contextConsolidate() {
        annotDelegate?.pdfViewDidRequestConsolidate(self)
    }

    @objc private func contextConsolidateToClipboard() {
        annotDelegate?.pdfViewDidRequestConsolidateToClipboard(self)
    }
}
