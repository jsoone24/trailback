import SwiftUI
import AppKit
import UniformTypeIdentifiers
import JourneyCore

/// One of the owner's pieces of writing while the day is written: a memo, or the title and text of a
/// photo block of the owner's, whose photos the itinerary shows right under it. It reads like the saved
/// page: its outline and tools show only under the pointer or while it is typed in.
struct JournalNotebookCellEditor: View {
    let cell: JournalCell
    let index: Int
    let count: Int
    let store: ArchiveStore
    /// A photo block of the owner's: it stands where its photos were taken, so it is neither dragged nor
    /// moved up or down, and taking it apart gives its photos back to the app's groups.
    var isRun = false
    /// The next block can be merged into this one.
    var canMerge = false
    /// The typed title or text was rejected and is kept here until it is put right.
    let invalid: Bool
    /// Just added, or clicked on the saved page: the text takes the cursor at once.
    let autofocus: Bool
    let didAutofocus: () -> Void
    let update: (JournalCell) -> Void
    /// The field typed in lost the cursor: what is typed next is a new undo step.
    let endTyping: () -> Void
    /// The cursor left the piece altogether, not just for its other field.
    var left: () -> Void = {}
    let move: (Int) -> Void
    let remove: () -> Void
    let merge: () -> Void
    let receive: ([String]) -> Bool
    /// What letting go of the drag under way here would do.
    let dropText: () -> String
    @State private var title: String
    @State private var text: String
    @State private var targeted = false
    @State private var hovered = false
    /// The Markdown source shows while it is typed in; otherwise the text reads as formatted.
    @State private var showsSource = false
    @State private var focusRequest = 0
    @FocusState private var titleFocused: Bool
    init(cell: JournalCell, index: Int, count: Int, store: ArchiveStore, isRun: Bool = false, canMerge: Bool = false, invalid: Bool, autofocus: Bool,
         didAutofocus: @escaping () -> Void, update: @escaping (JournalCell) -> Void,
         endTyping: @escaping () -> Void, left: @escaping () -> Void = {}, move: @escaping (Int) -> Void, remove: @escaping () -> Void,
         merge: @escaping () -> Void, receive: @escaping ([String]) -> Bool, dropText: @escaping () -> String) {
        self.cell = cell; self.index = index; self.count = count; self.store = store; self.isRun = isRun; self.canMerge = canMerge
        self.invalid = invalid; self.autofocus = autofocus; self.didAutofocus = didAutofocus; self.update = update; self.endTyping = endTyping
        self.left = left
        self.move = move; self.remove = remove; self.merge = merge; self.receive = receive; self.dropText = dropText
        _title = State(initialValue: cell.title); _text = State(initialValue: cell.text)
    }
    private var name: String { cell.acceptsPhotos ? String(localized: "사진 묶음") : String(localized: "글") }
    private var active: Bool { hovered || titleFocused || showsSource }
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            TextField(cell.kind == .heading ? String(localized: "장소 이름") : String(localized: "제목"), text: $title)
                .textFieldStyle(.plain)
                .font(cell.kind == .heading ? ArchiveFont.title2 : ArchiveFont.headline)
                .focused($titleFocused)
                .padding(.trailing, 56)
                .accessibilityLabel("\(name) 제목 · \(index + 1)")
            memo
        }
        .padding(14)
        .background(targeted ? Color.accentColor.opacity(0.08) : .clear, in: .rect(cornerRadius: 7))
        .overlay { RoundedRectangle(cornerRadius: 7).stroke(outline, lineWidth: targeted ? 2 : 1) }
        .overlay(alignment: .topTrailing) { tools.opacity(active ? 1 : 0).padding(8) }
        .overlay(alignment: .top) {
            // Before the drop: what letting go here would do.
            if targeted {
                Text(dropText()).font(ArchiveFont.caption).monospacedDigit()
                    .padding(.horizontal, 8).padding(.vertical, 3).background(.thinMaterial, in: .capsule).padding(6).allowsHitTesting(false)
            }
        }
        .onHover { hovered = $0 }
        .dropDestination(for: JournalDragPayload.self) { items, _ in receive(items.map(\.text)) }
            isTargeted: { targeted = $0; JournalDragDiagnostics.target("block", entered: $0) }
        .onChange(of: title) { if title != cell.title { var changed = cell; changed.title = title; update(changed) } }
        .onChange(of: text) { if text != cell.text { var changed = cell; changed.text = text; update(changed) } }
        .onChange(of: cell.title) { if title != cell.title { title = cell.title } }
        .onChange(of: cell.text) { if text != cell.text { text = cell.text } }
        .onChange(of: titleFocused) { endTyping(); checkLeft() }
        .onChange(of: showsSource) { endTyping(); checkLeft() }
        .task(id: autofocus) { if autofocus { beginWriting(); didAutofocus() } }
    }
    /// Going from the title to the text passes through neither holding the cursor: only a moment later
    /// does it tell whether the cursor went elsewhere.
    private func checkLeft() {
        guard !titleFocused, !showsSource else { return }
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(150))
            if !titleFocused, !showsSource { left() }
        }
    }
    private var outline: Color {
        if targeted { return .accentColor }
        if invalid { return .red }
        return active ? Color.secondary.opacity(0.25) : .clear
    }
    /// The handle and the menu stay in the key loop while they are not drawn.
    private var tools: some View {
        HStack(spacing: 2) {
            if !isRun {
                Image(systemName: "line.3.horizontal").padding(5).contentShape(.rect)
                    .onDrag { JournalDragDiagnostics.provider("journey-cell:\(cell.id)", kind: "block") }
                    .accessibilityLabel("\(title.isEmpty ? name : title) 이동 손잡이").help("끌어서 순서 바꾸기")
            }
            Menu("\(name) 작업", systemImage: "ellipsis") {
                Button("글 편집", action: beginWriting)
                if !isRun {
                    Divider()
                    Button("위로 이동") { move(index - 1) }.disabled(index == 0)
                    Button("아래로 이동") { move(index + 1) }.disabled(index == count - 1)
                }
                if cell.acceptsPhotos {
                    Button("다음 사진 묶음과 합치기", action: merge).disabled(!canMerge)
                }
                Divider()
                if isRun {
                    Button("묶음 풀기", action: remove).help("사진은 앱이 묶은 자리로 돌아가고, 쓴 글은 그 앞에 남습니다")
                } else {
                    Button("지우기", role: .destructive, action: remove)
                }
            }
            .labelStyle(.iconOnly).menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
            .accessibilityLabel("\(title.isEmpty ? name : title) 작업")
        }
        .foregroundStyle(ArchiveTheme.supportingText)
    }

    @ViewBuilder private var memo: some View {
        if showsSource || text.isEmpty {
            JournalMemoEditor(text: $text, focusRequest: focusRequest, label: String(localized: "\(String(describing: name)) 글 · \(String(describing: index + 1))"), placeholder: String(localized: "글 쓰기"),
                focusChanged: { showsSource = $0; if $0 { store.inPlaceEdits.clear() } }, attach: attach)
                .overlay { RoundedRectangle(cornerRadius: 5).stroke(Color.secondary.opacity(showsSource ? 0.45 : 0)) }
                .help("마크다운 · 사진·PDF·문서 붙여넣기")
        } else {
            // The text as it reads; a click on it goes on writing, and Esc ends that.
            JournalMarkdownView(text: text, store: store, selectable: false).frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(.rect)
                .onTapGesture(perform: beginWriting)
                .accessibilityAction(named: Text("글 편집"), beginWriting)
                // Files dragged from Finder onto formatted text are added at its end.
                .onDrop(of: [.fileURL], isTargeted: nil) { providers in
                    Task { let files = await JournalMemoPaste.fileURLs(providers); if !files.isEmpty { attach(files.map { .file($0) }, nil) } }
                    return true
                }
        }
    }
    private func beginWriting() { showsSource = true; focusRequest += 1 }

    /// Copies pasted items into the library off the main thread, then writes their Markdown at the
    /// cursor (or at the end once the editor has closed) and saves the text.
    private func attach(_ items: [JournalMemoPaste.Item],_ editor: JournalMemoTextView?) {
        guard let session=store.session else {store.journalError=String(localized: "보관함을 연 뒤 다시 붙여넣으세요.");return}
        Task {
            let stored=await Task.detached(priority:.userInitiated) {JournalMemoPaste.store(items,in:session)}.value
            if !stored.markdown.isEmpty {
                let snippet=stored.markdown.joined(separator:"\n")
                if let editor,editor.window != nil {editor.insertAttachmentMarkdown(snippet)}
                else {text=text.isEmpty ? snippet:text+(text.hasSuffix("\n") ? "":"\n")+snippet}
                if text != cell.text {var changed=cell;changed.text=text;update(changed)}
            }
            // After the save above, which clears earlier messages.
            if let error=stored.errors.first {store.journalError=error}
        }
    }
}

