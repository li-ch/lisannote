import Foundation

public enum BundleArchiverError: LocalizedError {
    case zipFailed(String)
    case unzipFailed(String)
    case missingPDFInArchive

    public var errorDescription: String? {
        switch self {
        case .zipFailed(let msg): return "Failed to save .lisannote file: \(msg)"
        case .unzipFailed(let msg): return "Failed to open .lisannote file: \(msg)"
        case .missingPDFInArchive: return "The .lisannote file does not contain a PDF."
        }
    }
}

/// Manages `.lisannote` bundles (ZIP archives containing `<paper>.pdf` + `annotations.json`).
public enum BundleArchiver {
    public static let fileExtension = "lisannote"
    public static let annotationsEntryName = "annotations.json"

    /// Creates a `.lisannote` file at `destinationURL` containing the PDF and `annotations.json`.
    public static func createBundle(
        pdfURL: URL,
        pdfDisplayName: String? = nil,
        document: AnnotationDocument,
        destinationURL: URL
    ) throws {
        let fm = FileManager.default
        let stagingDir = fm.temporaryDirectory.appendingPathComponent("lisannote-pack-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: stagingDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: stagingDir) }

        let pdfName = pdfDisplayName ?? pdfURL.lastPathComponent
        let stagedPDF = stagingDir.appendingPathComponent(pdfName)
        let stagedJSON = stagingDir.appendingPathComponent(annotationsEntryName)

        try fm.copyItem(at: pdfURL, to: stagedPDF)
        let jsonData = try document.encodeJSON()
        try jsonData.write(to: stagedJSON, options: .atomic)

        if fm.fileExists(atPath: destinationURL.path) {
            try fm.removeItem(at: destinationURL)
        }

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
        proc.currentDirectoryURL = stagingDir
        proc.arguments = ["-q", "-j", destinationURL.path, stagedPDF.path, stagedJSON.path]

        let errPipe = Pipe()
        proc.standardError = errPipe
        try proc.run()
        proc.waitUntilExit()

        if proc.terminationStatus != 0 {
            let errMsg = String(data: errPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? "exit \(proc.terminationStatus)"
            throw BundleArchiverError.zipFailed(errMsg)
        }
    }

    /// Extracts a `.lisannote` bundle into a temporary directory and returns the extracted PDF and annotations JSON URLs.
    public static func extractBundle(at bundleURL: URL) throws -> (pdfURL: URL, annotationsURL: URL?) {
        let fm = FileManager.default
        let extractDir = fm.temporaryDirectory.appendingPathComponent("lisannote-open-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: extractDir, withIntermediateDirectories: true)

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
        proc.arguments = ["-q", "-o", bundleURL.path, "-d", extractDir.path]

        let errPipe = Pipe()
        proc.standardError = errPipe
        try proc.run()
        proc.waitUntilExit()

        if proc.terminationStatus != 0 {
            let errMsg = String(data: errPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? "exit \(proc.terminationStatus)"
            throw BundleArchiverError.unzipFailed(errMsg)
        }

        let contents = try fm.contentsOfDirectory(at: extractDir, includingPropertiesForKeys: nil)
        guard let pdf = contents.first(where: { $0.pathExtension.lowercased() == "pdf" }) else {
            throw BundleArchiverError.missingPDFInArchive
        }
        let annots = contents.first(where: { $0.lastPathComponent.lowercased() == annotationsEntryName })
            ?? contents.first(where: { $0.pathExtension.lowercased() == "json" })

        return (pdf, annots)
    }
}

/// Single-slot active session state stored in app-internal storage (constant O(1) disk space).
public struct AutosaveSession: Codable, Equatable, Sendable {
    public var sourcePath: String
    public var isDirty: Bool
    public var document: AnnotationDocument

    public init(sourcePath: String, isDirty: Bool, document: AnnotationDocument) {
        self.sourcePath = sourcePath
        self.isDirty = isDirty
        self.document = document
    }
}

/// Manages a single app-internal autosave file (`session.json`) so disk usage never grows across PDFs.
public enum AutosaveStore {
    public static func storageDirectory() -> URL {
        let fm = FileManager.default
        if let appSupport = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first {
            let dir = appSupport.appendingPathComponent("lisannote", isDirectory: true)
            do {
                try fm.createDirectory(at: dir, withIntermediateDirectories: true)
                if fm.isWritableFile(atPath: dir.path) {
                    return dir
                }
            } catch {
                // Fall through to temporaryDirectory.
            }
        }
        let fallback = fm.temporaryDirectory.appendingPathComponent("lisannote", isDirectory: true)
        try? fm.createDirectory(at: fallback, withIntermediateDirectories: true)
        return fallback
    }

    public static func sessionURL() -> URL {
        storageDirectory().appendingPathComponent("session.json")
    }

    /// Saves the single active session, removing any legacy multi-file `autosave/` folder if present.
    public static func saveSession(_ session: AutosaveSession) throws {
        cleanupLegacyDirectory()
        let data = try AnnotationDocument.makeEncoder().encode(session)
        try data.write(to: sessionURL(), options: .atomic)
    }

    /// Loads the single active session if present.
    public static func loadSession() -> AutosaveSession? {
        guard let data = try? Data(contentsOf: sessionURL()) else { return nil }
        return try? AnnotationDocument.makeDecoder().decode(AutosaveSession.self, from: data)
    }

    /// Clears the active session autosave completely.
    public static func clearSession() {
        try? FileManager.default.removeItem(at: sessionURL())
        cleanupLegacyDirectory()
    }

    private static func cleanupLegacyDirectory() {
        let legacy = storageDirectory().appendingPathComponent("autosave", isDirectory: true)
        if FileManager.default.fileExists(atPath: legacy.path) {
            try? FileManager.default.removeItem(at: legacy)
        }
    }
}
