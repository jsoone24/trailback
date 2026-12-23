import Foundation
#if canImport(CoreText)
import CoreText
import CoreGraphics
import ImageIO
#endif

/// Local print renderer. Coordinates use PDF points; pages are drawn through a `BookCanvas`
/// (Core Graphics and CoreText on the Mac, `PortableBookCanvas` elsewhere).
final class BookPDFRenderer {
    /// A whole trip with a few dozen photos a day is a normal book. The limits only stop a
    /// runaway export from filling memory; they are not a reason to refuse an ordinary trip.
    static let byteLimit = 768 * 1024 * 1024
    static let pageLimit = 1500
    /// The pages a book needs before its text and maps: the cover, a first page for each day and, in
    /// the photo book, a page for each photo. Checked before printing so a photo book that would run
    /// past `pageLimit` stops at once instead of after reading its originals.
    static func estimatedPages(layout: BookLayout, chapters: [BookChapter]) -> Int {
        1 + chapters.count + (layout == .photobook ? chapters.reduce(0) { $0 + $1.photoIDs.count } : 0)
    }
    struct Photo {
        let data: Data
        let originalAsset: BookPhotoAsset?
    }
    private let book: BookSnapshot
    #if canImport(CoreText)
    private let regular: CGFont
    private let bold: CGFont
    #else
    private let regular: TrueTypeFont
    private let bold: TrueTypeFont
    #endif
    private var canvas: (any BookCanvas)!
    private var page = 0
    private var top: CGFloat = 70
    private let width: CGFloat = 595.28
    private let height: CGFloat = 841.89
    private let margin: CGFloat = 48
    private var issues: [BookExportIssue] = []
    private let photoNames: [UUID: String]
    private let includesRetainedPreviews: Bool
    /// Where a memo's pasted file is stored, so a pasted image prints where it was written.
    private let attachment: (String) -> URL?
    /// The map pictures made for this book, by map ID. A map without one prints as a schematic.
    private let maps: [UUID: BookMapBackground]
    private let plans: [UUID: BookMapPlan]
    private var assets: [BookPhotoAsset] = []
    private var chapterOriginalAssets: [UUID: BookPhotoAsset] = [:]
    private var chapterPreviewDigests: [UUID: String] = [:]
    /// The day's photos left out because their originals could not be read and previews were not
    /// allowed. They are told once at the end of the day, not one line per photo. `slot` is where the
    /// photo's row goes in the check list, so the list stays in photo order.
    private var chapterUnreadable: [(id: UUID, slot: Int, page: Int)] = []
    /// How many photos of the day carry a "사진 N" line, so the printed numbers run without gaps.
    /// A journal photo read and sized for its cell, waiting for the rest of its row.
    private struct Queued {
        let image: BookImage
        let size: CGSize
        let label: String
        /// The caption and quality notes printed under the row, with their type size.
        let notes: [(String, CGFloat)]
        /// The check-list rows that wait for the page the row lands on.
        let issues: [Int]
    }
    /// The journal prints a day's photos three to a row, each fitted upright inside a square cell.
    static let gridColumns = 3
    static let gridGutter: CGFloat = 8
    private var gridCell: CGFloat { (width - 2 * margin - CGFloat(Self.gridColumns - 1) * Self.gridGutter) / CGFloat(Self.gridColumns) }
    private var row: [Queued] = []
    /// A photo group's heading held back for the first row of its photos, and whether headings are held now.
    private var pendingHeading: (text: String, size: CGFloat)?
    private var holdsHeading = false
    /// Where each photo was drawn: its page and rectangle in PDF points.
    private(set) var placements: [(page: Int, rect: CGRect)] = []
    private var runningTitle = ""

