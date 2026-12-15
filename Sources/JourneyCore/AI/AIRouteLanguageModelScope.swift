import Foundation

/// The model chooses mode changes at existing intermediate points. The last
/// endpoint is supplied by the app, so it cannot be omitted or replaced.
struct AIRouteLanguageModelScope {
    let context: AIRouteLanguageContext

    private var interior: ArraySlice<AIRouteLanguageContext.Point> { context.points.dropFirst().dropLast() }

    func schema() -> [String: Any] {
        let modes: [String: Any] = ["type": "string", "enum": TravelMode.allCases.map(\.rawValue)]
        var endpoints: [String: Any] = ["type": "string"]
        if !interior.isEmpty { endpoints["enum"] = interior.map { $0.id.uuidString } }
        let change: [String: Any] = ["type": "object", "additionalProperties": false,
            "required": ["endObservationID", "mode"], "properties": ["endObservationID": endpoints, "mode": modes]]
        return ["type": "object", "additionalProperties": false,
            "required": ["transfers", "finalMode", "unresolvedConditions"], "properties": [
                "transfers": ["type": "array", "maxItems": min(15, interior.count), "items": change],
                "finalMode": modes,
                "unresolvedConditions": ["type": "array", "maxItems": 4,
                    "items": ["type": "string", "minLength": 1, "maxLength": 300]]]]
    }

    private struct ModelResponse: Decodable {
        let transfers: [RecallRouteStageBoundary]
        let finalMode: TravelMode
        let unresolvedConditions: [String]
    }

    func decode(_ data: Data) throws -> AIRouteLanguageSuggestion {
        guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              Set(object.keys) == ["transfers", "finalMode", "unresolvedConditions"],
              let changes = object["transfers"] as? [[String: Any]],
              changes.allSatisfy({ Set($0.keys) == ["endObservationID", "mode"] }),
              let last = context.points.last else { throw AIJournalError.invalidResponse }
        let result = try JSONDecoder().decode(ModelResponse.self, from: data)
        guard result.transfers.count <= min(15, interior.count), result.unresolvedConditions.count <= 4 else {
            throw AIJournalError.invalidResponse
        }
        let indexes = Dictionary(uniqueKeysWithValues: interior.map { ($0.id, $0.index) })
        var previous = 0
        for stage in result.transfers {
            guard let index = indexes[stage.endObservationID], index > previous else { throw AIJournalError.invalidResponse }
            previous = index
        }
        let conditions = result.unresolvedConditions.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        guard conditions.allSatisfy({ !$0.isEmpty && $0.count <= 300 && context.instruction.contains($0) }),
              Set(conditions).count == conditions.count else { throw AIJournalError.invalidResponse }
        let stages = result.transfers + [.init(endObservationID: last.id, mode: result.finalMode)]
        return .init(stages: stages, explanation: "입력한 이동 설명에서 수단과 전환 기준을 제안했습니다. 지도의 경로는 아직 바뀌지 않았습니다.",
            questions: conditions.map { "‘\($0)’에 해당하는 경유·제외 조건을 지도에서 직접 확인해주세요." },
            limitations: ["수단과 전환만 제안합니다. 경유지와 제외 구역은 지도에서 지정한 뒤 실제 교통망으로 계산하세요."])
    }
}
