import Foundation
import PDFKit
import LisannoteCore

/// Bridges PDFKit's PDFPage and PDFOutline into platform-agnostic LisannoteCore structures.
enum PDFTextExtractor {
    /// Extracts word-level bounding boxes from a PDFPage in PDF page coordinates (bottom-left origin).
    static func extractWords(from page: PDFPage) -> [WordBox] {
        guard let text = page.string, !text.isEmpty else { return [] }

        let nsText = text as NSString
        let length = nsText.length
        var words: [WordBox] = []
        words.reserveCapacity(max(64, length / 5))

        var currentChars: [unichar] = []
        var currentBox: CGRect?

        func flushWord() {
            guard !currentChars.isEmpty, let box = currentBox else {
                currentChars.removeAll(keepingCapacity: true)
                currentBox = nil
                return
            }
            let wordStr = String(utf16CodeUnits: currentChars, count: currentChars.count)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !wordStr.isEmpty && box.width > 0.1 && box.height > 0.1 {
                words.append(
                    WordBox(
                        text: wordStr,
                        box: PDFBox(
                            x: Double(box.origin.x),
                            y: Double(box.origin.y),
                            width: Double(box.size.width),
                            height: Double(box.size.height)
                        )
                    )
                )
            }
            currentChars.removeAll(keepingCapacity: true)
            currentBox = nil
        }

        let whitespaceSet = CharacterSet.whitespacesAndNewlines

        for i in 0..<length {
            let ch = nsText.character(at: i)
            let isSpace: Bool
            if let scalar = UnicodeScalar(ch) {
                isSpace = whitespaceSet.contains(scalar)
            } else {
                isSpace = false
            }

            if isSpace {
                flushWord()
                continue
            }

            let charRect = page.characterBounds(at: i)
            if charRect.isEmpty || charRect.isNull || charRect.isInfinite {
                continue
            }

            // If there is an unusually large horizontal or vertical jump between consecutive non-space characters
            // (e.g., across columns or table cells without an explicit space character), split the word.
            if let prev = currentBox {
                let verticalJump = abs(charRect.midY - prev.midY) > max(prev.height, charRect.height) * 0.65
                let horizontalGap = charRect.minX - prev.maxX
                let horizontalJump = horizontalGap > max(prev.height, charRect.height) * 0.6 || horizontalGap < -max(prev.height, charRect.height) * 1.5
                if verticalJump || horizontalJump {
                    flushWord()
                }
            }

            currentChars.append(ch)
            if let existing = currentBox {
                currentBox = existing.union(charRect)
            } else {
                currentBox = charRect
            }
        }

        flushWord()
        return words
    }

    /// Flattens the document's PDF outline (bookmarks) into an ordered list of OutlineItems.
    static func extractOutlines(from document: PDFDocument) -> [OutlineItem] {
        guard let root = document.outlineRoot else { return [] }
        var items: [OutlineItem] = []

        func walk(_ node: PDFOutline) {
            if let label = node.label?.trimmingCharacters(in: .whitespacesAndNewlines),
               !label.isEmpty,
               let dest = node.destination,
               let page = dest.page {
                let pageIndex = document.index(for: page)
                if pageIndex != NSNotFound {
                    let yVal: Double? = dest.point.y.isFinite ? Double(dest.point.y) : nil
                    items.append(OutlineItem(title: label, page: pageIndex + 1, y: yVal))
                }
            }
            for i in 0..<node.numberOfChildren {
                if let child = node.child(at: i) {
                    walk(child)
                }
            }
        }

        walk(root)
        return items
    }
}