    init(book: BookSnapshot, fontDirectory: URL, photoNames: [UUID: String], includesRetainedPreviews: Bool,
         maps: [UUID: BookMapBackground] = [:], attachment: @escaping (String) -> URL? = { _ in nil }) throws {
        #if canImport(CoreText)
        func load(_ name: String) throws -> CGFont {
            guard let provider = CGDataProvider(url: fontDirectory.appendingPathComponent("PDF").appendingPathComponent(name + ".ttf") as CFURL),
                  let font = CGFont(provider) else { throw BookExportError.font }
            return font
        }
        #else
        func load(_ name: String) throws -> TrueTypeFont {
            guard let font = try? TrueTypeFont(url: fontDirectory.appendingPathComponent("PDF").appendingPathComponent(name + ".ttf")) else {
                throw BookExportError.font
            }
            return font
        }
        #endif
        self.book = book
        self.photoNames = photoNames
        self.includesRetainedPreviews = includesRetainedPreviews
        self.attachment = attachment
        self.maps = maps
        plans = Dictionary(book.maps.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        regular = try load("Pretendard-Regular")
        bold = try load("Pretendard-Bold")
    }

    /// The photos `render` asks for, in the order it asks for them (each printed day's blocks in capture
    /// order, else its photos), so they can be read ahead. Only a guide: a photo asked for out of
    /// this order is read when it is asked for.
    static func photoOrder(of book: BookSnapshot) -> [UUID] {
        book.chapters.flatMap { chapter -> [UUID] in
            guard let cells = chapter.revision.cells, let notebook = try? JournalNotebook(cells: cells) else { return chapter.photoIDs }
            let printed = Set(chapter.photoIDs)
            let times = Dictionary(chapter.revision.sources.photos.compactMap { photo in photo.time.map { (photo.id, $0) } },
                                   uniquingKeysWith: { first, _ in first })
            return notebook.cellsInCaptureOrder(times: times).flatMap { $0.photoIDs.filter(printed.contains) }
        }
    }

    func render(photo: (UUID) throws -> Photo) throws -> BookExportResult {
        #if canImport(CoreText)
        guard let pdf = CoreGraphicsBookCanvas(width: width, height: height, title: book.title, regular: regular, bold: bold) else { throw BookExportError.limit }
        #else
        let pdf = PortableBookCanvas(width: width, height: height, title: book.title, regular: regular, bold: bold)
        #endif
        let target: any BookCanvas = TracingBookCanvas.tracePath.map { TracingBookCanvas(pdf, path: $0) } ?? pdf
        canvas = target
        do {
            try newPage()
            // The cover is the trip's name and its dates, as on a photo book; what the export could not
            // print goes to the check list beside it, never onto the pages.
            top += 88
            try text(book.title, size: 30, strong: true)
            if let span = Self.dateSpan(book.chapters.map(\.day.displayDate)) { try text(span, size: 14) }
            top += 16
            if book.includesMap, let overview = plans[book.id] { top += 8; try mapFigure(overview, title: String(localized: "여행 전체 지도")) }
            for chapter in book.chapters {
                try Task.checkCancellation()
                chapterOriginalAssets.removeAll()
                chapterPreviewDigests.removeAll()
                chapterUnreadable.removeAll()
                runningTitle = Self.bookDate(chapter.day.displayDate)
                try newPage()
                // A title the app gave the day ("<trip> · 3일차 · <date>") prints as "3일차" under the date;
                // a day with no name of its own takes the date as its title.
                let date = Self.bookDate(chapter.day.displayDate)
                if let title = BookChapter.title(chapter.revision.title, tripTitle: chapter.revision.sources.tripTitle, day: chapter.day) {
                    try text(date, size: 11)
                    try text(title, size: 24, strong: true)
                } else {
                    try text(date, size: 24, strong: true)
                }
                top += 10
                // The day opens with where it went: its map, then its stays and places, then its story.
                try dayMap(chapter)
                if let cells=chapter.revision.cells {
                    let notebook=try JournalNotebook(cells:cells);try notebook.validate(in:chapter.revision.sources)
                    // A long day is thinned evenly across its blocks, as for a day without blocks.
                    let printed=Set(chapter.photoIDs)
                    // Blocks print as the itinerary shows them: each block of photos, the owner's too, where
                    // its first photo was taken, and each memo in front of the photo it was written before.
                    let times=Dictionary(chapter.revision.sources.photos.compactMap {photo in photo.time.map {(photo.id,$0)}},uniquingKeysWith:{first,_ in first})
                    for cell in notebook.cellsInCaptureOrder(times:times) {
                        try Task.checkCancellation()
                        let photos = cell.photoIDs.filter(printed.contains)
                        // A heading the app made for a photo group (its time or place) waits for the group's
                        // first photo or caption, so a group whose photos were all left out leaves no empty
                        // heading. A heading the owner wrote prints where it is. Either heading stays on the
                        // page of what follows it: the first row of its photos, or the first lines of its text.
                        // Records saved before the itinerary kept its origin marked the app's photo groups as
                        // written by hand; `isItineraryPhotos` still knows them by their time or "사진" title.
                        let appMade = cell.isItineraryPhotos ||
                            (cell.origin == .sourceDraft && cell.text.isEmpty && cell.liveMemoSource == nil)
                        // A block of the app's with no photo left to print (thinned out of a long day, or one that
                        // only links the day's sources) leaves nothing.
                        if appMade && photos.isEmpty { continue }
                        var heading = appMade ? Self.appHeading(cell.title) : (cell.title.isEmpty ? nil : cell.title)
                        // An owner's title over a memo keeps the memo's first block with it: a pasted image or a
                        // Markdown heading needs more room than three plain lines.
                        let follow = cell.text.isEmpty ? 36 : memoLead(cell.text)
                        func flush() throws {
                            if let title = heading { heading = nil; try self.heading(title, size: cell.kind == .heading ? 18 : 14, follow: follow) }
                        }
                        let waits = appMade && !photos.isEmpty
                        // An owner's title over photos alone also waits for its first photo, so it prints with their first row.
                        if !waits && !(!photos.isEmpty && cell.text.isEmpty && cell.liveMemoSource == nil) {try flush()}
                        if !cell.text.isEmpty {try memo(cell.text)}
                        var shown = !waits
                        for id in photos {
                            // A lone photo under the app's time heading already has its time above it.
                            let own = chapter.revision.sources.photos.first { $0.id == id }?.time
                                .map { clockTime($0, zone: chapter.day.displayTimeZoneID(at: $0)) }
                            let timed = !(photos.count == 1 && heading != nil && heading == own)
                            if try photograph(id,chapter:chapter,photo:photo,before:flush,showsTime:timed) {shown = true}
                        }
                        try flushRow()
                        if !waits {try flush()}
                        if shown {top += 12}
                    }
                } else {
                    if !chapter.revision.narrative.isEmpty {try text(chapter.revision.narrative,size:12,spacing:6)}
                    for id in chapter.photoIDs {try photograph(id,chapter:chapter,photo:photo)}
                    try flushRow()
                }
                try dayEnd(chapter)
            }
            target.endPage()
            let data = target.close()
            guard data.count <= Self.byteLimit else { throw BookExportError.limit }
            return BookExportResult(data: data, sha256: AIContentDigest.sha256(data), pageCount: page, issues: issues, assets: assets)
        } catch {
            target.endPage(); _ = target.close()
            throw error
        }
    }

    /// Prints one photo with its time and caption: in the photo book on its own page, in the journal
    /// queued into the day's grid, whose row prints once it is full or the photo group ends.
    /// `before` runs just before anything of it is printed.
    /// Returns false when nothing was printed: the photo was left out for an unreadable original,
    /// which the day's note counts, and it has no caption.
    @discardableResult
    private func photograph(_ id: UUID, chapter: BookChapter, photo: (UUID) throws -> Photo,
                            before: () throws -> Void = {}, showsTime: Bool = true) throws -> Bool {
        try Task.checkCancellation()
        if row.count >= Self.gridColumns { try flushRow() }
        do {
            let loaded = try autoreleasepool { try photo(id) }
            #if canImport(ImageIO)
            guard let source = CGImageSourceCreateWithData(loaded.data as CFData, nil),
                  let pixels = Self.pixelSize(source) else { throw BookExportError.image }
            #else
            guard let source = PhotoImageSource(data: loaded.data), let pixels = Self.pixelSize(source) else { throw BookExportError.image }
            #endif
            let grid = book.layout != .photobook
            let box = grid ? CGSize(width: gridCell, height: gridCell) : CGSize(width: width - 2 * margin, height: 490)
            let scale = min(box.width / pixels.upright.width, box.height / pixels.upright.height)
            let size = CGSize(width: pixels.upright.width * scale, height: pixels.upright.height * scale)
            #if canImport(ImageIO)
            let image = try Self.printImage(source, fitting: size)
            #else
            // The picture the original was read into a moment ago, still decoded: printed from it directly instead of
            // decoding the JPEG that was made from it, so the photo is compressed once more rather than twice.
            let image = try Self.printImage(source, fitting: size, decoded: BookDecodedPhotos.take(id))
            #endif
            // In the grid the group's heading waits for its row, so `flushRow` keeps the two on one page.
            holdsHeading = grid
            try before()
            holdsHeading = false
            let moment = chapter.revision.sources.photos.first { $0.id == id }
            let time = showsTime ? moment?.time.map { clockTime($0, zone: chapter.day.displayTimeZoneID(at: $0)) } ?? "" : ""
            let caption = chapter.captions[id].flatMap { $0.isEmpty ? nil : $0 }
            if grid {
                let marked = issues.count
                // A photo that may print unclearly, or printed from its preview, is listed for the owner
                // in the export's check list; the page shows the photo alone.
                quality(id, chapter: chapter, loaded: loaded, pixels: pixels, drawn: size, page: page)
                let notes: [(String, CGFloat)] = caption.map { [(Self.captionLine($0, time: time), 11.5)] } ?? []
                row.append(Queued(image: image, size: size, label: time, notes: notes,
                                  issues: Array(marked..<issues.count)))
                return true
            }
            try newPage()
            let rect = CGRect(x: (width - size.width) / 2, y: height - top - size.height, width: size.width, height: size.height)
            canvas.draw(image, in: rect)
            placements.append((page, rect))
            let imagePage = page
            top += size.height + 12
            if !time.isEmpty { try text(time, size: 10.5) }
            if let caption { try text(caption, size: 11.5, spacing: 6) }
            quality(id, chapter: chapter, loaded: loaded, pixels: pixels, page: imagePage)
            top += 16
            return true
        } catch is CancellationError { throw CancellationError() }
        catch BookExportError.unavailable where !includesRetainedPreviews {
            chapterUnreadable.append((id, issues.count, page))
            guard let caption = chapter.captions[id], !caption.isEmpty else { return false }
            try flushRow()
            try before()
            // The owner's caption stays where the photo was, under its time.
            let moment = chapter.revision.sources.photos.first { $0.id == id }
            let time = moment?.time.map { clockTime($0, zone: chapter.day.displayTimeZoneID(at: $0)) } ?? ""
            try text(Self.captionLine(caption, time: time), size: 11.5, spacing: 6)
            return true
        }
        catch {
            // The reason goes to the check list; the page keeps only the owner's caption, if any.
            let caption = chapter.captions[id].flatMap { $0.isEmpty ? nil : $0 }
            if let caption {
                try flushRow()
                try before()
                try text(caption, size: 11.5, spacing: 6)
            }
            issues.append(BookExportIssue(id: UUID(), photoID: id, filename: photoNames[id] ?? Self.unnamed,
                chapterDay: chapter.day.displayDate, chapterTitle: chapter.revision.title, pageNumber: page, kind: .omitted,
                message: String(localized: "이 사진을 넣지 못했습니다. \(String(describing: error.localizedDescription))"),
                recovery: String(localized: "원본이 있는 드라이브를 연결하고, 원본을 옮기거나 바꾸지 않았는지 확인한 뒤 다시 만들어 보세요.")))
            return caption != nil
        }
    }

    /// Records the photo's original (or its preview) and, when it may print unclearly or was printed from
    /// its preview, adds its check-list row on `page`. The page itself shows the photo alone.
    /// A grid photo, printed `drawn` in size, may print unclearly when its original has fewer pixels than
    /// 300 dpi of that size; a photo-book page keeps its fixed 1,400 px short-side rule.
    private func quality(_ id: UUID, chapter: BookChapter, loaded: Photo,
                         pixels: (width: Int, height: Int, upright: CGSize), drawn: CGSize? = nil, page: Int) {
        if let asset = loaded.originalAsset {
            chapterOriginalAssets[id] = asset
            assets.append(asset)
            let sharp = drawn.map { Double(max(asset.width, asset.height)) >= Double(max($0.width, $0.height)) * 300 / 72 }
                ?? (min(asset.width, asset.height) >= 1400)
            guard !sharp else { return }
            issues.append(BookExportIssue(id: UUID(), photoID: id, filename: photoNames[id] ?? Self.unnamed,
                chapterDay: chapter.day.displayDate, chapterTitle: chapter.revision.title, pageNumber: page, kind: .lowResolution,
                message: String(localized: "사진은 포함했습니다. 인쇄 시 선명도가 낮을 수 있습니다 (\(String(describing: asset.width))×\(String(describing: asset.height)))."),
                recovery: String(localized: "작은 크기로 출력하거나 더 높은 해상도의 원본을 보관함에서 확인하세요.")))
            return
        }
        chapterPreviewDigests[id] = AIContentDigest.sha256(loaded.data)
        issues.append(BookExportIssue(id: UUID(), photoID: id, filename: photoNames[id] ?? Self.unnamed,
            chapterDay: chapter.day.displayDate, chapterTitle: chapter.revision.title, pageNumber: page, kind: .retainedPreview,
            message: String(localized: "저해상도 미리보기를 사용했습니다 (\(String(describing: pixels.width))×\(String(describing: pixels.height))). 원본은 확인하지 못했습니다."),
            recovery: String(localized: "원본 드라이브를 연결하고 미리보기를 다시 만들면 원본을 사용할 수 있습니다.")))
    }

    /// Prints the queued journal photos as one row of the grid: each photo centred in its cell, its
    /// "사진 N" line under it, then the row's captions and notes across the text width. A row never
    /// splits across pages. A cell line that would not fit whole prints with the notes instead.
    private func flushRow() throws {
        guard !row.isEmpty else { return }
        let queued = row
        row.removeAll()
        let cell = gridCell
        let imageHeight = queued.map(\.size.height).max() ?? 0
        let labelStyle = BookTextStyle(size: 9, strong: false, spacing: 4)
        let labelHeight = queued.map { ceil(canvas.suggestedHeight($0.label, labelStyle, width: cell)) }.max() ?? 0
        let need = imageHeight + 6 + labelHeight
        let title = pendingHeading
        pendingHeading = nil
        let lead = title.map { headingHeight($0.text, size: $0.size) } ?? 0
        // The row's notes start on its page too, unless they are too long for any one page.
        let notes = queued.flatMap(\.notes).reduce(CGFloat(0)) { total, note in
            total + 10 + ceil(canvas.suggestedHeight(note.0, BookTextStyle(size: note.1, strong: false, spacing: note.1 > 11 ? 6 : 4),
                                                     width: width - 2 * margin))
        }
        let kept = lead + (lead + need + 12 + notes <= height - 60 - 56 ? need + 12 + notes : need)
        if top + kept > height - 60 { try newPage() }
        if let title { try text(title.text, size: title.size, strong: true) }
        var overflow: [(String, CGFloat)] = []
        for (index, item) in queued.enumerated() {
            let left = margin + CGFloat(index) * (cell + Self.gridGutter)
            let rect = CGRect(x: left + (cell - item.size.width) / 2, y: height - top - (imageHeight + item.size.height) / 2,
                              width: item.size.width, height: item.size.height)
            canvas.draw(item.image, in: rect)
            placements.append((page, rect))
            let area = CGRect(x: left, y: height - top - need - 2, width: cell, height: labelHeight + 2)
            let frame = canvas.frame(item.label, labelStyle, from: 0, in: area)
            if frame.visibleLength == item.label.utf16.count {
                frame.draw()
            } else {
                overflow.append((item.label, 10.5))
            }
            for slot in item.issues {
                let issue = issues[slot]
                issues[slot] = BookExportIssue(id: issue.id, photoID: issue.photoID, filename: issue.filename, chapterDay: issue.chapterDay,
                    chapterTitle: issue.chapterTitle, pageNumber: page, kind: issue.kind, message: issue.message, recovery: issue.recovery)
            }
        }
        top += need + 12
        for (line, size) in overflow + queued.flatMap(\.notes) { try text(line, size: size, spacing: size > 11 ? 6 : 4) }
    }

    #if canImport(ImageIO)
    /// A photo's stored pixel size, and its size once its EXIF orientation is applied.
    static func pixelSize(_ source: CGImageSource) -> (width: Int, height: Int, upright: CGSize)? {
        guard CGImageSourceGetCount(source) > 0,
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = (properties[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue,
              let height = (properties[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue, width > 0, height > 0 else { return nil }
        let orientation = (properties[kCGImagePropertyOrientation] as? NSNumber)?.intValue ?? 1
        let turned = (5...8).contains(orientation)
        return (width, height, turned ? CGSize(width: height, height: width) : CGSize(width: width, height: height))
    }

    /// The photo upright, with no more pixels than `size` needs at 300 dpi, as a JPEG-backed image so the
    /// PDF keeps it as a JPEG stream instead of the full-size original's raw pixels.
    static func printImage(_ source: CGImageSource, fitting size: CGSize) throws -> CGImage {
        let pixels = Int(ceil(max(size.width, size.height) * 300 / 72))
        guard let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true,
                  kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceShouldCacheImmediately: true,
                  kCGImageSourceThumbnailMaxPixelSize: max(pixels, 1)] as CFDictionary) else { throw BookExportError.image }
        let jpeg = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(jpeg, "public.jpeg" as CFString, 1, nil) else { return thumbnail }
        CGImageDestinationAddImage(destination, thumbnail, [kCGImageDestinationLossyCompressionQuality: 0.85] as CFDictionary)
        guard CGImageDestinationFinalize(destination), let provider = CGDataProvider(data: jpeg as CFData),
              let image = CGImage(jpegDataProviderSource: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
        else { return thumbnail }
        return image
    }
    #else
    /// A photo's stored pixel size, and its size once its EXIF orientation is applied.
    static func pixelSize(_ source: PhotoImageSource) -> (width: Int, height: Int, upright: CGSize)? {
        guard let properties = source.properties(),
              let width = (properties[ImageKey.pixelWidth] as? NSNumber)?.intValue,
              let height = (properties[ImageKey.pixelHeight] as? NSNumber)?.intValue, width > 0, height > 0 else { return nil }
        let orientation = (properties[ImageKey.orientation] as? NSNumber)?.intValue ?? 1
        let turned = (5...8).contains(orientation)
        return (width, height, turned ? CGSize(width: height, height: width) : CGSize(width: width, height: height))
    }

    /// The photo upright, with no more pixels than `size` needs at 300 dpi, as JPEG at quality 0.85.
    static func printImage(_ source: PhotoImageSource, fitting size: CGSize, decoded: RasterImage? = nil) throws -> BookImage {
        let pixels = Int(ceil(max(size.width, size.height) * 300 / 72))
        guard let thumbnail = decoded.flatMap({ PhotoImageSource.scaledDown($0, maxPixelSize: max(pixels, 1)) }) ?? source.thumbnail(maxPixelSize: max(pixels, 1)),
              let jpeg = PlatformImageEncoding.jpeg(thumbnail, quality: 0.85) else { throw BookExportError.image }
        return BookImage(width: thumbnail.width, height: thumbnail.height, jpeg: jpeg)
    }
    #endif

    /// The end of a day's photos: every photo whose original could not be read gets its row in the export's
    /// check list, in photo order, pointing at the page it would have printed on. The pages say nothing.
    private func dayEnd(_ chapter: BookChapter) throws {
        guard !chapterUnreadable.isEmpty else { return }
        for (id, slot, at) in chapterUnreadable.reversed() {
            issues.insert(BookExportIssue(id: UUID(), photoID: id, filename: photoNames[id] ?? Self.unnamed,
                chapterDay: chapter.day.displayDate, chapterTitle: chapter.revision.title, pageNumber: at, kind: .omitted,
                message: String(localized: "원본을 읽을 수 없어 사진을 뺐습니다."), recovery: Self.unreadableRecovery), at: slot)
        }
        chapterUnreadable.removeAll()
    }

    static let unreadableRecovery = String(localized: "원본 드라이브를 연결하거나 ‘원본이 없으면 저해상도 미리보기 사용’을 켜고 다시 만드세요.")
    static let unnamed = String(localized: "이름 없는 사진")

    /// A memo is Markdown. The page prints what the editor shows: headings, list markers and link
    /// names, never the syntax or an attachment's stored file name. Pasted images print at the
    /// text width; one whose file is gone leaves its name, so the page says what was there.
    private func memo(_ source: String) throws {
        var lines: [String] = []
        func flush() throws { if !lines.isEmpty { try text(lines.joined(separator: "\n"), size: 12, spacing: 6); lines = [] } }
        for block in JournalMarkdown.blocks(source) {
            switch block {
            case .heading(let level, _):
                try flush()
                try text(JournalMarkdown.plainText(block) ?? "", size: level == 1 ? 16 : level == 2 ? 14 : 13, strong: true)
            case .image(let id, let label):
                try flush()
                if let url = attachment(id), let image = attachmentImage(url) { try draw(image) }
                // An image whose file is gone leaves only the name the owner gave it.
                else if !label.isEmpty { try text(label, size: 10.5) }
            default:
                if let line = JournalMarkdown.plainText(block) { lines.append(line) }
            }
        }
        try flush()
    }

    /// The room `memo` needs on a page to start printing `source`: what `draw` asks for a pasted image,
    /// what `text` asks for its first heading or lines.
    private func memoLead(_ source: String) -> CGFloat {
        for block in JournalMarkdown.blocks(source) {
            switch block {
            case .heading(let level, _): return (level == 1 ? 16 : level == 2 ? 14 : 13) * 3
            case .image(let id, _): return attachment(id) == nil ? 36 : 235 + 20 + 5
            default: if JournalMarkdown.plainText(block) != nil { return 36 }
            }
        }
        return 36
    }

    private func attachmentImage(_ url: URL) -> BookImage? {
        #if canImport(ImageIO)
        guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary) else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(source, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceThumbnailMaxPixelSize: 2560] as CFDictionary)
        #else
        guard let image = PhotoImageSource(url: url)?.thumbnail(maxPixelSize: 2560),
              let jpeg = PlatformImageEncoding.jpeg(image, quality: 0.9) else { return nil }
        return BookImage(width: image.width, height: image.height, jpeg: jpeg)
        #endif
    }

    private func draw(_ image: BookImage) throws {
        let maxHeight: CGFloat = 235
        if top + maxHeight + 20 > height - 55 { try newPage() }
        let scale = min(1, min((width - 2 * margin) / CGFloat(image.width), maxHeight / CGFloat(image.height)))
        let size = CGSize(width: CGFloat(image.width) * scale, height: CGFloat(image.height) * scale)
        canvas.draw(image, in: CGRect(x: margin, y: height - top - size.height, width: size.width, height: size.height))
        top += size.height + 12
    }

    /// Prints a block's heading where it stays with what follows it. While a grid photo is being queued
    /// the heading waits for that photo's row instead, so `flushRow` places the two together.
    /// `follow` is the room the first thing under it needs to start on the same page.
    private func heading(_ title: String, size: CGFloat, follow: CGFloat = 36) throws {
        if holdsHeading { pendingHeading = (title, size); return }
        // What follows starts on this page only with room for its first block, as `text` and `draw` require.
        // The photo book's pages are left as they were: there a photo starts its own page after the heading.
        if book.layout != .photobook && top + headingHeight(title, size: size) + follow > height - 60 { try newPage() }
        try text(title, size: size, strong: true)
    }

    /// The height `text` takes for a heading, its gap after included.
    private func headingHeight(_ title: String, size: CGFloat) -> CGFloat {
        ceil(canvas.suggestedHeight(title, BookTextStyle(size: size, strong: true, spacing: 4), width: width - margin * 2)) + 10
    }

    private func newPage() throws {
        try Task.checkCancellation()
        guard page < Self.pageLimit, canvas.byteCount <= Self.byteLimit else { throw BookExportError.limit }
        if page > 0 { canvas.endPage() }
        page += 1
        canvas.beginPage()
        canvas.fill(CGRect(x: 0, y: 0, width: width, height: height), .gray(1, alpha: 1))
        top = 56
        // The cover carries no footer; every other page its day and its number.
        guard page > 1 else { return }
        _ = canvas.drawLine(runningTitle.isEmpty ? "\(page)" : "\(runningTitle)   \(page)",
                            BookTextStyle(size: 9, strong: false, spacing: 4), at: CGPoint(x: margin, y: 28))
    }

    private func text(_ value: String, size: CGFloat, strong: Bool = false, spacing: CGFloat = 4) throws {
        guard !value.isEmpty else { return }
        guard value.unicodeScalars.allSatisfy({ !CharacterSet.controlCharacters.contains($0) || "\n\r\t".unicodeScalars.contains($0) }) else {
            throw BookExportError.invalid(String(localized: "기록에 출력할 수 없는 제어 문자가 있습니다. 기록 편집에서 확인하세요."))
        }
        let style = BookTextStyle(size: size, strong: strong, spacing: spacing)
        let length = value.utf16.count
        var offset = 0
        while offset < length {
            try Task.checkCancellation()
            let available = height - 60 - top
            if available < size * 3 { try newPage(); continue }
            let frame = canvas.frame(value, style, from: offset, in: CGRect(x: margin, y: 60, width: width - margin * 2, height: available))
            guard frame.visibleLength > 0 else { throw BookExportError.limit }
            frame.draw()
            top += ceil(frame.usedHeight) + 10
            offset += frame.visibleLength
            if offset < length { try newPage() }
        }
    }

    /// The day's map, then the stays and places the record kept, in plain lines. The map's line styles
    /// and its one legend say what was recorded and what was inferred, so the text repeats none of it, and
    /// no route is named by its data source.
    private func dayMap(_ chapter: BookChapter) throws {
        let revision = chapter.revision
        let plan = book.includesMap ? plans[chapter.id] : nil
        var lines: [String] = []
        for visit in revision.sources.visits where revision.visitIDs.contains(visit.id) {
            let start = clockTime(visit.start, zone: chapter.day.displayTimeZoneID(at: visit.start))
            let end = clockTime(visit.end, zone: chapter.day.displayTimeZoneID(at: visit.end))
            lines.append("\(visit.title) · \(start)–\(end)")
        }
        // Only the places the owner said they visited or experienced; research and plans are not the trip.
        for source in revision.sources.knowledge where revision.knowledgeIDs.contains(source.id)
            && (source.classification == .visited || source.classification == .experienced) {
            lines.append([source.title, source.place].filter { !$0.isEmpty }.joined(separator: " · "))
        }
        // A place the owner pinned photos to by hand, by the name they gave it.
        for id in revision.photoIDs {
            if let name = revision.sources.photos.first(where: { $0.id == id })?.manualAnchor?.placeName,
               !name.isEmpty, !lines.contains(name) { lines.append(name) }
        }
        // Data a route was drawn from whose licence asks to be named, with its licence.
        var credits: [String] = []
        for route in revision.sources.routes ?? [] where (revision.routeIDs ?? []).contains(route.id) {
            guard let licence = route.licenseURL, !licence.isEmpty else { continue }
            // The owner's own drawing is credited as such, in the reader's language; the rest as the data names itself.
            let mine = "사용자 직접 입력", attribution = route.attribution.hasPrefix(mine)
                ? String(localized: "사용자 직접 입력") + route.attribution.dropFirst(mine.count) : route.attribution
            let credit = String(localized: "경로 자료: \(String(describing: attribution)) (\(String(describing: licence)))")
            if !credits.contains(credit) { credits.append(credit) }
        }
        guard plan != nil || !lines.isEmpty || !credits.isEmpty else { return }
        if let plan { try mapFigure(plan, title: nil) }
        for line in lines { try text(line, size: 10.5) }
        if !credits.isEmpty { try text(credits.joined(separator: "\n"), size: 9) }
        top += 14
    }

    /// A heading of the app's for a photo group, as a reader sees it: the place or time it names, without
    /// the app's working marks (" · 추정", " · 검토 단서"), and none for a placeholder name.
    static func appHeading(_ title: String) -> String? {
        var heading = title
        for mark in [" · 추정", " · 검토 단서", " · Timeline 단서"] where heading.hasSuffix(mark) { heading = String(heading.dropLast(mark.count)) }
        let placeholders: Set<String> = ["", "사진", "새 사진 묶음", "시각 미확인", "장소 미확인", "가까운 촬영 지점", "직접 연결한 장소",
            "새로 추가된 사진", "연결한 여행 자료", "검토한 머문 곳", "검토한 이동 구간", "Timeline 이동 시간대의 사진", "명소", "여행 자료",
            // The ferry window's name, saved in the language the app had then (a duplicate in Korean is ignored).
            "페리 후보 구간의 사진", FerryPhotoWindow.title]
        return placeholders.contains(heading) ? nil : heading
    }

    /// "2026-05-04" as "2026.05.04".
    static func bookDate(_ day: String) -> String { day.replacingOccurrences(of: "-", with: ".") }

    /// The book's first and last day: "2026.05.04 – 2026.05.11", one date for a one-day book.
    static func dateSpan(_ days: [String]) -> String? {
        let sorted = days.sorted()
        guard let first = sorted.first, let last = sorted.last else { return nil }
        return first == last ? bookDate(first) : "\(bookDate(first)) – \(bookDate(last))"
    }

    /// A caption under a row of photos, led by its photo's time so it reads against the row.
    static func captionLine(_ caption: String, time: String) -> String { time.isEmpty ? caption : "\(time)  \(caption)" }

    /// The room a map takes with its title, legend and credits, so none of them is cut off from it.
    private var mapFigureSpace: CGFloat { (width - 2 * margin) / CGFloat(BookMapFrame.aspect) + 150 }

    /// A map of the day (or of the whole trip): the map picture when there is one, with the day's
    /// lines in the app map's three styles and day colour and the photo positions drawn over it, then
    /// the legend and the map's credits. Without a picture the same lines are drawn as a schematic
    /// and the caption says so.
    private func mapFigure(_ plan: BookMapPlan, title: String?) throws {
        if top + mapFigureSpace > height - 60 { try newPage() }
        if let title { try text(title, size: 13, strong: true) }
        let figureHeight = (width - 2 * margin) / CGFloat(BookMapFrame.aspect)
        let rect = CGRect(x: margin, y: height - top - figureHeight, width: width - 2 * margin, height: figureHeight)
        let background = maps[plan.id].flatMap { item -> (BookImage, BookMapFrame)? in
            #if canImport(ImageIO)
            guard let source = CGImageSourceCreateWithData(item.image as CFData, nil),
                  let image = CGImageSourceCreateImageAtIndex(source, 0, nil), item.frame.width > 0, item.frame.height > 0 else { return nil }
            return (image, item.frame)
            #else
            guard item.frame.width > 0, item.frame.height > 0, let source = PhotoImageSource(data: item.image),
                  let size = Self.pixelSize(source) else { return nil }
            if source.typeIdentifier == ImageTypeID.jpeg { return (BookImage(width: size.width, height: size.height, jpeg: item.image), item.frame) }
            guard let image = source.image(), let jpeg = PlatformImageEncoding.jpeg(image, quality: 0.9) else { return nil }
            return (BookImage(width: image.width, height: image.height, jpeg: jpeg), item.frame)
            #endif
        }
        let frame = background?.1 ?? plan.frame
        func point(_ coordinate: GeoCoordinate) -> CGPoint {
            let position = frame.position(coordinate)
            return CGPoint(x: rect.minX + CGFloat(position.x) * rect.width, y: rect.maxY - CGFloat(position.y) * rect.height)
        }
        canvas.saveState()
        canvas.clip(to: rect)
        if let background {
            canvas.draw(background.0, in: rect)
        } else {
            canvas.fill(rect, .gray(0.97, alpha: 1))
        }
        canvas.setLineCap(round: true); canvas.setLineJoin(round: true)
        // A thin light edge keeps a line readable over the map's own roads and water.
        for halo in [true, false] {
            for line in plan.lines where line.points.count > 1 && !(halo && background == nil) {
                try Task.checkCancellation()
                canvas.stroke(line.points.map(point), ink: halo ? .gray(1, alpha: 0.75) : BookMapPlan.ink(line.stroke, day: line.day),
                              width: line.stroke.width + (halo ? 1.4 : 0), dash: line.stroke.dash)
            }
        }
        // Every rim first, so a crowd of photos in one place stays a crowd of coloured dots.
        for dot in plan.dots { let center = point(dot.coordinate); canvas.fillEllipse(in: CGRect(x: center.x - 3, y: center.y - 3, width: 6, height: 6), .gray(1, alpha: 0.9)) }
        for dot in plan.dots {
            let center = point(dot.coordinate)
            canvas.fillEllipse(in: CGRect(x: center.x - 2.1, y: center.y - 2.1, width: 4.2, height: 4.2), BookMapPlan.ink(.confirmed, day: dot.day))
        }
        canvas.restoreState()
        canvas.stroke(rect, ink: .gray(0.75, alpha: 1), width: 0.5)
        top += figureHeight + 14
        // The one legend: the three line styles and the photo dot.
        var x = margin
        let baseline = height - top
        for item in BookMapPlan.legend {
            canvas.setLineCap(round: true)
            canvas.stroke([CGPoint(x: x, y: baseline + 3), CGPoint(x: x + 26, y: baseline + 3)], ink: BookMapPlan.ink(item.stroke, day: nil),
                          width: item.stroke.width, dash: item.stroke.dash)
            x += 31 + label(item.title, at: CGPoint(x: x + 31, y: baseline)) + 16
        }
        canvas.fillEllipse(in: CGRect(x: x, y: baseline + 0.9, width: 4.2, height: 4.2), .gray(0.4, alpha: 1))
        _ = label(String(localized: "사진"), at: CGPoint(x: x + 9, y: baseline))
        top += 8
        let credits = plan.credits(background: background == nil ? nil : maps[plan.id]?.credit)
        try text([background == nil ? BookMapPlan.fallbackNote : "", credits].filter { !$0.isEmpty }.joined(separator: "\n"), size: 9)
    }

    /// One short line of small text at a point; returns its width.
    private func label(_ value: String, at origin: CGPoint) -> CGFloat {
        canvas.drawLine(value, BookTextStyle(size: 9, strong: false, spacing: 4), at: origin)
    }

    /// The time of day where it was taken: the chapter already names the date.
    private func clockTime(_ date: Date, zone: String) -> String {
        let formatter = ZoneFormatter()
        formatter.locale = AppLanguage.locale; formatter.timeZone = TimeZone(identifier: zone)
        formatter.dateFormat = "HH:mm"
        return formatter.string(from: date)
    }
}
