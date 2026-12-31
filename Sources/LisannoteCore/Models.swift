import Foundation

/// Platform-independent PDF coordinate rectangle (points, bottom-left origin).
public struct PDFBox: Codable, Equatable, Hashable, Sendable {
    public var x: Double
    public var y: Double
    public var width: Double
    public var height: Double

    public init(x: Double, y: Double, width: Double, height: Double) {
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }

    public var minX: Double { x }
    public var maxX: Double { x + width }
    public var minY: Double { y }
    public var maxY: Double { y + height }
    public var midX: Double { x + width / 2.0 }
    public var midY: Double { y + height / 2.0 }

    public func intersectionArea(with other: PDFBox) -> Double {
        let ix = max(0.0, min(maxX, other.maxX) - max(minX, other.minX))
        let iy = max(0.0, min(maxY, other.maxY) - max(minY, other.minY))
        return ix * iy
    }

    public func union(with other: PDFBox) -> PDFBox {
        let nx = min(minX, other.minX)
        let ny = min(minY, other.minY)
        let mx = max(maxX, other.maxX)
        let my = max(maxY, other.maxY)
        return PDFBox(x: nx, y: ny, width: mx - nx, height: my - ny)
    }
}

/// Structural location of an annotation within an academic PDF.
public struct AnnotationLocation: Codable, Equatable, Sendable {
    /// 1-based PDF page number.
    public var page: Int
    /// 1 or 2 on two-column pages; nil on single-column pages or full-width spans.
    public var column: Int?
    /// 1-based paragraph number on the page in reading order.
    public var paragraph: Int
    /// 1-based line number relative to the page in reading order.
    public var line: Int
    /// Nearest preceding section title from PDF outline or heading heuristics, if available.
    public var section: String?
    /// Optional SyncTeX source mapping (e.g., "sections/intro.tex:42").
    public var synctexSource: String?

    public init(
        page: Int,
        column: Int? = nil,
        paragraph: Int,
        line: Int,
        section: String? = nil,
        synctexSource: String? = nil
    ) {
        self.page = page
        self.column = column
        self.paragraph = paragraph
        self.line = line
        self.section = section
        self.synctexSource = synctexSource
    }
}

/// A single text annotation with its visual quads, quote, structural location, and user comment.
public struct Annotation: Codable, Identifiable, Equatable, Sendable {
    public var id: UUID
    /// 1-based page number (duplicated at top level for fast lookup).
    public var page: Int
    /// Line-level highlight rectangles in PDF page coordinates (bottom-left origin).
    public var rects: [PDFBox]
    /// Normalized selected text quote (de-hyphenated across line breaks).
    public var quote: String
    /// User's comment text (may contain newlines).
    public var comment: String
    /// Structural location resolved at creation/reload time.
    public var location: AnnotationLocation
    public var createdAt: Date
    public var updatedAt: Date

    public init(
        id: UUID = UUID(),
        page: Int,
        rects: [PDFBox],
        quote: String,
        comment: String,
        location: AnnotationLocation,
        createdAt: Date = Date(),
        updatedAt: Date = Date()
    ) {
        self.id = id
        self.page = page
        self.rects = rects
        self.quote = quote
        self.comment = comment
        self.location = location
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }
}

/// Top-level sidecar JSON document (`<paper>.annots.json`).
public struct AnnotationDocument: Codable, Equatable, Sendable {
    public static let currentSchemaVersion = 1

    public var schemaVersion: Int
    public var pdfFileName: String
    public var updatedAt: Date
    public var annotations: [Annotation]

    public init(
        schemaVersion: Int = AnnotationDocument.currentSchemaVersion,
        pdfFileName: String,
        updatedAt: Date = Date(),
        annotations: [Annotation] = []
    ) {
        self.schemaVersion = schemaVersion
        self.pdfFileName = pdfFileName
        self.updatedAt = updatedAt
        self.annotations = annotations
    }

    public static func makeEncoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }

    public static func makeDecoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }

    public func encodeJSON() throws -> Data {
        try Self.makeEncoder().encode(self)
    }

    public static func decodeJSON(from data: Data) throws -> AnnotationDocument {
        try Self.makeDecoder().decode(AnnotationDocument.self, from: data)
    }
}
