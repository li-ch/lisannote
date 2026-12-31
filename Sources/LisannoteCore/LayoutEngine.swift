import Foundation

/// A word-level text token extracted from a PDF page (platform-agnostic input to LayoutEngine).
public struct WordBox: Equatable, Sendable {
    public var text: String
    public var box: PDFBox

    public init(text: String, box: PDFBox) {
        self.text = text
        self.box = box
    }
}

/// A PDF outline (bookmark) entry for section attribution.
public struct OutlineItem: Equatable, Sendable {
    public var title: String
    /// 1-based page number.
    public var page: Int
    /// Optional Y coordinate on the page (PDF bottom-left coordinates).
    public var y: Double?

    public init(title: String, page: Int, y: Double? = nil) {
        self.title = title
        self.page = page
        self.y = y
    }
}

/// A reconstructed line in reading order on a page.
public struct IndexedLine: Equatable, Sendable {
    /// 1-based line number relative to the page.
    public var lineNumber: Int
    /// 1-based paragraph number on the page.
    public var paragraphNumber: Int
    /// 1 or 2 for two-column body lines; nil for single-column or full-width spans.
    public var column: Int?
    public var box: PDFBox
    public var text: String

    public init(
        lineNumber: Int,
        paragraphNumber: Int,
        column: Int?,
        box: PDFBox,
        text: String
    ) {
        self.lineNumber = lineNumber
        self.paragraphNumber = paragraphNumber
        self.column = column
        self.box = box
        self.text = text
    }
}

/// Indexed layout of a single PDF page.
public struct PageLayout: Equatable, Sendable {
    public var page: Int
    public var pageWidth: Double
    public var pageHeight: Double
    public var isTwoColumn: Bool
    public var lines: [IndexedLine]

    public init(
        page: Int,
        pageWidth: Double,
        pageHeight: Double,
        isTwoColumn: Bool,
        lines: [IndexedLine]
    ) {
        self.page = page
        self.pageWidth = pageWidth
        self.pageHeight = pageHeight
        self.isTwoColumn = isTwoColumn
        self.lines = lines
    }
}

/// Deterministic layout analyzer that reconstructs columns, paragraphs, and page-relative lines.
public enum LayoutEngine {
    /// Reconstructs reading-order lines, columns, and paragraphs for one page.
    public static func analyzePage(
        page: Int,
        pageWidth: Double,
        pageHeight: Double,
        words: [WordBox]
    ) -> PageLayout {
        let validWords = words.filter {
            !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
            $0.box.width > 0.1 && $0.box.height > 0.1
        }
        guard !validWords.isEmpty else {
            return PageLayout(page: page, pageWidth: pageWidth, pageHeight: pageHeight, isTwoColumn: false, lines: [])
        }

        // 1. Detect whether the page has a two-column layout by checking for a vertical gutter near the center.
        let (isTwoColumn, gutterX) = detectTwoColumnGutter(words: validWords, pageWidth: pageWidth)

        // 2. Partition words into reading-order zones:
        //    - If 1-column: single zone (col = nil)
        //    - If 2-column: top full-width (above 2-col body), col 1, col 2, bottom full-width
        struct RawLine {
            var column: Int?
            var words: [WordBox]
            var box: PDFBox
            var text: String
        }

        var orderedRawLines: [RawLine] = []

        if !isTwoColumn {
            let lines = groupIntoLines(words: validWords)
            orderedRawLines = lines.map { RawLine(column: nil, words: $0.words, box: $0.box, text: $0.text) }
        } else {
            // Words that straddle the center gutter are full-width (titles, spanning headers, wide figures/tables).
            let gutterMargin = max(4.0, pageWidth * 0.008)
            var leftWords: [WordBox] = []
            var rightWords: [WordBox] = []
            var spanWords: [WordBox] = []

            for w in validWords {
                if w.box.maxX <= gutterX + gutterMargin {
                    leftWords.append(w)
                } else if w.box.minX >= gutterX - gutterMargin {
                    rightWords.append(w)
                } else {
                    spanWords.append(w)
                }
            }

            // Build preliminary lines in left/right/span sets.
            let leftLines = groupIntoLines(words: leftWords)
            let rightLines = groupIntoLines(words: rightWords)
            let spanLines = groupIntoLines(words: spanWords)

            // Determine vertical extent of the two-column body.
            let colTopY = max(leftLines.first?.box.maxY ?? 0, rightLines.first?.box.maxY ?? 0)
            let colBottomY = min(leftLines.last?.box.minY ?? pageHeight, rightLines.last?.box.minY ?? pageHeight)

            // Also detect full-width title/author lines that happen to have words on both sides of gutter
            // above the main two-column body (by checking if a left/right line sits above a span line).
            let topSpanLines = spanLines.filter { $0.box.midY >= colTopY - 2.0 }
            let bottomSpanLines = spanLines.filter { $0.box.midY <= colBottomY + 2.0 }
            let midSpanLines = spanLines.filter { $0.box.midY < colTopY - 2.0 && $0.box.midY > colBottomY + 2.0 }

            for l in topSpanLines {
                orderedRawLines.append(RawLine(column: nil, words: l.words, box: l.box, text: l.text))
            }
            for l in leftLines {
                orderedRawLines.append(RawLine(column: 1, words: l.words, box: l.box, text: l.text))
            }
            for l in midSpanLines {
                orderedRawLines.append(RawLine(column: nil, words: l.words, box: l.box, text: l.text))
            }
            for l in rightLines {
                orderedRawLines.append(RawLine(column: 2, words: l.words, box: l.box, text: l.text))
            }
            for l in bottomSpanLines {
                orderedRawLines.append(RawLine(column: nil, words: l.words, box: l.box, text: l.text))
            }
        }

        // 3. Segment lines into paragraphs and assign 1-based page-relative line numbers & paragraph numbers.
        var indexed: [IndexedLine] = []
        guard !orderedRawLines.isEmpty else {
            return PageLayout(page: page, pageWidth: pageWidth, pageHeight: pageHeight, isTwoColumn: isTwoColumn, lines: [])
        }

        // Estimate column edges and median vertical leading per column.
        let colMetrics = computeColumnMetrics(rawLines: orderedRawLines.map { ($0.column, $0.box) })

        var currentPara = 1
        for (idx, line) in orderedRawLines.enumerated() {
            if idx > 0 {
                let prev = orderedRawLines[idx - 1]
                if shouldStartNewParagraph(prev: (prev.column, prev.box), curr: (line.column, line.box), metrics: colMetrics) {
                    currentPara += 1
                }
            }
            indexed.append(
                IndexedLine(
                    lineNumber: idx + 1,
                    paragraphNumber: currentPara,
                    column: line.column,
                    box: line.box,
                    text: line.text
                )
            )
        }

        return PageLayout(
            page: page,
            pageWidth: pageWidth,
            pageHeight: pageHeight,
            isTwoColumn: isTwoColumn,
            lines: indexed
        )
    }