/// What a paste or drop into a memo carries, and how it is kept in the library.
enum JournalMemoPaste {
    enum Item: Sendable {case file(URL), data(Data,ext:String,name:String)}

    /// Files first (copied in Finder), then image or PDF data (a screenshot, a picture copied in a
    /// browser). Data that comes with rich text is that text's rendering, so the text is pasted instead.
    @MainActor static func items(on pasteboard: NSPasteboard) -> [Item]? {
        if let files=pasteboard.readObjects(forClasses:[NSURL.self],options:[.urlReadingFileURLsOnly:true]) as? [URL],!files.isEmpty {
            return files.map {.file($0)}
        }
        let types=pasteboard.types ?? []
        guard !types.contains(.rtf),!types.contains(.rtfd) else {return nil}
        let kinds: [(NSPasteboard.PasteboardType,String,String)]=[(.png,"png",String(localized: "붙여넣은 이미지")),(.tiff,"tiff",String(localized: "붙여넣은 이미지")),
            (.init(UTType.jpeg.identifier),"jpg",String(localized: "붙여넣은 이미지")),(.init(UTType.heic.identifier),"heic",String(localized: "붙여넣은 이미지")),(.pdf,"pdf",String(localized: "붙여넣은 PDF"))]
        for (type,ext,name) in kinds where types.contains(type) {
            if let data=pasteboard.data(forType:type) {return [.data(data,ext:ext,name:name)]}
        }
        return nil
    }

