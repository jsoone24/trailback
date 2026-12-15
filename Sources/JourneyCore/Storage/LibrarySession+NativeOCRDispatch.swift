import Foundation

extension LibrarySession {
    /// Real framework configuration/resources are always observed here; no injectable recognition output or HTTP transport.
    public func executeNativeOCR(jobID: UUID) async throws -> NativeOCRResult {
        guard let job = try readNativeOCRSnapshot().jobs.first(where: { $0.id == jobID }) else { throw NativeOCRError.invalidInput }
        let configuration = try NativeOCRRecognizer.currentConfiguration()
        let input = try claimNativeOCR(jobID: jobID, configuration: configuration, resources: AIHostResources.current())
        let reading: NativeOCRReading
        do {
            reading = try await NativeOCRRecognizer.recognize(input.imageJPEG, configuration: configuration)
        } catch is CancellationError {
            markAIDispatchUncertain(reservationID: job.reservationID)
            throw CancellationError()
        } catch {
            reading = try NativeOCRReading(imageSHA256: input.scope.imageSHA256, configuration: configuration, observations: [], omittedCount: 0,
                failure: "이 Mac에서 문자 인식 결과를 얻지 못했습니다. 사진을 직접 확인하거나 새 요청으로 다시 대조하세요.")
        }
        do { try Task.checkCancellation(); return try recordNativeOCR(jobID: jobID, reading: reading) }
        catch { markAIDispatchUncertain(reservationID: job.reservationID); throw error }
    }
}
