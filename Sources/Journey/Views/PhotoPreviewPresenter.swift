import SwiftUI
import AppKit
import JourneyCore

/// SwiftUI owns selection; this bridge owns only transient window presentation.
struct PhotoPreviewPresenter: NSViewRepresentable {
    @Binding var photo: PhotoRecord?
    let store: ArchiveStore
    func makeCoordinator() -> Coordinator {Coordinator()}
    func makeNSView(context: Context) -> PhotoPreviewAnchorView {
        let view=PhotoPreviewAnchorView()
        view.attached = { [weak coordinator=context.coordinator,weak view] in
            if let view {coordinator?.schedule(in:view)}
        }
        return view
    }
    func updateNSView(_ view: PhotoPreviewAnchorView,context: Context) {
        context.coordinator.selection=$photo;context.coordinator.store=store
        context.coordinator.schedule(in:view)
    }
    static func dismantleNSView(_ view: PhotoPreviewAnchorView,coordinator: Coordinator) {
        view.attached=nil;coordinator.pending?.cancel();coordinator.dismiss(updateSelection:false)
    }
    @MainActor final class Coordinator: NSObject,NSWindowDelegate {
        var selection: Binding<PhotoRecord?> = .constant(nil)
        var store: ArchiveStore?
        var pending: Task<Void,Never>?
        private var panel: TransientPhotoPreviewPanel?
        private var shownPhotoID: UUID?
        private var outsideClickMonitor: Any?
        func schedule(in anchor: NSView) {
            pending?.cancel()
            pending=Task { @MainActor [weak self,weak anchor] in
                await Task.yield()
                guard !Task.isCancelled,let self,let anchor else {return}
                synchronize(in:anchor)
            }
        }
        private func synchronize(in anchor: NSView) {
            guard let photo=selection.wrappedValue,let store else {dismiss(updateSelection:false);return}
            guard let parent=anchor.window else {return}
            if panel != nil,shownPhotoID==photo.id {return}
            dismiss(updateSelection:false)
            let screen=parent.screen?.visibleFrame ?? NSScreen.main?.visibleFrame ?? NSRect(x:0,y:0,width:1200,height:900)
            let visibleParent = parent.frame.intersection(screen)
            let previewArea = visibleParent.isEmpty ? screen : visibleParent
            // Leave part of the archive visible for dismissing the preview with a click.
            let size = NSSize(width: max(480, min(960, previewArea.width - 96)),
                              height: max(360, min(720, previewArea.height - 80)))
            let preview=TransientPhotoPreviewPanel(contentRect:NSRect(origin:.zero,size:size),styleMask:[.titled,.closable,.resizable,.fullSizeContentView],backing:.buffered,defer:false)
            preview.title=photo.filename;preview.titleVisibility = .hidden;preview.titlebarAppearsTransparent=true
            preview.isReleasedWhenClosed=false;preview.hidesOnDeactivate=false;preview.isFloatingPanel=false
            preview.minSize=NSSize(width:480,height:360)
            preview.dismissPreview = { [weak self] in self?.dismiss(updateSelection:true) }
            let content=PhotoLargePreview(photo:photo,store:store,onClose:{ [weak self] in self?.dismiss(updateSelection:true) }).font(ArchiveFont.body)
            preview.contentView=NSHostingView(rootView:content)
            let frame=preview.frame
            preview.setFrameOrigin(NSPoint(x:min(max(previewArea.midX-frame.width/2,screen.minX),screen.maxX-frame.width),
                y:min(max(previewArea.midY-frame.height/2,screen.minY),screen.maxY-frame.height)))
            preview.delegate=self;panel=preview;shownPhotoID=photo.id
            parent.addChildWindow(preview,ordered:.above)
            preview.makeKeyAndOrderFront(nil)
            guard panel === preview else { return }
            outsideClickMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]) { [weak self, weak preview] event in
                // AppKit delivers local monitor callbacks on the main thread.
                // Pass the click through so the underlying control still works.
                MainActor.assumeIsolated {
                    if let preview, event.window !== preview { self?.dismiss(updateSelection: true) }
                }
                return event
            }
        }
        func dismiss(updateSelection: Bool) {
            pending?.cancel();pending=nil
            stopOutsideClickMonitor()
            let previous=panel;panel=nil;shownPhotoID=nil
            previous?.delegate=nil
            if let previous {previous.parent?.removeChildWindow(previous);previous.orderOut(nil);previous.close()}
            if updateSelection,selection.wrappedValue != nil {selection.wrappedValue=nil}
        }
        func windowDidResignKey(_ notification: Notification) {dismiss(updateSelection:true)}
        func windowWillClose(_ notification: Notification) {
            pending?.cancel();pending=nil
            stopOutsideClickMonitor()
            if let window = notification.object as? NSWindow { window.parent?.removeChildWindow(window) }
            panel?.delegate=nil;panel=nil;shownPhotoID=nil
            if selection.wrappedValue != nil {selection.wrappedValue=nil}
        }
        private func stopOutsideClickMonitor() {
            if let outsideClickMonitor { NSEvent.removeMonitor(outsideClickMonitor) }
            outsideClickMonitor = nil
        }
    }
}

extension View {
    func photoPreview(_ photo: Binding<PhotoRecord?>,store: ArchiveStore) -> some View {
        background {PhotoPreviewPresenter(photo:photo,store:store).frame(width:0,height:0).accessibilityHidden(true)}
    }
}
