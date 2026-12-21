import Foundation
import PDFKit
import UIKit
import Vision

struct PreparedDocument: Sendable {
    /// "pdf", "image" or "text": the request's `kind`.
    var kind: String
    /// The bytes stored in Docs and hashed for the idempotency key (UTF-8 for text).
    var data: Data
    var mediaType: String?
    var text: String?
    /// PDF text layer or on-device OCR.
    var ocrText: String?
    var fileExtension: String
}

enum PrepareError: Error, CustomStringConvertible {
    case unreadable, tooLarge

    var description: String {
        switch self {
        case .unreadable: return "This file could not be opened as a PDF or an image."
        case .tooLarge: return "This file is too large to read (the limit is about 14 MB). Paste its text instead."
        }
    }
}

/// Turns what the person picked into something that can be stored and sent: PDFs keep their bytes
/// and text layer; images are normalised to JPEG and read with on-device text recognition.
enum DocumentPreparer {
    static let maxBytes = 14 * 1024 * 1024
    private static let maxImageSide: CGFloat = 2400

    /// Reads the picked file's bytes (security-scoped when it comes from the file picker).
    static func readFile(_ url: URL) throws -> Data {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        return try Data(contentsOf: url)
    }

    static func isPDF(_ data: Data) -> Bool { data.starts(with: Array("%PDF-".utf8)) }

    static func fromFile(_ url: URL) async throws -> PreparedDocument {
        let data = try readFile(url)
        if isPDF(data) { return try await pdf(data) }
        guard let prepared = await fromImageData(data) else { throw PrepareError.unreadable }
        if prepared.data.count > maxBytes { throw PrepareError.tooLarge }
        return prepared
    }

    // MARK: PDF text layer with on-device OCR fallback

    /// A page's text layer is usable when letters make up a fair share of it. Some web pages printed to
    /// PDF embed fonts without Unicode maps, so PDFKit returns only digits and punctuation.
    static func isUsableText(_ text: String) -> Bool {
        var letters = 0
        var nonSpace = 0
        for ch in text where !ch.isWhitespace {
            nonSpace += 1
            if ch.isLetter { letters += 1 }
        }
        return letters >= 30 && Double(letters) >= 0.4 * Double(nonSpace)
    }

    static let pageSeparator = "\u{000C}"

    /// Per page: the text layer when usable, otherwise Vision OCR of the page rendered at 2x. Runs off the
    /// main thread; `progress` is told "Reading page n of N" before each OCR page.
    static func pdf(_ data: Data, progress: (@Sendable (String) -> Void)? = nil) async throws -> PreparedDocument {
        guard data.count <= maxBytes else { throw PrepareError.tooLarge }
        let text: String? = try await Task.detached(priority: .userInitiated) { () throws -> String? in
            guard let document = PDFDocument(data: data) else { throw PrepareError.unreadable }
            let count = document.pageCount
            var pages: [String] = []
            for index in 0..<count {
                guard let page = document.page(at: index) else { pages.append(""); continue }
                let layer = (page.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                if isUsableText(layer) { pages.append(layer); continue }
                progress?("Reading page \(index + 1) of \(count)")
                if let image = render(page), let ocr = recognizeText(in: image) {
                    pages.append(ocr.trimmingCharacters(in: .whitespacesAndNewlines))
                } else {
                    pages.append("")
                }
            }
            let joined = pages.joined(separator: pageSeparator)
            return pages.allSatisfy(\.isEmpty) ? nil : joined
        }.value
        return PreparedDocument(
            kind: "pdf", data: data, mediaType: "application/pdf", text: nil, ocrText: text, fileExtension: "pdf")
    }

    /// The page as an image about twice its size in points (long side capped).
    private static func render(_ page: PDFPage) -> CGImage? {
        let bounds = page.bounds(for: .mediaBox)
        guard bounds.width > 0, bounds.height > 0 else { return nil }
        var scale: CGFloat = 2
        let longest = max(bounds.width, bounds.height) * scale
        if longest > 3600 { scale *= 3600 / longest }
        let size = CGSize(width: bounds.width * scale, height: bounds.height * scale)
        return page.thumbnail(of: size, for: .mediaBox).cgImage
    }

    static func fromImageData(_ data: Data) async -> PreparedDocument? {
        await Task.detached(priority: .userInitiated) { () -> PreparedDocument? in
            guard let image = UIImage(data: data) else { return nil }
            let size = image.size
            let longest = max(size.width, size.height)
            let scale = longest > maxImageSide ? maxImageSide / longest : 1
            let target = CGSize(width: max(1, size.width * scale), height: max(1, size.height * scale))
            let format = UIGraphicsImageRendererFormat()
            format.scale = 1
            let normalised = UIGraphicsImageRenderer(size: target, format: format).image { _ in
                image.draw(in: CGRect(origin: .zero, size: target))
            }
            guard let jpeg = normalised.jpegData(compressionQuality: 0.82) else { return nil }
            let ocr = normalised.cgImage.flatMap { recognizeText(in: $0) }
            return PreparedDocument(
                kind: "image", data: jpeg, mediaType: "image/jpeg", text: nil,
                ocrText: (ocr?.isEmpty ?? true) ? nil : ocr, fileExtension: "jpg")
        }.value
    }

    static func fromText(_ text: String) -> PreparedDocument {
        PreparedDocument(kind: "text", data: Data(text.utf8), mediaType: nil, text: text, ocrText: nil, fileExtension: "txt")
    }

    /// Vision text recognition, accurate, Japanese and English.
    static func recognizeText(in image: CGImage) -> String? {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        request.recognitionLanguages = ["ja-JP", "en-US"]
        let handler = VNImageRequestHandler(cgImage: image, options: [:])
        do { try handler.perform([request]) } catch { return nil }
        let lines = (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }
        return lines.joined(separator: "\n")
    }
}