    static func store(_ items: [Item],in session: LibrarySession) -> (markdown: [String],errors: [String]) {
        var markdown: [String]=[],errors: [String]=[]
        for item in items {
            do {
                switch item {
                case .file(let url):
                    markdown.append(JournalAttachment.markdown(id:try session.storeJournalAttachment(copying:url),name:url.lastPathComponent))
                case .data(let data,let ext,let name):
                    // A copied screenshot arrives as TIFF; PNG keeps it lossless at a fraction of the size.
                    if ext == "tiff",let png=NSBitmapImageRep(data:data)?.representation(using:.png,properties:[:]) {
                        markdown.append(JournalAttachment.markdown(id:try session.storeJournalAttachment(png,fileExtension:"png"),name:name))
                    } else {
                        markdown.append(JournalAttachment.markdown(id:try session.storeJournalAttachment(data,fileExtension:ext),name:name))
                    }
                }
            } catch {errors.append(error.localizedDescription)}
        }
        return (markdown,errors)
    }

    @MainActor static func fileURLs(_ providers: [NSItemProvider]) async -> [URL] {
        var urls: [URL]=[]
        for provider in providers where provider.canLoadObject(ofClass:URL.self) {
            let url: URL?=await withCheckedContinuation {done in _=provider.loadObject(ofClass:URL.self) {url,_ in done.resume(returning:url)}}
            if let url,url.isFileURL {urls.append(url)}
        }
        return urls
    }
}

/// The memo's Markdown source. An `NSTextView` rather than a `TextField`, so ⌘V and drops of
/// files, images and PDFs can be caught and stored before plain text would take them.
private struct JournalMemoEditor: NSViewRepresentable {
    @Binding var text: String
    let focusRequest: Int
    let label: String
    let placeholder: String
    let focusChanged: (Bool) -> Void
    let attach: ([JournalMemoPaste.Item],JournalMemoTextView?) -> Void

    final class Coordinator: NSObject,NSTextViewDelegate {
        var parent: JournalMemoEditor
        var handledFocusRequest = 0
        init(_ parent: JournalMemoEditor) {self.parent=parent}
        func textDidChange(_ notification: Notification) {
            guard let view=notification.object as? NSTextView,parent.text != view.string else {return}
            parent.text=view.string
        }
    }
    func makeCoordinator() -> Coordinator {Coordinator(self)}

    func makeNSView(context: Context) -> JournalMemoTextView {
        let view=JournalMemoTextView()
        // No typing undo of its own: every change already reaches the draft, whose undo the editor's
        // 실행 취소 and ⌘Z use. This view is replaced on focus-out, so its entries would outlive it.
        view.isRichText=false;view.importsGraphics=false;view.allowsUndo=false;view.drawsBackground=false
        view.isAutomaticQuoteSubstitutionEnabled=false;view.isAutomaticDashSubstitutionEnabled=false
        view.font=NSFont(name:"Pretendard-Regular",size:13) ?? .systemFont(ofSize:13)
        view.textContainerInset=NSSize(width:2,height:5)
        view.isVerticallyResizable=false;view.isHorizontallyResizable=false
        view.textContainer?.widthTracksTextView=true
        view.string=text;view.delegate=context.coordinator
        return view
    }