    /// Resolves structural location for a selection given its page layout, outlines, and optional SyncTeX source.
    public static func resolveLocation(
        page: Int,
        selectionRects: [PDFBox],
        pageLayout: PageLayout,
        outlines: [OutlineItem],
        synctexSource: String? = nil
    ) -> AnnotationLocation {
        guard let anchorRect = selectionRects.first else {
            return AnnotationLocation(
                page: page,
                column: nil,
                paragraph: 1,
                line: 1,
                section: nearestSection(page: page, y: nil, outlines: outlines),
                synctexSource: synctexSource
            )
        }

        // Find the line with the largest intersection area with the first selection rect.
        var bestLine: IndexedLine?
        var bestArea = 0.0
        for line in pageLayout.lines {
            let area = line.box.intersectionArea(with: anchorRect)
            if area > bestArea {
                bestArea = area
                bestLine = line
            }
        }

        // Fallback to nearest line by Euclidean distance if bounding boxes slightly missed.
        if bestLine == nil && !pageLayout.lines.isEmpty {
            bestLine = pageLayout.lines.min { a, b in
                let da = hypot(a.box.midX - anchorRect.midX, a.box.midY - anchorRect.midY)
                let db = hypot(b.box.midX - anchorRect.midX, b.box.midY - anchorRect.midY)
                return da < db
            }
        }

        let section = nearestSection(page: page, y: anchorRect.maxY, outlines: outlines)

        if let matched = bestLine {
            return AnnotationLocation(
                page: page,
                column: pageLayout.isTwoColumn ? matched.column : nil,
                paragraph: matched.paragraphNumber,
                line: matched.lineNumber,
                section: section,
                synctexSource: synctexSource
            )
        }

        return AnnotationLocation(
            page: page,
            column: nil,
            paragraph: 1,
            line: 1,
            section: section,
            synctexSource: synctexSource
        )
    }

    /// Normalizes selected PDF text: cleans line breaks and de-hyphenates wrapped words cleanly.
    public static func normalizeSelectedText(_ raw: String) -> String {
        let normalizedNewlines = raw
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")

        let rawLines = normalizedNewlines.components(separatedBy: "\n")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }

        guard !rawLines.isEmpty else { return "" }

