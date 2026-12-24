import Foundation
import Testing
@testable import PostithekaKit

/// The uploader's bookkeeping, against a stub: the test process cannot own a real background
/// session, so `BackgroundUploadTests` in the app covers that part on a simulator.
@Suite(.serialized, .timeLimit(.minutes(1)))
struct UploaderTests {
    func uploader() -> BackgroundUploader {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubStorage.self]
        return BackgroundUploader(configuration: configuration)
    }

    func file() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try Data(repeating: 1, count: 100_000).write(to: url)
        return url
    }

    let to = Upload(media_id: "m1", upload_url: "http://storage.test/m1", method: .PUT, headers: .init(additionalProperties: ["Content-Type": "video/mp4"]), expires_at: .now)

    @Test func sendsTheFileWithItsHeaders() async throws {
        StubStorage.status = 200
        try await uploader().upload(file: file(), to: to) { _ in }
        #expect(StubStorage.last?.httpMethod == "PUT")
        #expect(StubStorage.last?.value(forHTTPHeaderField: "Content-Type") == "video/mp4")
    }

    /// Storage's refusal is an answer, so the session reports no error.
    @Test func aRefusalIsAnError() async throws {
        StubStorage.status = 403
        await #expect(throws: UploadRefused(status: 403)) { try await uploader().upload(file: file(), to: to) { _ in } }
    }

    @Test func cancellingStopsTheTransfer() async throws {
        StubStorage.status = 0 // never answers
        let up = uploader(), url = try file()
        let work = Task { try await up.upload(file: url, to: to) { _ in } }
        try await Task.sleep(for: .milliseconds(100))
        work.cancel()
        await #expect(throws: (any Error).self) { try await work.value }
    }

    @Test func aFileThatIsGoneIsAnError() async {
        StubStorage.status = 200
        await #expect(throws: (any Error).self) {
            try await uploader().upload(file: URL(fileURLWithPath: "/nonexistent/\(UUID())"), to: to) { _ in }
        }
    }
}

final class StubStorage: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var status = 200
    nonisolated(unsafe) static var last: URLRequest?

    override class func canInit(with _: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        Self.last = request
        guard Self.status > 0 else { return }
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: Self.status, httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}
