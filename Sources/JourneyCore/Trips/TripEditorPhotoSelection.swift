import Foundation

/// The trip editor's photos: the trip as saved, what its dates add and take away, and the owner's own
/// taps in the grid, which win over the dates.
public struct TripEditorPhotoSelection: Equatable, Sendable {
    public let saved: Set<UUID>
    public private(set) var delta: TripPhotoPeriodDelta?
    /// False after 선택 되돌리기, until the dates change again.
    public private(set) var followsPeriod = true
    /// The photos the owner tapped in, and out, which win over the dates.
    public private(set) var included: Set<UUID> = []
    public private(set) var excluded: Set<UUID> = []
    /// Kept up to date by every change, since every tile of the grid asks.
    public private(set) var photoIDs: Set<UUID>

    public init(saved: Set<UUID>) {
        self.saved = saved; photoIDs = saved
    }
    /// A selection carried by a screen that keeps it between calls: the owner's taps and whether it follows the dates.
    public init(saved: Set<UUID>, included: Set<UUID>, excluded: Set<UUID>, followsPeriod: Bool) {
        self.saved = saved; photoIDs = saved
        self.included = included; self.excluded = excluded; self.followsPeriod = followsPeriod
        update()
    }

    public var isChanged: Bool { photoIDs != saved }
    /// Whether the grid shows the photo: the period's photos, the trip's own and those the owner picked.
    public func shows(_ id: UUID) -> Bool { saved.contains(id) || included.contains(id) || delta?.inPeriodIDs.contains(id) == true }

    /// The dates were set or changed: the selection follows them again.
    public mutating func periodChanged(_ delta: TripPhotoPeriodDelta?) {
        self.delta = delta; followsPeriod = true; update()
    }
    /// The dates' photos as they stand, read again with the dates unchanged: the selection keeps whether it follows them.
    public mutating func read(_ delta: TripPhotoPeriodDelta?) {
        self.delta = delta; update()
    }
    public mutating func toggle(_ id: UUID) {
        if photoIDs.contains(id) { included.remove(id); excluded.insert(id) } else { excluded.remove(id); included.insert(id) }
        update()
    }
    /// 선택 해제: none of the photos shown.
    public mutating func clear(_ shown: Set<UUID>) {
        included = []; excluded.formUnion(shown.union(photoIDs)); update()
    }
    /// 선택 되돌리기: the trip's photos as saved.
    public mutating func revert() {
        followsPeriod = false; included = []; excluded = []; update()
    }

    /// "기간 안 1,200장 · 새로 들어올 사진 12장 · 빠질 사진 3장"; nil while there are no dates to count.
    public var summary: String? {
        guard let delta else { return nil }
        var parts = [String(localized: "기간 안 \(String(describing: delta.inPeriodIDs.count.formatted()))장")]
        let joining = photoIDs.subtracting(saved).count, leaving = saved.subtracting(photoIDs).count
        if joining > 0 { parts.append(String(localized: "새로 들어올 사진 \(String(describing: joining.formatted()))장")) }
        if leaving > 0 { parts.append(String(localized: "빠질 사진 \(String(describing: leaving.formatted()))장")) }
        return parts.joined(separator: " · ")
    }

    private mutating func update() {
        let base = followsPeriod ? delta?.applied(to: saved) ?? saved : saved
        photoIDs = base.union(included).subtracting(excluded)
    }
}
