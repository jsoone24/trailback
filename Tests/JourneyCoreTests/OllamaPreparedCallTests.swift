import Foundation
import Testing
@testable import JourneyCore

#if !os(Windows)
struct OllamaPreparedCallTests {
    func prepared(endpoint: URL) async throws -> AIPreparedPhotoRequest {
        try await OllamaPhotoAnalysis.prepareScene(input: OllamaPhotoAnalysisTests().input(), report: OllamaPhotoAnalysisTests().report(), endpoint: endpoint)
    }
    @Test func noRequestBeforeExplicitStartAndExactBodyArrivesOnce() async throws {
        let reply = Data("{\"authored\":true}".utf8)
        let server = try LoopbackHTTPFixture(reply: LoopbackHTTPFixture.response(reply)); defer { server.stop() }
        let url = try await server.start(), payload = try await prepared(endpoint: url)
        let call = try OllamaPreparedCall(request: payload.request, body: payload.body); defer { call.cancel() }
        #expect(server.bodies.isEmpty)
        try call.start()
        #expect(try await call.value() == reply)
        #expect(server.bodies == [payload.body])
        #expect(throws: (any Error).self) { try call.start() }
        #expect(server.bodies.count == 1)
        #expect(throws: (any Error).self) { try OllamaPreparedCall(request: payload.request, body: Data("changed".utf8)) }
    }
    @Test func redirectsAndOversizedKnownAndUnknownLengthsReject() async throws {
        let target = try LoopbackHTTPFixture(reply: LoopbackHTTPFixture.response()); defer { target.stop() }
        let targetURL = try await target.start()
        let responses = [LoopbackHTTPFixture.response(status: "302 Found", extra: "Location: \(targetURL.absoluteString)/redirect-target\r\n"),
            LoopbackHTTPFixture.response(Data(repeating: 32, count: 1_048_577)), LoopbackHTTPFixture.response(Data(repeating: 32, count: 1_048_577), includeLength: false)]
        for (index, response) in responses.enumerated() {
            let server = try LoopbackHTTPFixture(reply: response); defer { server.stop() }
            let payload = try await prepared(endpoint: server.start())
            let call = try OllamaPreparedCall(request: payload.request, body: payload.body); defer { call.cancel() }
            try call.start()
            if index == 0 { await #expect(throws: OllamaClientError.httpStatus(302)) { try await call.value() } }
            else { await #expect(throws: AIPhotoError.invalidResponse) { try await call.value() } }
            #expect(server.bodies.count == 1)
        }
        #expect(target.bodies.isEmpty)
    }
    @Test func cancellingUnstartedCallCannotSend() async throws {
        let server = try LoopbackHTTPFixture(reply: LoopbackHTTPFixture.response()); defer { server.stop() }
        let payload = try await prepared(endpoint: server.start())
        let call = try OllamaPreparedCall(request: payload.request, body: payload.body)
        call.cancel()
        #expect(throws: (any Error).self) { try call.start() }
        await #expect(throws: (any Error).self) { try await call.value() }
        #expect(server.bodies.isEmpty)
    }
}
#endif
