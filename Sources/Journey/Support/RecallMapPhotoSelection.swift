import JourneyCore

enum RecallMapPhotoSelection: Identifiable {
    enum ID: Hashable {
        case nearby(String)
        case place(RecallMapPlacePin.ID)
    }

    case nearby(RecallPhotoCluster)
    case place(RecallMapPlacePin)

    var members: [TripPhotoMoment] { switch self { case .nearby(let g): g.photos; case .place(let p): p.visits.flatMap { $0.photoGroup.photos } } }

    var id: ID {
        switch self {
        case .nearby(let group): .nearby(group.id)
        case .place(let pin): .place(pin.id)
        }
    }

    func isInScope(_ includes: (TripPhotoMoment) -> Bool) -> Bool {
        switch self {
        case .nearby(let group): group.photos.allSatisfy(includes)
        case .place(let pin): pin.visits.allSatisfy { $0.photoGroup.photos.allSatisfy(includes) }
        }
    }
}