        var result = rawLines[0]
        for i in 1..<rawLines.count {
            let next = rawLines[i]
            if result.hasSuffix("-") && !result.hasSuffix("--") {
                // Keep hyphen for common compound prefixes like "scale-out", "latency-sensitive", "end-to-end"
                // when the word before '-' is a short known compound stem or contains another hyphen.
                let lastToken = result.split(separator: " ").last.map(String.init) ?? ""
                let stem = String(lastToken.dropLast()).lowercased()
                let keepHyphenStems: Set<String> = [
                    "scale", "latency", "high", "low", "multi", "single", "two", "three",
                    "non", "sub", "pre", "post", "co", "re", "self", "cross", "inter",
                    "intra", "real", "end", "all", "fine", "coarse", "in", "out", "on", "off",
                    "zero", "one", "full", "half", "long", "short", "well", "open", "closed",
                    "user", "kernel", "host", "gpu", "cpu", "rdma", "cache", "memory", "lock",
                    "wait", "load", "time", "space", "line", "byte", "bit", "word", "page"
                ]
                if keepHyphenStems.contains(stem) || stem.contains("-") {
                    result += next
                } else {
                    result = String(result.dropLast()) + next
                }
            } else {
                result += " " + next
            }
        }

        // Collapse multiple internal spaces.
        while result.contains("  ") {
            result = result.replacingOccurrences(of: "  ", with: " ")
        }
        return result.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: - Private Helpers

    private static func detectTwoColumnGutter(words: [WordBox], pageWidth: Double) -> (Bool, Double) {
        guard pageWidth > 0, words.count >= 20 else { return (false, pageWidth / 2.0) }

        // Scan candidate gutter positions between 42% and 58% of page width.
        let minGutter = pageWidth * 0.42
        let maxGutter = pageWidth * 0.58
        let step = max(2.0, pageWidth * 0.005)

        var bestGutter = pageWidth / 2.0
        var bestScore = -Double.infinity

        var x = minGutter
        while x <= maxGutter {
            var crossing = 0
            var leftCount = 0
            var rightCount = 0
            for w in words {
                if w.box.minX < x && w.box.maxX > x {
                    crossing += 1
                } else if w.box.maxX <= x {
                    leftCount += 1
                } else {
                    rightCount += 1
                }
            }
            // A genuine two-column gutter has very few crossing words and substantial words on both sides.
            let minSide = min(leftCount, rightCount)
            let score = Double(minSide) - Double(crossing) * 6.0
            if score > bestScore {
                bestScore = score
                bestGutter = x
            }
            x += step
        }

        var crossing = 0
        var leftCount = 0
        var rightCount = 0
        for w in words {
            if w.box.minX < bestGutter && w.box.maxX > bestGutter {
                crossing += 1
            } else if w.box.maxX <= bestGutter {
                leftCount += 1
            } else {
                rightCount += 1
            }
        }

        let total = Double(words.count)
        let crossRatio = Double(crossing) / total
        let minSideRatio = Double(min(leftCount, rightCount)) / total

        // Two-column if < 12% of words cross the center gutter and each side has >= 20% of words.
        let isTwoCol = crossRatio < 0.12 && minSideRatio >= 0.20
        return (isTwoCol, bestGutter)
    }

    private struct LineCluster {
        var words: [WordBox]
        var box: PDFBox
        var text: String
    }

    private static func groupIntoLines(words: [WordBox]) -> [LineCluster] {
        guard !words.isEmpty else { return [] }

        // Sort top-to-bottom (descending midY in PDF coordinates), then left-to-right.
        let sorted = words.sorted {
            if abs($0.box.midY - $1.box.midY) > 1.0 {
                return $0.box.midY > $1.box.midY
            }
            return $0.box.minX < $1.box.minX
        }

        var clusters: [[WordBox]] = []
        var clusterMidYs: [Double] = []
        var clusterHeights: [Double] = []

        for w in sorted {
            var matchedIndex: Int?
            for i in clusters.indices.reversed() {
                let avgH = max(clusterHeights[i], w.box.height)
                if abs(w.box.midY - clusterMidYs[i]) <= 0.45 * avgH {
                    matchedIndex = i
                    break
                }
                // Since sorted descending by midY, once we're far above, stop scanning.
                if clusterMidYs[i] - w.box.midY > avgH * 2.0 {
                    break
                }
            }

            if let idx = matchedIndex {
                clusters[idx].append(w)
                let count = Double(clusters[idx].count)
                clusterMidYs[idx] = (clusterMidYs[idx] * (count - 1.0) + w.box.midY) / count
                clusterHeights[idx] = (clusterHeights[idx] * (count - 1.0) + w.box.height) / count
            } else {
                clusters.append([w])
                clusterMidYs.append(w.box.midY)
                clusterHeights.append(w.box.height)
            }
        }

        let result: [LineCluster] = clusters.map { group in
            let leftToRight = group.sorted { $0.box.minX < $1.box.minX }
            var unionBox = leftToRight[0].box
            for w in leftToRight.dropFirst() {
                unionBox = unionBox.union(with: w.box)
            }
            let text = leftToRight.map(\.text).joined(separator: " ")
            return LineCluster(words: leftToRight, box: unionBox, text: text)
        }

        // Final top-to-bottom sort by box.midY descending.
        return result.sorted { $0.box.midY > $1.box.midY }
    }

