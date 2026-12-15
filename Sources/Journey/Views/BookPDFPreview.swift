import SwiftUI
import PDFKit
import JourneyCore

/// PDFKit displays the same immutable bytes that Save exports.
struct BookPDFPreview: NSViewRepresentable {
    struct PageRequest {
        let id = UUID()
        let pdfSHA256: String
        let pageNumber: Int
    }
    let result: BookExportResult
    let pageRequest: PageRequest?
    final class Coordinator { var digest: String?; var lastPageRequestID: UUID? }
    func makeCoordinator() -> Coordinator { Coordinator() }
    func makeNSView(context: Context) -> PDFView {
        let view = PDFView()
        view.displayMode = .singlePageContinuous
        view.autoScales = true
        view.backgroundColor = .underPageBackgroundColor
        view.setAccessibilityLabel(String(localized: "여행 책 PDF 미리보기"))
        return view
    }
    func updateNSView(_ view: PDFView, context: Context) {
        if context.coordinator.digest != result.sha256 {
            view.document = PDFDocument(data: result.data)
            view.autoScales = true
            context.coordinator.digest = result.sha256
            context.coordinator.lastPageRequestID = nil
        }
        guard let request = pageRequest, request.pdfSHA256 == result.sha256,
              request.id != context.coordinator.lastPageRequestID, request.pageNumber > 0,
              let page = view.document?.page(at: request.pageNumber - 1) else { return }
        view.go(to: page)
        context.coordinator.lastPageRequestID = request.id
    }
}
