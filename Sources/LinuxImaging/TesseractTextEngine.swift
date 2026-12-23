#if os(Linux)
import CTesseract
import Foundation
import JourneyCore

/// Reads the text in photos with the system Tesseract (Linux), where the Mac uses Vision.
///
/// Tesseract is loaded when the app runs (libtesseract.so.5), so building needs no Tesseract
/// install; without it, text recognition stays unavailable. Every call starts its own Tesseract,
/// so calls from several threads never share one. Wanted languages are read together
/// ("kor+eng"), like Vision reading a sign with Korean and English on it.
public struct TesseractTextEngine: TextRecognitionEngine {
    public enum Failure: Error { case noLanguage, engineFailed }

    /// The app's languages and Tesseract's names for them.
    static let names: [(app: String, tesseract: String)] = [
        ("ko-KR", "kor"), ("en-US", "eng"), ("ja-JP", "jpn"), ("zh-Hans", "chi_sim"), ("zh-Hant", "chi_tra"),
        ("fr-FR", "fra"), ("de-DE", "deu"), ("es-ES", "spa"), ("it-IT", "ita"), ("pt-BR", "por")
    ]

    /// The engine when Tesseract loads and has at least one language the app knows.
    public static var available: TesseractTextEngine? {
        guard ctess_available() == 1 else { return nil }
        let engine = TesseractTextEngine()
        return engine.supportedLanguages().isEmpty ? nil : engine
    }

    public init() {}

    public var revision: Int { 1 }

    public func supportedLanguages() -> [String] {
        let installed = Self.installedNames()
        return Self.names.filter { installed.contains($0.tesseract) }.map(\.app)
    }

    public func recognize(_ image: RasterImage, languages: [String]) throws -> [RecognizedTextLine] {
        let installed = Self.installedNames()
        let wanted = languages.compactMap { tag in Self.names.first { $0.app == tag }?.tesseract }.filter(installed.contains)
        guard !wanted.isEmpty else { throw Failure.noLanguage }
        var lines: UnsafeMutablePointer<ctess_line>?
        let count = image.rgba.withUnsafeBufferPointer { pixels in
            ctess_recognize(pixels.baseAddress, Int32(image.width), Int32(image.height), wanted.joined(separator: "+"), &lines)
        }
        guard count >= 0 else { throw Failure.engineFailed }
        defer { ctess_free_lines(lines, count) }
        guard let lines else { return [] }
        let width = Double(image.width), height = Double(image.height)
        return (0..<Int(count)).compactMap { index in
            let line = lines[index]
            guard let raw = line.text else { return nil }
            let text = String(cString: raw).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { return nil }
            // Vision's boxes are normalized with the origin at the bottom left.
            return RecognizedTextLine(text: text, confidence: max(0, min(1, Double(line.confidence) / 100)),
                                      x: Double(line.left) / width, y: 1 - Double(line.bottom) / height,
                                      width: Double(line.right - line.left) / width, height: Double(line.bottom - line.top) / height)
        }
    }

    /// Languages Tesseract finds trained data for on this machine.
    static func installedNames() -> Set<String> {
        var buffer = [CChar](repeating: 0, count: 8192)
        guard ctess_languages(&buffer, Int32(buffer.count)) > 0 else { return [] }
        return Set(String(cString: buffer).split(separator: ",").map(String.init))
    }
}
#endif
