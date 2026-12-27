import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing
import SwiftTestSupport

@Suite struct StubSessionTests {
    private func url(_ text: String = "https://cards.invalid/v2/cards?q=name:Pika*&page=2") throws -> URL {
        try #require(URL(string: text))
    }

    @Test func answersAndRecords() async throws -> Void {
        let stub: StubSession = StubSession { (request: StubRequest) -> StubResponse in
            .json(#"{"query":"\#(request.query("q") ?? "")"}"#, status: 201)
        }
        var request: URLRequest = URLRequest(url: try url())
        request.setValue("Bearer abc", forHTTPHeaderField: "Authorization")
        let (data, response): (Data, URLResponse) = try await stub.session.data(for: request)
        #expect(String(decoding: data, as: UTF8.self) == #"{"query":"name:Pika*"}"#)
        let head: HTTPURLResponse = try #require(response as? HTTPURLResponse)
        #expect(head.statusCode == 201)
        #expect(head.value(forHTTPHeaderField: "content-type") == "application/json")
        let received: StubRequest = try #require(stub.requests.first)
        #expect(stub.requests.count == 1)
        #expect(received.method == "GET" && received.path == "/v2/cards" && received.body.isEmpty)
        #expect(received.query("page") == "2" && received.query("missing") == nil)
        #expect(received.header("authorization") == "Bearer abc")
    }

    @Test func seesABodyGivenAsDataAndOneSentAsAStream() async throws -> Void {
        let stub: StubSession = StubSession { (_: StubRequest) -> StubResponse in .json("{}") }
        let large: Data = Data((0..<100_000).map { (number: Int) -> UInt8 in UInt8(number % 251) })
        var asData: URLRequest = URLRequest(url: try url())
        asData.httpMethod = "POST"
        asData.httpBody = large
        _ = try await stub.session.data(for: asData)
        var asStream: URLRequest = URLRequest(url: try url())
        asStream.httpMethod = "PUT"
        asStream.httpBodyStream = InputStream(data: large)
        _ = try await stub.session.data(for: asStream)
        #expect(stub.requests.map { (request: StubRequest) -> String in request.method } == ["POST", "PUT"])
        #expect(stub.requests.allSatisfy { (request: StubRequest) -> Bool in request.body == large })
    }

    #if !canImport(FoundationNetworking)
    // Foundation on Linux keeps the body of an upload task to itself.
    @Test func seesTheBodyOfAnUpload() async throws -> Void {
        let stub: StubSession = StubSession { (_: StubRequest) -> StubResponse in .json("{}") }
        var request: URLRequest = URLRequest(url: try url())
        request.httpMethod = "POST"
        _ = try await stub.session.upload(for: request, from: Data("picture".utf8))
        #expect(stub.requests.map { (request: StubRequest) -> Data in request.body } == [Data("picture".utf8)])
    }
    #endif

    @Test func failsWithTheErrorTheTestThrows() async throws -> Void {
        let stub: StubSession = StubSession { (_: StubRequest) throws -> StubResponse in
            throw URLError(.notConnectedToInternet)
        }
        let error: URLError? = await #expect(throws: URLError.self) { try await stub.session.data(from: url()) }
        #expect(error?.code == .notConnectedToInternet)
        #expect(stub.requests.count == 1)
    }

    @Test func manyStubsAtOnceKeepApart() async throws -> Void {
        let address: URL = try url()
        try await withThrowingTaskGroup(of: Void.self) { (group: inout ThrowingTaskGroup<Void, any Error>) -> Void in
            for number: Int in 0..<40 {
                group.addTask { () async throws -> Void in
                    let stub: StubSession = StubSession { (_: StubRequest) async throws -> StubResponse in
                        try await Task.sleep(for: .milliseconds(Int.random(in: 0...20)))
                        return .json("\(number)")
                    }
                    for _: Int in 0..<3 {
                        let (data, _): (Data, URLResponse) = try await stub.session.data(from: address)
                        #expect(String(decoding: data, as: UTF8.self) == "\(number)")
                    }
                    #expect(stub.requests.count == 3)
                }
            }
            try await group.waitForAll()
        }
    }

    @Test func aSessionWorksWithoutItsStub() async throws -> Void {
        let session: URLSession = StubSession { (_: StubRequest) -> StubResponse in .json("1") }.session
        let (data, _): (Data, URLResponse) = try await session.data(from: url())
        #expect(data == Data("1".utf8))
    }

    @Test func theBodyComesInItsParts() async throws -> Void {
        let stub: StubSession = StubSession { (_: StubRequest) -> StubResponse in
            StubResponse(parts: [Data("ab".utf8), Data("cd".utf8)])
        }
        let (data, _): (Data, URLResponse) = try await stub.session.data(from: url())
        #expect(data == Data("abcd".utf8))
    }

    @Test func aConnectionCanDropInTheMiddle() async throws -> Void {
        let stub: StubSession = StubSession { (_: StubRequest) -> StubResponse in
            StubResponse(parts: [Data("ab".utf8)], ending: .failed(URLError(.networkConnectionLost)))
        }
        let error: URLError? = await #expect(throws: URLError.self) { try await stub.session.data(from: url()) }
        #expect(error?.code == .networkConnectionLost)
    }

    @Test func anAnswerCanBeHeldAndItsRequestCancelled() async throws -> Void {
        let gate: Gate = Gate()
        let stub: StubSession = StubSession { (_: StubRequest) async -> StubResponse in
            await gate.wait()
            return .json("late")
        }
        let address: URL = try url()
        let loading: Task<Data, any Error> = Task { () async throws -> Data in
            try await stub.session.data(from: address).0
        }
        try await eventually("the request arrived") { () -> Bool in gate.arrivals == 1 }
        loading.cancel()
        let error: (any Error)? = await #expect(throws: (any Error).self) { try await loading.value }
        #expect(error is CancellationError || (error as? URLError)?.code == .cancelled)
        // The late answer goes nowhere, and the session still works.
        gate.open()
        #expect(try await stub.session.data(from: address).0 == Data("late".utf8))
    }

    @Test func aStalledAnswerEndsWithTheSessionsTimeout() async throws -> Void {
        let configuration: URLSessionConfiguration = .ephemeral
        configuration.timeoutIntervalForRequest = 1
        let stub: StubSession = StubSession(configuration: configuration) { (_: StubRequest) -> StubResponse in
            StubResponse(parts: [Data("ab".utf8)], ending: .stalled)
        }
        let address: URL = try url()
        let loading: Task<Data, any Error> = Task { () async throws -> Data in
            try await stub.session.data(from: address).0
        }
        try await eventually { () -> Bool in stub.requests.count == 1 }
        #if canImport(FoundationNetworking)
        // Foundation on Linux times out only its own HTTP loader, so there the test ends the wait itself.
        loading.cancel()
        await #expect(throws: (any Error).self) { try await loading.value }
        #else
        let error: URLError? = await #expect(throws: URLError.self) { try await loading.value }
        #expect(error?.code == .timedOut)
        #endif
    }
}
