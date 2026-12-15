import SwiftUI

/// ⌘F: on a trip's screen it finds a place on its map; on the photo screens it searches the photos.
struct PhotoSearchCommands: Commands {
    @FocusedValue(\.photoSearchAction) private var search
    @FocusedValue(\.mapSearchAction) private var mapSearch

    var body: some Commands {
        CommandGroup(after: .textEditing) {
            Button(mapSearch != nil ? String(localized: "지도에서 장소 찾기") : String(localized: "사진 검색")) { (mapSearch ?? search)?() }
                .keyboardShortcut("f")
                .disabled(mapSearch == nil && search == nil)
        }
    }
}
