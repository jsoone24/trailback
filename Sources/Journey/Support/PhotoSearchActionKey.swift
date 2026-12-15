import SwiftUI

private struct PhotoSearchActionKey: FocusedValueKey {
    typealias Value = @MainActor () -> Void
}

private struct MapSearchActionKey: FocusedValueKey {
    typealias Value = @MainActor () -> Void
}

extension FocusedValues {
    var photoSearchAction: (@MainActor () -> Void)? {
        get { self[PhotoSearchActionKey.self] }
        set { self[PhotoSearchActionKey.self] = newValue }
    }
    /// Puts the cursor in the trip map's place search, while a trip's map is on screen.
    var mapSearchAction: (@MainActor () -> Void)? {
        get { self[MapSearchActionKey.self] }
        set { self[MapSearchActionKey.self] = newValue }
    }
}
