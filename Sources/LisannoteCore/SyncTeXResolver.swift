import Foundation

/// Resolves PDF (page, x, y) coordinates back to LaTeX source `file.tex:line` using `synctex` when available.
public enum SyncTeXResolver {
    private static let candidatePaths = [
        "/Library/TeX/texbin/synctex",
        "/opt/homebrew/bin/synctex",
        "/usr/local/bin/synctex",
        "/usr/bin/synctex"
    ]

    /// Finds an installed `synctex` binary if present.
    public static func findBinary() -> String? {
        for path in candidatePaths where FileManager.default.isExecutableFile(atPath: path) {
            return path
        }
        return nil
    }

    /// Checks whether a `.synctex.gz` or `.synctex` sibling exists for the given PDF URL.
    public static func hasSyncTeXFile(for pdfURL: URL) -> Bool {
        let base = pdfURL.deletingPathExtension()
        let gz = base.appendingPathExtension("synctex.gz")
        let plain = base.appendingPathExtension("synctex")
        return FileManager.default.fileExists(atPath: gz.path) ||
               FileManager.default.fileExists(atPath: plain.path)
    }

    /// Resolves a PDF point (bottom-left origin) to a relative `file.tex:line` string.
    /// Returns nil silently if `synctex` or `.synctex.gz` is unavailable.
    public static func resolve(
        pdfURL: URL,
        page: Int,
        point: (x: Double, y: Double),
        pageHeight: Double
    ) -> String? {
        guard hasSyncTeXFile(for: pdfURL), let bin = findBinary() else {
            return nil
        }

        // SyncTeX uses top-left origin in PDF points (72 dpi).
        let topY = max(0.0, pageHeight - point.y)
        let inputArg = String(format: "%d:%.2f:%.2f:%@", page, point.x, topY, pdfURL.path)

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: bin)
        proc.arguments = ["edit", "-o", inputArg]

        let pipe = Pipe()
        proc.standardOutput = pipe
        proc.standardError = Pipe()

        do {
            try proc.run()
            proc.waitUntilExit()
        } catch {
            return nil
        }

        guard proc.terminationStatus == 0 else { return nil }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        guard let output = String(data: data, encoding: .utf8) else { return nil }

        var inputFile: String?
        var lineNumber: Int?

        for line in output.components(separatedBy: .newlines) {
            if line.hasPrefix("Input:") {
                inputFile = String(line.dropFirst("Input:".count)).trimmingCharacters(in: .whitespaces)
            } else if line.hasPrefix("Line:") {
                let raw = String(line.dropFirst("Line:".count)).trimmingCharacters(in: .whitespaces)
                lineNumber = Int(raw)
            }
            if inputFile != nil && lineNumber != nil {
                break
            }
        }

        guard let file = inputFile, let lineNum = lineNumber, lineNum > 0 else {
            return nil
        }

        // Make path relative to the PDF's directory when possible for cleaner output.
        let pdfDir = pdfURL.deletingLastPathComponent().standardizedFileURL.path
        let normalizedFile = URL(fileURLWithPath: file).standardizedFileURL.path
        let displayPath: String
        if normalizedFile.hasPrefix(pdfDir + "/") {
            displayPath = String(normalizedFile.dropFirst(pdfDir.count + 1))
        } else {
            displayPath = URL(fileURLWithPath: normalizedFile).lastPathComponent
        }

        return "\(displayPath):\(lineNum)"
    }
}
