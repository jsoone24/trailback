import Foundation

extension LibrarySession {
    func prepareRecallTransitStage(workspace: TripWorkspace, stage: RecallRouteStage,
        points: [TrackObservation], trialInputs: RecallRailTrialTransitInputs?) throws -> (options: [RecallTransitStageOption], digests: [String: String], notes: [String], missingShape: Bool) {
        guard [.rail, .ferry].contains(stage.mode), let first = points.first, let last = points.last,
              let analysis = workspace.analysis else { return ([], [:], [], false) }
        let state = try trialInputs?.snapshot(load: transitRouteSnapshot) ?? transitRouteSnapshot()
        guard state.datasets.count <= 32 else { throw LibraryError.temporal(String(localized: "시간표 자료32개 이하에서 이동 단계와 대조하세요.")) }
        var options: [RecallTransitStageOption] = [], digests: [String: String] = [:], notes: [String] = []
        var searched = 0, sawMissingShape = false
        for source in state.datasets.sorted(by: { $0.importedAt > $1.importedAt }) {
            try Task.checkCancellation()
            do {
                let feed = try trialInputs?.feed(for: source.id) { try transitFeed(datasetID: source.id) }
                    ?? transitFeed(datasetID: source.id)
                guard feed.routes.values.contains(where: { transitMode($0.mode, matches: stage.mode) }) else { continue }
                var boarding = Set<String>(), alighting = Set<String>()
                for trip in feed.trips.values {
                    try Task.checkCancellation()
                    guard !feed.excludedScheduleTrips.contains(trip.id), let route = feed.routes[trip.routeID],
                          transitMode(route.mode, matches: stage.mode) else { continue }
                    for call in feed.calls[trip.id] ?? [] {
                        if call.pickup == 0, call.departure != nil { boarding.insert(call.stopID) }
                        if call.dropOff == 0, call.arrival != nil { alighting.insert(call.stopID) }
                    }
                }
                func nearby(_ point: TrackObservation, eligible: Set<String>) -> [GTFSStop] {
                    feed.stops.values.filter { stop in
                        eligible.contains(stop.id) && (stop.coordinate.map { GeoMath.distance($0, point.coordinate) + (point.accuracyMeters ?? 0) <= 750 } ?? false)
                    }.sorted { a, b in
                        let lhs = a.coordinate.map { GeoMath.distance($0, point.coordinate) } ?? .infinity
                        let rhs = b.coordinate.map { GeoMath.distance($0, point.coordinate) } ?? .infinity
                        return lhs == rhs ? a.id < b.id : lhs < rhs
                    }.prefix(4).map { $0 }
                }
                let starts = nearby(first, eligible: boarding), ends = nearby(last, eligible: alighting)
                guard !starts.isEmpty, !ends.isEmpty else { continue }
                searched += 1
                if searched > 4 { notes.append(String(localized: "가까운 정류장·역이 있는 최신4개 시간표 자료로 대조 범위를 제한했습니다.")); break }
                digests[source.id.uuidString] = source.contentDigest
                var calendar = Calendar(identifier: .gregorian); calendar.timeZone = TimeZone(identifier: feed.timeZoneID) ?? .gmt
                let formatter = ZoneFormatter(); formatter.locale = Locale(identifier: "en_US_POSIX"); formatter.timeZone = calendar.timeZone; formatter.dateFormat = "yyyyMMdd"
                let days = [-1, 0, 1].compactMap { calendar.date(byAdding: .day, value: $0, to: first.timestamp) }.map { formatter.string(from: $0) }
                var missingShape = false, incompatibleDuration = false
                for from in starts { for to in ends where from.id != to.id { for day in days {
                    let proposal = try computeTransitRoute(workspace: workspace, analysis: analysis, dataset: source, feed: feed,
                        from: from.id, to: to.id, serviceDay: day, includedObservationIDs: points.map(\.id),
                        maximumStopDistance: 750, timeTolerance: 600, existing: [], persist: false)
                    for option in proposal.options where option.fitsEndpointConstraints && option.legs.allSatisfy({ transitMode($0.mode, matches: stage.mode) }) {
                        guard let departure = option.legs.first?.departure, let arrival = option.legs.last?.arrival else { continue }
                        let recordedDuration = last.timestamp.timeIntervalSince(first.timestamp)
                        let scheduledDuration = arrival.timeIntervalSince(departure)
                        // Independent endpoint windows tolerate offsets or schedule
                        // differences, but may also admit a long ride for a photo burst.
                        // Give short stages 15 s of slack, scale for longer ones, and
                        // cap the slack separately from the absolute time window.
                        let durationSlack = min(300, max(15, recordedDuration * 0.5))
                        guard recordedDuration > 0, scheduledDuration > 0, scheduledDuration <= recordedDuration + durationSlack else {
                            incompatibleDuration = true; continue
                        }
                        guard option.legs.allSatisfy({ ($0.geometry?.count ?? 0) >= 2 }) else { missingShape = true; continue }
                        guard try TransitShapeObservationMatch.fits(points: points, option: option, radius: 750, tolerance: 600) else { continue }
                        options.append(.init(label: "\(source.title) · \(from.name) → \(to.name)", proposal: proposal, option: option,
                            latestReviewID: state.review(for: proposal.id)?.id))
                    }
                } } }
                if missingShape {
                    sawMissingShape = true
                    notes.append(String(localized: "\(String(describing: source.title)): 시각·정류장은 맞는 후보가 있지만 항로·선로 형상이 없습니다. 시간표만으로 선을 만들지 않습니다."))
                }
                if incompatibleDuration {
                    notes.append(String(localized: "\(String(describing: source.title)): 위치 기록 구간에 비해 예정 소요시간이 너무 긴 편은 제외했습니다. 짧은 촬영 기록만으로 역 사이 전체 경로를 판단할 수 없습니다."))
                }
            } catch is CancellationError { throw CancellationError() }
            catch { notes.append(String(localized: "\(String(describing: source.title)): 시간표·원문 연결을 확인하지 못했습니다. ") + error.localizedDescription) }
        }
        if searched > 0 { notes.append(String(localized: "기관 시간대의 전후1일과 각 끝점750m 안의 해당 수단 정류장·역 최대4곳을 대조했습니다. 모든 편을 열거하거나 당시 운행·탑승을 확정한 결과가 아닙니다.")) }
        let ordered = options.sorted { a, b in
            let first = a.option.startTimeErrorSeconds + a.option.endTimeErrorSeconds, second = b.option.startTimeErrorSeconds + b.option.endTimeErrorSeconds
            return first == second ? a.label < b.label : first < second
        }
        return (Array(ordered.prefix(8)), digests, notes, sawMissingShape)
    }

    func transitMode(_ mode: TransitMode, matches stage: TravelMode) -> Bool {
        stage == .ferry ? mode == .ferry : stage == .rail && [.rail, .metro, .tram, .monorail].contains(mode)
    }
    func recallTransitStageReviewSignature(_ stages: [RecallRouteStagePreviewItem], previous: String) throws -> String {
        let references = stages.flatMap(\.transitOptions).map { "\($0.proposal.requestSignature):\($0.latestReviewID?.uuidString ?? "unreviewed")" }.sorted()
        return references.isEmpty ? previous : FileDigest.sha256(Data((previous + references.joined(separator: "|")).utf8))
    }
}