    private struct ColumnMetric {
        var leftEdge: Double
        var rightEdge: Double
        var medianLeading: Double
        var medianHeight: Double
    }

    private static func computeColumnMetrics(rawLines: [(Int?, PDFBox)]) -> [Int: ColumnMetric] {
        var grouped: [Int: [PDFBox]] = [:]
        for (col, box) in rawLines {
            let key = col ?? 0
            grouped[key, default: []].append(box)
        }

        var metrics: [Int: ColumnMetric] = [:]
        for (key, boxes) in grouped {
            let minXs = boxes.map(\.minX).sorted()
            let maxXs = boxes.map(\.maxX).sorted()
            let heights = boxes.map(\.height).sorted()

            // Use 15th percentile for left edge and 85th percentile for right edge to ignore indented/short lines.
            let leftEdge = minXs[min(minXs.count - 1, Int(Double(minXs.count) * 0.15))]
            let rightEdge = maxXs[min(maxXs.count - 1, Int(Double(maxXs.count) * 0.85))]
            let medianHeight = heights[heights.count / 2]

            var leadings: [Double] = []
            for i in 1..<boxes.count {
                let lead = boxes[i - 1].midY - boxes[i].midY
                if lead > 0.5 * medianHeight && lead < 3.0 * medianHeight {
                    leadings.append(lead)
                }
            }
            leadings.sort()
            let medianLeading = leadings.isEmpty ? medianHeight * 1.2 : leadings[leadings.count / 2]

            metrics[key] = ColumnMetric(
                leftEdge: leftEdge,
                rightEdge: rightEdge,
                medianLeading: medianLeading,
                medianHeight: medianHeight
            )
        }
        return metrics
    }

    private static func shouldStartNewParagraph(
        prev: (Int?, PDFBox),
        curr: (Int?, PDFBox),
        metrics: [Int: ColumnMetric]
    ) -> Bool {
        // Different column or zone always starts a new paragraph.
        if prev.0 != curr.0 {
            return true
        }

        let key = curr.0 ?? 0
        guard let m = metrics[key] else { return false }

        let leading = prev.1.midY - curr.1.midY
        // 1. Vertical gap significantly larger than normal line leading.
        if leading > m.medianLeading * 1.38 {
            return true
        }

        // 2. Significant font height jump (e.g. heading <-> body).
        let heightRatio = max(prev.1.height, curr.1.height) / max(1.0, min(prev.1.height, curr.1.height))
        if heightRatio > 1.22 {
            return true
        }

        // 3. First-line horizontal indentation (classic academic LaTeX paragraph indent).
        let indent = curr.1.minX - m.leftEdge
        let prevIndent = prev.1.minX - m.leftEdge
        if indent > m.medianHeight * 0.75 && indent < (m.rightEdge - m.leftEdge) * 0.25 && prevIndent < m.medianHeight * 0.5 {
            return true
        }

        // 4. Previous line ended clearly short of column right edge (>28% shortfall),
        //    and current line returns to left margin (avoids false splits on wrapped words/URLs).
        let colWidth = max(1.0, m.rightEdge - m.leftEdge)
        let prevShortfall = m.rightEdge - prev.1.maxX
        if prevShortfall > colWidth * 0.28 && abs(curr.1.minX - m.leftEdge) < m.medianHeight * 0.6 {
            return true
        }

        return false
    }

    private static func nearestSection(page: Int, y: Double?, outlines: [OutlineItem]) -> String? {
        guard !outlines.isEmpty else { return nil }
        var current: String?
        for item in outlines {
            if item.page < page {
                current = item.title
            } else if item.page == page {
                if let itemY = item.y, let targetY = y {
                    // In PDF bottom-left coordinates, higher Y means higher up on the page (precedes targetY).
                    if itemY >= targetY - 4.0 {
                        current = item.title
                    }
                } else {
                    current = item.title
                }
            } else {
                break
            }
        }
        return current
    }
}
