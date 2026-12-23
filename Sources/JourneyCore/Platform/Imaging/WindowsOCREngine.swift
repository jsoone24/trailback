#if os(Windows) && canImport(CWinOCR)
import CWinOCR
import Foundation

/// Windows' built-in OCR (Windows.Media.Ocr) as the text recognition engine on Windows.
struct WindowsOCREngine: TextRecognitionEngine {
    /// The engine when Windows has at least one OCR language installed.
    static var available: WindowsOCREngine? { installed().isEmpty ? nil : WindowsOCREngine() }

    /// Windows' tags ("ko", "en-US") as the app's ("ko-KR", "en-US"), with the tag Windows wants.
    static func installed() -> [(app: String, windows: String)] {
        var buffer = [CChar](repeating: 0, count: 4096)
        guard cwinocr_languages(&buffer, Int32(buffer.count)) > 0 else { return [] }
        let tags = String(cString: buffer).split(separator: ",").map(String.init)
        return tags.map { tag in
            let lower = tag.lowercased()
            if lower == "ko" || lower.hasPrefix("ko-") { return ("ko-KR", tag) }
            if lower == "en" || lower.hasPrefix("en-") { return (lower == "en-us" || lower == "en" ? "en-US" : tag, tag) }
            if lower == "ja" || lower.hasPrefix("ja-") { return ("ja-JP", tag) }
            if lower.hasPrefix("zh-hans") || lower == "zh-cn" { return ("zh-Hans", tag) }
            return (tag, tag)
        }
    }

    var revision: Int { 1 }

    func supportedLanguages() -> [String] { Self.installed().map(\.app) }

    func recognize(_ image: RasterImage, languages: [String]) throws -> [RecognizedTextLine] {
        // One Windows engine reads one language (Korean's also reads Latin letters), so each wanted language that is installed
        // reads the picture in turn and a line another language already gave is not added twice.
        let installed = Self.installed()
        var tags: [String] = []
        for wanted in languages {
            if let tag = installed.first(where: { $0.app == wanted })?.windows, !tags.contains(tag) { tags.append(tag) }
        }
        guard !tags.isEmpty else { throw NativeOCRError.invalidInput }
        var result: [RecognizedTextLine] = []
        var seen = Set<String>()
        for (index, tag) in tags.enumerated() {
            do {
                for line in try recognize(image, tag: tag) where seen.insert(line.text.lowercased()).inserted { result.append(line) }
            } catch {
                // A language that cannot be read does not cancel the ones that can; only when none can does it fail.
                if index == tags.count - 1, result.isEmpty { throw error }
            }
        }
        return result
    }

    private func recognize(_ image: RasterImage, tag: String) throws -> [RecognizedTextLine] {
        var lines: UnsafeMutablePointer<cwinocr_line>?
        let count = image.rgba.withUnsafeBufferPointer { pixels in
            cwinocr_recognize(pixels.baseAddress, Int32(image.width), Int32(image.height), tag, &lines)
        }
        guard count >= 0 else { throw NativeOCRError.unavailable(String(localized: "문자 인식 엔진의 처리를 마치지 못했습니다.")) }
        defer { cwinocr_free(lines, count) }
        guard let lines, count > 0 else { return [] }
        let width = Double(image.width), height = Double(image.height)
        return (0..<Int(count)).compactMap { index in
            let line = lines[index]
            guard let text = line.text.map({ String(cString: $0) }), !text.isEmpty else { return nil }
            // Vision's boxes are normalized with the origin at the bottom left.
            return RecognizedTextLine(text: text, confidence: 1, x: line.x / width, y: 1 - (line.y + line.height) / height,
                                      width: line.width / width, height: line.height / height)
        }
    }
}
#endif
