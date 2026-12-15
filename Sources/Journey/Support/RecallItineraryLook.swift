import SwiftUI
import JourneyCore

/// How an itinerary block reads at a glance: a box means the traveller stayed, a line means they moved.
/// A 장소 block keeps its quiet grey card; a 경로 block has no card, only a rail down its leading edge drawn
/// in the move's own line style (`RecallHopLook`), so how sure the move is shows the way the map shows it.
enum RecallItineraryLook {
    enum Decoration: Equatable {
        /// The place's quiet card.
        case fill
        /// A rail down the block's leading edge, in the move's line style.
        case rail(RecallHopLook)
    }

    /// What a block of `kind` is drawn with. A move whose line is not known is drawn unconfirmed, never as
    /// a recorded one.
    static func decoration(_ kind: RecallItineraryBlocks.Kind, look: RecallHopLook?) -> Decoration {
        switch kind {
        case .place: .fill
        case .move: .rail(look ?? .unknown)
        }
    }

    /// The line of several legs shown as one (a ride): the least certain of theirs, so the line never reads
    /// surer than a part of it. Nil for no legs.
    static func weakest(_ looks: [RecallHopLook]) -> RecallHopLook? {
        func rank(_ look: RecallHopLook) -> Int {
            switch look {
            case .unknown: 0
            case .inferred: 1
            case .observed: 2
            }
        }
        return looks.min { rank($0) < rank($1) }
    }

    /// The rail's stroke: the map's line for the move, at the rail's own width.
    static func railStroke(_ look: RecallHopLook) -> StrokeStyle {
        var style = look.stroke
        style.lineWidth = railWidth
        return style
    }
    static let railWidth: CGFloat = 2

    /// The name a photo group's own line gives it, or nil for the time alone. `area` is the name of the
    /// area the photos were taken in, read only when it is used. A group taken during a move was taken on
    /// the way, so it names no area around it: a move's context says its own title, else the time alone.
    static func galleryName(_ kind: RecallPhotoEpisode.Kind, inMove: Bool, placeHeadingAbove: Bool = false,
                            groupTitle: String? = nil, placeName: String? = nil, area: () -> String?) -> String? {
        switch kind {
        // The place's name stands right above, as the heading of its groups.
        case _ where placeHeadingAbove: nil
        // A move's context names its mode, not where the photos are: the area they were taken in, else the time alone.
        case .context: groupTitle ?? (inMove ? nil : area().map(around))
        case .humanPlace: placeName
        // The area the photos were taken in, not a claim about a venue visited.
        case .nearbyPhotos: inMove ? nil : area().map(around)
        case .unlocated: nil
        }
    }
    private static func around(_ area: String) -> String { String(localized: "\(String(describing: area)) 주변") }
}
