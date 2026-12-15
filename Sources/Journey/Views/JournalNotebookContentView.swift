import SwiftUI
import AppKit
import ImageIO
import JourneyCore

/// One saved block as it reads: its title, memo and photos.
struct JournalNotebookCellView: View {
    let cell: JournalCell
    let revision: JournalRevision
    let zone: String
    let store: ArchiveStore
    var isHistorical = false
    var mapTripID: UUID? = nil
    /// In a trip day's itinerary the block's photos are shown by the itinerary itself, where they were taken.
    var showsPhotos = true
    /// In a trip day's itinerary: selects the photo there, making its day the selected one first.
    var selectPhoto: ((UUID) -> Void)? = nil
    /// Where a click on the block goes on writing it, its words are not selected on a click.
    var selectable = true
    /// A link in the memo was opened.
    var openedLink: (() -> Void)? = nil
    /// Names the app gave a block itself, shown in the reader's language; saved and compared as written.
    private static let appTitles: Set<String> = ["사진", "연결한 여행 자료", "시각 미확인"]
    private var shownTitle: String {
        if Self.appTitles.contains(cell.title) { return String(localized: String.LocalizationValue(cell.title)) }
        // A landmark the owner has not confirmed reads as a guess (`RecallLandmarkVisit.inferredSuffix`).
        let guess = " · 추정"
        return cell.title.hasSuffix(guess) ? String(cell.title.dropLast(guess.count)) + " · " + String(localized: "추정") : cell.title
    }
    var body: some View {
        VStack(alignment:.leading,spacing:12) {
            if !cell.title.isEmpty {Text(shownTitle).font(cell.kind == .heading ? ArchiveFont.title2:ArchiveFont.title3).modifier(JournalTextSelection(on:selectable))}
            if !cell.text.isEmpty {JournalMarkdownView(text:cell.text,store:store,selectable:selectable,openedLink:openedLink)}
            // Off-route photos the owner hid stay out of every list of the itinerary, this block's too.
            let hidden=store.hiddenOffRoutePhotoIDs
            let shownIDs=hidden.isEmpty ? cell.photoIDs:cell.photoIDs.filter {!hidden.contains($0)}
            if showsPhotos, !shownIDs.isEmpty {
                let moments=Dictionary(revision.sources.photos.map {($0.id,$0)},uniquingKeysWith:{first,_ in first})
                RecallPhotoGallery(photos:shownIDs.compactMap {moments[$0]},store:store,zone:zone,isHistorical:isHistorical,preferredPhotoID:cell.coverPhotoID,
                    timeZoneTransitions: revision.sources.travelScope?.transitions ?? []) {moment in
                    if let selectPhoto {selectPhoto(moment.id)}
                    else {store.selectedPhotoID=moment.id;store.selectedObservationID=nil;store.selectedTripCandidateID=nil}
                }
            }
        }
    }
}

/// Text that can be selected, unless a click on it means something else.
private struct JournalTextSelection: ViewModifier {
    let on: Bool
    func body(content: Content) -> some View {
        if on { content.textSelection(.enabled) } else { content.textSelection(.disabled) }
    }
}

/// A memo's Markdown as it reads on the page: headings, lists, quotes, links and pasted images.
/// The same view shows a block in the editor when it is not being typed in.
struct JournalMarkdownView: View {
    let text: String
    let store: ArchiveStore
    var selectable = true
    var openedLink: (() -> Void)? = nil
    var body: some View {
        VStack(alignment:.leading,spacing:8) {
            ForEach(Array(JournalMarkdown.blocks(text).enumerated()),id:\.offset) {_,block in
                switch block {
                case .paragraph(let line): Text(JournalMarkdown.inline(line)).font(ArchiveFont.body).lineSpacing(5)
                case .heading(let level,let line):
                    Text(JournalMarkdown.inline(line)).font(level == 1 ? ArchiveFont.title2 : level == 2 ? ArchiveFont.title3 : ArchiveFont.headline)
                        .padding(.top,level <= 2 ? 4:0).accessibilityAddTraits(.isHeader)
                case .listItem(let marker,let depth,let line):
                    HStack(alignment:.firstTextBaseline,spacing:6) {
                        Text(marker).monospacedDigit().foregroundStyle(ArchiveTheme.supportingText)
                        Text(JournalMarkdown.inline(line))
                    }.font(ArchiveFont.body).padding(.leading,CGFloat(min(depth,6))*18)
                case .quote(let line):
                    Text(JournalMarkdown.inline(line)).font(ArchiveFont.body).foregroundStyle(ArchiveTheme.supportingText).padding(.leading,12)
                        .overlay(alignment:.leading) {Capsule().fill(Color.secondary.opacity(0.35)).frame(width:3)}
                case .code(let source):
                    Text(source).font(.system(.callout,design:.monospaced)).padding(8).frame(maxWidth:.infinity,alignment:.leading)
                        .background(Color.secondary.opacity(0.08),in:.rect(cornerRadius:5))
                case .rule: Divider()
                case .image(let id,let label): JournalAttachmentImage(id:id,label:label,store:store)
                }
            }
        }
        .modifier(JournalTextSelection(on:selectable))
        // A link to a pasted file opens the library's copy; web links open as usual.
        .environment(\.openURL,OpenURLAction {url in
            openedLink?()
            guard let id=JournalAttachment.id(from:url) else {return .systemAction}
            if let file=store.session?.journalAttachmentURL(for:id) {NSWorkspace.shared.open(file)} else {NSSound.beep()}
            return .handled
        })
    }
}

/// A pasted image at the memo's width, never wider than its own pixels. Clicking opens the file.
struct JournalAttachmentImage: View {
    let id: String
    let label: String
    let store: ArchiveStore
    @State private var image: CGImage?
    @State private var failed = false
    private struct Loaded: @unchecked Sendable {let image: CGImage}
    var body: some View {
        Group {
            if let image {
                Image(decorative:image,scale:2).resizable().scaledToFit().frame(maxWidth:CGFloat(image.width)/2,alignment:.leading)
                    .clipShape(.rect(cornerRadius:5)).onTapGesture(perform:open)
                    .accessibilityLabel(label.isEmpty ? String(localized: "첨부 사진"):label).accessibilityAddTraits(.isButton).help("\(label.isEmpty ? String(localized: "첨부 사진"):label) · 클릭하면 크게 엽니다")
            } else if failed {
                Button(label.isEmpty ? String(localized: "첨부 파일"):label,systemImage:"paperclip",action:open).buttonStyle(.link).font(ArchiveFont.callout)
            } else {
                ProgressView().controlSize(.small)
            }
        }
        .frame(maxWidth:.infinity,alignment:.leading)
        .task(id:id) {
            guard let file=store.session?.journalAttachmentURL(for:id) else {failed=true;return}
            // Decoding a large photo or screenshot stays off the main thread.
            let loaded=await Task.detached(priority:.userInitiated) { () -> Loaded? in
                guard let source=CGImageSourceCreateWithURL(file as CFURL,nil),
                      let image=CGImageSourceCreateThumbnailAtIndex(source,0,[kCGImageSourceCreateThumbnailFromImageAlways:true,
                        kCGImageSourceCreateThumbnailWithTransform:true,kCGImageSourceThumbnailMaxPixelSize:2400] as CFDictionary) else {return nil}
                return Loaded(image:image)
            }.value
            image=loaded?.image;failed=loaded==nil
        }
    }
    private func open() {
        if let file=store.session?.journalAttachmentURL(for:id) {NSWorkspace.shared.open(file)} else {NSSound.beep()}
    }
}
