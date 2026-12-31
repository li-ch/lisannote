import Foundation
import LisannoteCore

var passed = 0
var failed = 0

func expect(_ condition: @autoclosure () -> Bool, _ message: String, file: String = #file, line: Int = #line) {
    if condition() {
        passed += 1
    } else {
        failed += 1
        fputs("FAIL [\(file):\(line)]: \(message)\n", stderr)
    }
}

func testTwoColumnLayoutIndexingAndLineNumbers() {
    var words: [WordBox] = []

    let col1P1: [(Double, [String])] = [
        (700, ["Modern", "latency-sensitive", "scale-out", "fabrics"]),
        (688, ["require", "predictable", "tail", "latency", "across"]),
        (676, ["thousands", "of", "endpoints."])
    ]
    for (y, lineWords) in col1P1 {
        var x = 54.0
        for w in lineWords {
            words.append(WordBox(text: w, box: PDFBox(x: x, y: y, width: 48, height: 10)))
            x += 54.0
        }
    }

    let col1P2: [(Double, [String])] = [
        (652, ["Second", "paragraph", "in", "column", "one"]),
        (640, ["continues", "here", "smoothly."])
    ]
    for (y, lineWords) in col1P2 {
        var x = 54.0
        for w in lineWords {
            words.append(WordBox(text: w, box: PDFBox(x: x, y: y, width: 42, height: 10)))
            x += 46.0
        }
    }

    let col2P3: [(Double, [String])] = [
        (700, ["Column", "two", "starts", "at", "top"]),
        (688, ["and", "continues", "down", "the", "right"]),
        (676, ["side", "of", "the", "page."])
    ]
    for (y, lineWords) in col2P3 {
        var x = 322.0
        for w in lineWords {
            words.append(WordBox(text: w, box: PDFBox(x: x, y: y, width: 42, height: 10)))
            x += 46.0
        }
    }

    let layout = LayoutEngine.analyzePage(page: 1, pageWidth: 612, pageHeight: 792, words: words)
    expect(layout.isTwoColumn, "Expected two-column detection")
    expect(layout.lines.count == 8, "Expected 8 lines, got \(layout.lines.count)")

    let loc1 = LayoutEngine.resolveLocation(
        page: 1,
        selectionRects: [PDFBox(x: 54, y: 700, width: 150, height: 10)],
        pageLayout: layout,
        outlines: [OutlineItem(title: "1 Introduction", page: 1, y: 740)]
    )
    expect(loc1.page == 1 && loc1.column == 1 && loc1.paragraph == 1 && loc1.line == 1, "Expected p1 c1 para1 line1, got \(loc1)")
    expect(loc1.section == "1 Introduction", "Expected section '1 Introduction'")

    let locCol2 = LayoutEngine.resolveLocation(
        page: 1,
        selectionRects: [PDFBox(x: 322, y: 700, width: 120, height: 10)],
        pageLayout: layout,
        outlines: [OutlineItem(title: "1 Introduction", page: 1, y: 740)]
    )
    expect(locCol2.column == 2 && locCol2.paragraph == 3 && locCol2.line == 6, "Expected c2 para3 line6, got \(locCol2)")
}

func testDehyphenation() {
    let s1 = LayoutEngine.normalizeSelectedText("Modern\nlatency-sensitive scale-\nout fabrics")
    expect(s1 == "Modern latency-sensitive scale-out fabrics", "Got: \(s1)")

    let s2 = LayoutEngine.normalizeSelectedText("quantiza-\ntion error")
    expect(s2 == "quantization error", "Got: \(s2)")
}

