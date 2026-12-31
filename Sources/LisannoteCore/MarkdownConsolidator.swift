import Foundation

/// Generates clean, deterministic, LLM-agent-friendly Markdown from a list of annotations.
public enum MarkdownConsolidator {
    public static func consolidate(
        pdfFileName: String,
        annotations: [Annotation],
        generatedAt: Date = Date()
    ) -> String {
        // Sort annotations strictly in reading order: page -> line -> vertical position -> creation time.
        let sorted = annotations.sorted { a, b in
            if a.location.page != b.location.page {
                return a.location.page < b.location.page
            }
            if a.location.line != b.location.line {
                return a.location.line < b.location.line
            }
            if a.location.paragraph != b.location.paragraph {
                return a.location.paragraph < b.location.paragraph
            }
            return a.createdAt < b.createdAt
        }

        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        let timestamp = formatter.string(from: generatedAt)
        let hasSyncTeX = sorted.contains { $0.location.synctexSource != nil }

        var lines: [String] = []
        lines.append("---")
        lines.append("source_pdf: \(pdfFileName)")
        lines.append("annotations: \(sorted.count)")
        lines.append("synctex: \(hasSyncTeX)")
        lines.append("generated: \(timestamp)")
        lines.append("---")
        lines.append("")
        lines.append("# Review Annotations: \(pdfFileName)")
        lines.append("")

        if sorted.isEmpty {
            lines.append("_No annotations._")
            lines.append("")
            return lines.joined(separator: "\n")
        }

        for (index, annot) in sorted.enumerated() {
            let num = index + 1
            let loc = annot.location

            var headerParts: [String] = ["Page \(loc.page)"]
            if let col = loc.column {
                headerParts.append("Col \(col)")
            }
            headerParts.append("Paragraph \(loc.paragraph)")
            headerParts.append("Line \(loc.line)")

            var heading = "## \(num). \(headerParts.joined(separator: ", "))"
            if let section = loc.section, !section.isEmpty {
                heading += " — \(section)"
            }
            lines.append(heading)

            if let tex = loc.synctexSource, !tex.isEmpty {
                lines.append("- **LaTeX Source:** `\(tex)`")
            }

            let cleanQuote = annot.quote.trimmingCharacters(in: .whitespacesAndNewlines)
            lines.append("- **Quote:** \"\(cleanQuote)\"")

            let commentTrimmed = annot.comment.trimmingCharacters(in: .whitespacesAndNewlines)
            if commentTrimmed.contains("\n") {
                lines.append("- **Comment:**")
                for cLine in commentTrimmed.components(separatedBy: "\n") {
                    lines.append("  \(cLine)")
                }
            } else {
                lines.append("- **Comment:** \(commentTrimmed)")
            }

            lines.append("")
        }

        return lines.joined(separator: "\n")
    }
}
