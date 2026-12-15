import Foundation

public struct PhotoCaptureDisplay: Equatable, Sendable {
    /// `inferred`: a time the app estimated (a received photo), shown as an estimate, never as the owner's.
    public enum Basis: Sendable { case embedded, clockCorrected, humanReported, inferred, unknown }
    public let dayKey:String?
    public let localTimestamp:String?
    public let basis:Basis
    public let instant:Date?
    public let recordedOffset:String?
    /// The clock correction is one a rule of the app wrote (a time zone it read for a photo that has
    /// none), not one the owner made: the time reads as the photo's own, with nothing to point out.
    public let correctedByApp:Bool
    /// That rule found no evidence and read the photo in the trip's time zone: the zone is a guess.
    public let zoneGuessed:Bool
    init(dayKey:String?,localTimestamp:String?,basis:Basis,instant:Date? = nil,recordedOffset:String? = nil,correctedByApp:Bool = false,zoneGuessed:Bool = false) {
        self.dayKey = dayKey; self.localTimestamp = localTimestamp; self.basis = basis
        self.instant = instant; self.recordedOffset = recordedOffset; self.correctedByApp = correctedByApp; self.zoneGuessed = zoneGuessed
    }
    public var sortKey:String { (dayKey ?? "9999-99-99") + "T" + (localTimestamp.map { String($0.dropFirst(11)) } ?? "99:99:99") }
}

/// Rebuilt once per library snapshot; browsing and semantic scope use the same corrected dates.
public struct PhotoCaptureDisplayIndex: Sendable {
    private let values:[UUID:PhotoCaptureDisplay]
    /// What each photo's value was worked out from: its metadata and its latest clock revision.
    private let inputs:[UUID:Input]
    private struct Input: Equatable, Sendable { let metadata:PhotoMetadata; let revision:ClockRevision? }
    public init(photos:[PhotoRecord],clockRevisions:[ClockRevision]) { self.init(photos:photos,clockRevisions:clockRevisions,reusing:nil) }
    /// The same index, taking from `previous` the value of each photo whose metadata and latest clock
    /// revision are unchanged: a new snapshot of a large library works out only the photos that changed.
    public init(photos:[PhotoRecord],clockRevisions:[ClockRevision],reusing previous:PhotoCaptureDisplayIndex?) {
        var latest:[UUID:ClockRevision] = [:]
        for revision in clockRevisions { latest[revision.photoID] = revision }
        var result:[UUID:PhotoCaptureDisplay] = [:], inputs:[UUID:Input] = [:]
        result.reserveCapacity(photos.count); inputs.reserveCapacity(photos.count)
        // Each photo's value stands alone: worked out in runs of photos, all runs at once, kept in photo order.
        let run = max(256, photos.count / (RoutingTuning.workers * 4) + 1)
        let found = ParallelWork.mapInOrder(Array(stride(from:0,to:photos.count,by:run))) { first -> [(UUID,Input,PhotoCaptureDisplay)] in
            photos[first..<min(first + run,photos.count)].map { photo in
                let input = Input(metadata:photo.metadata,revision:latest[photo.id])
                if let previous, previous.inputs[photo.id] == input, let value = previous.values[photo.id] { return (photo.id,input,value) }
                return (photo.id,input,Self.display(photo,latest:input.revision))
            }
        }
        for (id,input,value) in found.joined() { inputs[id] = input; result[id] = value }
        values = result
        self.inputs = inputs
    }
    private static func display(_ photo:PhotoRecord,latest revision:ClockRevision?) -> PhotoCaptureDisplay {
        guard let parameters = revision?.parameters else {
            let key = photo.metadata.dayKey
            return PhotoCaptureDisplay(dayKey:key,localTimestamp:key == nil ? nil : photo.metadata.capturedAt.map { String($0.prefix(19)) },basis:key == nil ? .unknown : .embedded,recordedOffset:photo.metadata.timezoneOffset)
        }
        guard let resolution = try? CameraClock.resolve(photo.metadata,parameters:parameters), let time = resolution.corrected,
              time.timeIntervalSince1970.isFinite, (-62135596800..<253402300800).contains(time.timeIntervalSince1970),
              let zone = parameters.timeZoneID.flatMap(TimeZone.init(identifier:)) ?? CameraClock.offsetZone(photo.metadata.timezoneOffset) ?? (parameters.reportedCaptureTime == nil && parameters.estimatedCaptureTime == nil ? nil : .gmt) else {
            return PhotoCaptureDisplay(dayKey:nil,localTimestamp:nil,basis:.unknown)
        }
        var calendar = Calendar(identifier:.gregorian); calendar.timeZone = zone
        let c = calendar.dateComponents([.era,.year,.month,.day,.hour,.minute,.second],from:time)
        guard c.era == 1, let year = c.year, (1...9999).contains(year), let month = c.month, let day = c.day,
              let hour = c.hour, let minute = c.minute, let second = c.second else {
            return PhotoCaptureDisplay(dayKey:nil,localTimestamp:nil,basis:.unknown)
        }
        let key = String(format:"%04d-%02d-%02d",year,month,day)
        let stamp = String(format:"%04d:%02d:%02d %02d:%02d:%02d",year,month,day,hour,minute,second)
        return PhotoCaptureDisplay(dayKey:key,localTimestamp:stamp,basis:parameters.estimatedCaptureTime != nil ? .inferred : (parameters.reportedCaptureTime == nil ? .clockCorrected : .humanReported),instant:time,
            correctedByApp:LibrarySession.isRuleOwnedClock(revision),zoneGuessed:revision.map(LibrarySession.readsTripZone) == true)
    }
    public func value(for photoID:UUID) -> PhotoCaptureDisplay? { values[photoID] }
    public func hasDifferentTimeOrBasis(_ first:UUID,_ second:UUID) -> Bool {
        guard let a = values[first], let b = values[second] else { return values[first] != values[second] }
        if a.dayKey != b.dayKey || a.localTimestamp != b.localTimestamp || a.basis != b.basis { return true }
        if a.instant != nil || b.instant != nil { return a.instant != b.instant }
        // A missing original offset is incomplete evidence, not a contradiction of its companion.
        if let first = CameraClock.offsetZone(a.recordedOffset), let second = CameraClock.offsetZone(b.recordedOffset) {
            return first.secondsFromGMT() != second.secondsFromGMT()
        }
        return false
    }
}