    func updateNSView(_ view: JournalMemoTextView, context: Context) {
        context.coordinator.parent=self
        if view.string != text {view.string=text}
        view.placeholder=placeholder;view.setAccessibilityLabel(label)
        view.focusChanged=focusChanged
        view.attach={[weak view] items in attach(items,view)}
        if context.coordinator.handledFocusRequest != focusRequest {
            context.coordinator.handledFocusRequest=focusRequest
            view.wantsCursor=true
            DispatchQueue.main.async {[weak view] in view?.takeCursorIfWanted()}
        }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView view: JournalMemoTextView, context: Context) -> CGSize? {
        guard let container=view.textContainer,let layout=view.layoutManager else {return nil}
        let width=max(80,proposal.width ?? 360)
        container.containerSize=NSSize(width:width-2*view.textContainerInset.width,height:.greatestFiniteMagnitude)
        layout.ensureLayout(for:container)
        let lines=max(layout.usedRect(for:container).height,(view.font.map {layout.defaultLineHeight(for:$0)} ?? 16)*2)
        return CGSize(width:width,height:ceil(lines+2*view.textContainerInset.height))
    }
}

final class JournalMemoTextView: NSTextView {
    var placeholder = ""
    var focusChanged: ((Bool) -> Void)?
    var attach: (([JournalMemoPaste.Item]) -> Void)?
    /// Asked to take the cursor; a view just made may not be in its window yet, so it takes it once there.
    var wantsCursor = false

    func takeCursorIfWanted() {
        guard wantsCursor, let window else { return }
        wantsCursor = false
        window.makeFirstResponder(self); setSelectedRange(NSRange(location: (string as NSString).length, length: 0))
    }
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        DispatchQueue.main.async { [weak self] in self?.takeCursorIfWanted() }
    }

    override func becomeFirstResponder() -> Bool {
        let accepted=super.becomeFirstResponder()
        if accepted {focusChanged?(true)}
        return accepted
    }
    override func resignFirstResponder() -> Bool {
        let resigned=super.resignFirstResponder()
        if resigned {focusChanged?(false)}
        return resigned
    }
    /// Esc ends writing: the text reads as formatted again. An input method's composition takes Esc first.
    override func cancelOperation(_ sender: Any?) {
        if hasMarkedText() { super.cancelOperation(sender) } else { window?.makeFirstResponder(nil) }
    }
    /// Tab moves between fields as it did in the text field; the memo is not a code editor.
    override func insertTab(_ sender: Any?) {window?.selectNextKeyView(sender)}
    override func insertBacktab(_ sender: Any?) {window?.selectPreviousKeyView(sender)}

    override func paste(_ sender: Any?) {
        if let items=JournalMemoPaste.items(on:.general),let attach {attach(items);return}
        pasteAsPlainText(sender)
    }
    /// A plain-text view would otherwise disable Paste for a clipboard holding only an image.
    override var readablePasteboardTypes: [NSPasteboard.PasteboardType] { super.readablePasteboardTypes + acceptableDragTypes }
    /// Only files and images are taken here. A photo or block dragged in the notebook is plain text
    /// and must reach the block behind this view, which moves it.
    override var acceptableDragTypes: [NSPasteboard.PasteboardType] {
        [.fileURL,.png,.tiff,.pdf,.init(UTType.jpeg.identifier),.init(UTType.heic.identifier)]
    }
    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        guard let items=JournalMemoPaste.items(on:sender.draggingPasteboard),let attach else {return false}
        setSelectedRange(NSRange(location:characterIndexForInsertion(at:convert(sender.draggingLocation,from:nil)),length:0))
        attach(items);return true
    }

    /// Each pasted file gets a line of its own so an image is drawn as its own block.
    func insertAttachmentMarkdown(_ snippet: String) {
        let range=selectedRange(),source=string as NSString
        let before=range.location>0 ? source.character(at:range.location-1):10
        let after=NSMaxRange(range)<source.length ? source.character(at:NSMaxRange(range)):10
        insertText((before==10 ? "":"\n")+snippet+(after==10 ? "":"\n"),replacementRange:range)
    }

    override func didChangeText() {super.didChangeText();needsDisplay=true}
    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard string.isEmpty,!placeholder.isEmpty else {return}
        let attributes: [NSAttributedString.Key: Any]=[.font:font ?? .systemFont(ofSize:13),.foregroundColor:NSColor.placeholderTextColor]
        NSAttributedString(string:placeholder,attributes:attributes)
            .draw(at:NSPoint(x:textContainerInset.width+(textContainer?.lineFragmentPadding ?? 0),y:textContainerInset.height))
    }
}