func testMarkdownConsolidation() {
    let a1 = Annotation(
        page: 1,
        rects: [PDFBox(x: 54, y: 700, width: 200, height: 10)],
        quote: "Modern latency-sensitive scale-out fabrics",
        comment: "should be scale up fabric",
        location: AnnotationLocation(
            page: 1,
            column: 1,
            paragraph: 1,
            line: 1,
            section: "1 Introduction",
            synctexSource: "sections/intro.tex:14"
        )
    )
    let a2 = Annotation(
        page: 2,
        rects: [PDFBox(x: 322, y: 500, width: 180, height: 10)],
        quote: "Table 1: Throughput comparison",
        comment: "Line 1 of comment\nLine 2 of comment",
        location: AnnotationLocation(
            page: 2,
            column: 2,
            paragraph: 4,
            line: 27,
            section: "4 Evaluation"
        )
    )

    let md = MarkdownConsolidator.consolidate(pdfFileName: "paper.pdf", annotations: [a2, a1])
    expect(md.contains("## 1. Page 1, Col 1, Paragraph 1, Line 1 — 1 Introduction"), "Missing item 1 header")
    expect(md.contains("- **LaTeX Source:** `sections/intro.tex:14`"), "Missing SyncTeX source")
    expect(md.contains("- **Quote:** \"Modern latency-sensitive scale-out fabrics\""), "Missing quote")
    expect(md.contains("- **Comment:** should be scale up fabric"), "Missing comment")
    expect(md.contains("## 2. Page 2, Col 2, Paragraph 4, Line 27 — 4 Evaluation"), "Missing item 2 header")
    expect(md.contains("  Line 1 of comment\n  Line 2 of comment"), "Missing multiline comment")
}

func testLisannoteBundleAndAutosaveRoundTrip() {
    do {
        let fm = FileManager.default
        let tmp = fm.temporaryDirectory.appendingPathComponent("lisannote-test-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tmp) }

        let fakePDF = tmp.appendingPathComponent("draft.pdf")
        try Data("%PDF-1.4\n%fake\n".utf8).write(to: fakePDF)

        let annot = Annotation(
            page: 1,
            rects: [PDFBox(x: 10, y: 20, width: 100, height: 12)],
            quote: "test quote",
            comment: "test comment",
            location: AnnotationLocation(page: 1, column: 1, paragraph: 1, line: 1)
        )
        let doc = AnnotationDocument(pdfFileName: "draft.pdf", annotations: [annot])
        let bundleURL = tmp.appendingPathComponent("draft.lisannote")

        try BundleArchiver.createBundle(pdfURL: fakePDF, document: doc, destinationURL: bundleURL)
        let extracted = try BundleArchiver.extractBundle(at: bundleURL)
        expect(extracted.pdfURL.lastPathComponent == "draft.pdf", "Extracted PDF name mismatch")
        expect(extracted.annotationsURL != nil, "Missing extracted annotations JSON")

        if let annotsURL = extracted.annotationsURL {
            let decoded = try AnnotationDocument.decodeJSON(from: Data(contentsOf: annotsURL))
            expect(decoded.annotations.count == 1, "Expected 1 decoded annotation")
            expect(decoded.annotations[0].quote == "test quote", "Quote mismatch")
            expect(decoded.annotations[0].comment == "test comment", "Comment mismatch")
        }

        // Verify single-slot session autosave overwrites cleanly and never writes next to PDF.
        let session = AutosaveSession(sourcePath: fakePDF.path, isDirty: true, document: doc)
        try AutosaveStore.saveSession(session)
        let restored = AutosaveStore.loadSession()
        expect(restored?.sourcePath == fakePDF.path, "Expected session sourcePath")
        expect(restored?.isDirty == true, "Expected dirty session flag")
        expect(restored?.document.annotations.count == 1, "Expected autosave restore")
        expect(!fm.fileExists(atPath: tmp.appendingPathComponent("draft.annots.json").path), "Autosave should not write next to PDF")
        AutosaveStore.clearSession()
        expect(AutosaveStore.loadSession() == nil, "Expected session cleared")
    } catch {
        expect(false, "Unexpected error: \(error)")
    }
}

testTwoColumnLayoutIndexingAndLineNumbers()
testDehyphenation()
testMarkdownConsolidation()
testLisannoteBundleAndAutosaveRoundTrip()

print("lisannote-test: \(passed) passed, \(failed) failed")
exit(failed == 0 ? 0 : 1)
