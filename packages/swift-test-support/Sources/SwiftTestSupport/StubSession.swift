import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// A `URLSession` that asks a function in the test for every answer and never reaches the network.
///
/// Each stub has a function and a record of its own, so tests that use stubs can run side by side.
///
/// ```swift
/// let stub: StubSession = StubSession { (request: StubRequest) -> StubResponse in
///     .json(#"{"cards": []}"#)
/// }
/// let client: CardClient = CardClient(session: stub.session)
/// ```
///
/// The function is kept until the test process ends. Capture an object weakly in it when a test checks that the object
/// goes away.
public final class StubSession: Sendable {
    /// The session to give to the code under test.
    public let session: URLSession
    private let exchange: StubExchange

    /// - Parameters:
    ///   - configuration: Its protocol classes are replaced. Everything else counts, such as its timeouts.
    ///   - answer: Gives the answer, or throws what the request should fail with, such as
    ///     `URLError(.notConnectedToInternet)`. It can wait first.
    public init(
        configuration: URLSessionConfiguration = .ephemeral,
        answer: @escaping @Sendable (StubRequest) async throws -> StubResponse
    ) {
        exchange = StubExchange(answer: answer)
        configuration.protocolClasses = [StubRegistry.shared.protocolClass(for: exchange)]
        session = URLSession(configuration: configuration)
    }

    /// The requests so far, in the order they started, with their bodies.
    public var requests: [StubRequest] { exchange.requests }
}

/// A request that a stub received.
public struct StubRequest: Sendable {
    public let urlRequest: URLRequest
    /// The whole body, also when it was sent as a stream, which is how `URLSession` passes it on. Empty without one, and
    /// on Linux also for an upload task, whose body Foundation there does not pass on.
    public let body: Data

    public var method: String { urlRequest.httpMethod ?? "GET" }
    public var path: String { urlRequest.url?.path(percentEncoded: false) ?? "" }

    /// The first value of a query item.
    public func query(_ name: String) -> String? {
        guard let url: URL = urlRequest.url else { return nil }
        let items: [URLQueryItem]? = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems
        return items?.first { (item: URLQueryItem) -> Bool in item.name == name }?.value
    }

    public func header(_ name: String) -> String? { urlRequest.value(forHTTPHeaderField: name) }
}

/// What a stub answers.
public struct StubResponse: Sendable {
    /// What happens after the last part of the body.
    public enum Ending: Sendable {
        case finished
        /// Nothing more comes, so the request ends with its own timeout.
        case stalled
        case failed(URLError)
    }

    public let status: Int
    public let headers: [String: String]
    /// The body, in the parts it arrives in.
    public let parts: [Data]
    public let ending: Ending

    public init(status: Int = 200, headers: [String: String] = [:], parts: [Data], ending: Ending = .finished) {
        self.status = status
        self.headers = headers
        self.parts = parts
        self.ending = ending
    }

    /// An answer that holds the JSON text exactly as given, so a test can also send broken JSON.
    public static func json(_ text: String, status: Int = 200) -> StubResponse {
        StubResponse(status: status, headers: ["Content-Type": "application/json"], parts: [Data(text.utf8)])
    }
}

/// One stub's answers and its record. The lock guards the record, which is why it can be shared between requests.
private final class StubExchange: @unchecked Sendable {
    let answer: @Sendable (StubRequest) async throws -> StubResponse
    private let lock: NSLock = NSLock()
    private var received: [StubRequest] = []

    init(answer: @escaping @Sendable (StubRequest) async throws -> StubResponse) {
        self.answer = answer
    }

    var requests: [StubRequest] { lock.withLock { () -> [StubRequest] in received } }

    func record(_ request: StubRequest) -> Void {
        lock.withLock { () -> Void in received.append(request) }
    }
}

/// Finds the stub for a protocol class. `URLSession` takes classes and not objects, and a class cannot tell which
/// session it works for, so every stub gets a class of its own. The lock guards both properties.
private final class StubRegistry: @unchecked Sendable {
    static let shared: StubRegistry = StubRegistry()

    private let lock: NSLock = NSLock()
    private var count: Int = 0
    private var exchanges: [ObjectIdentifier: StubExchange] = [:]

    func protocolClass(for exchange: StubExchange) -> AnyClass {
        lock.withLock { () -> AnyClass in
            count += 1
            let made: AnyClass = Self.makeClass(number: count, EndMark.self)
            exchanges[ObjectIdentifier(made)] = exchange
            return made
        }
    }

    func exchange(for protocolClass: AnyClass) -> StubExchange? {
        lock.withLock { () -> StubExchange? in exchanges[ObjectIdentifier(protocolClass)] }
    }

    /// Writes the number in binary as nested types, which gives a different class for every number.
    private static func makeClass<Mark>(number: Int, _: Mark.Type) -> AnyClass {
        if number == 0 { return StubProtocol<Mark>.self }
        return number.isMultiple(of: 2)
            ? makeClass(number: number / 2, ZeroMark<Mark>.self)
            : makeClass(number: number / 2, OneMark<Mark>.self)
    }
}

private enum EndMark {}
private enum ZeroMark<Rest> {}
private enum OneMark<Rest> {}

/// Answers the requests of one stub. `Mark` only makes the class unique.
private final class StubProtocol<Mark>: URLProtocol {
    private var answering: Task<Void, Never>?

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() -> Void {
        let loader: Loader = Loader(urlProtocol: self)
        guard let exchange: StubExchange = StubRegistry.shared.exchange(for: Self.self) else {
            loader.fail(URLError(.unknown))
            return
        }
        let received: StubRequest = StubRequest(urlRequest: request, body: wholeBody(of: request))
        exchange.record(received)
        answering = Task { () async -> Void in
            do {
                let response: StubResponse = try await exchange.answer(received)
                if !Task.isCancelled { loader.deliver(response) }
            } catch {
                if !Task.isCancelled { loader.fail(error) }
            }
        }
    }

    override func stopLoading() -> Void { answering?.cancel() }
}

/// Passes an answer to the URL loading system from the task that made it.
///
/// `URLProtocol` is not `Sendable`. This is safe because the protocol object starts one task, the task alone calls the
/// client, and what it reads of the object, its request and its client, never changes.
private struct Loader: @unchecked Sendable {
    let urlProtocol: URLProtocol

    func fail(_ error: any Error) -> Void {
        urlProtocol.client?.urlProtocol(urlProtocol, didFailWithError: error)
    }

    func deliver(_ response: StubResponse) -> Void {
        guard let url: URL = urlProtocol.request.url,
              let head: HTTPURLResponse = HTTPURLResponse(
                  url: url, statusCode: response.status, httpVersion: "HTTP/1.1", headerFields: response.headers
              )
        else {
            fail(URLError(.badURL))
            return
        }
        let client: (any URLProtocolClient)? = urlProtocol.client
        client?.urlProtocol(urlProtocol, didReceive: head, cacheStoragePolicy: .notAllowed)
        #if canImport(FoundationNetworking)
        // Foundation on Linux returns only the last part from its async calls, so it gets the whole body at once.
        client?.urlProtocol(urlProtocol, didLoad: Data(response.parts.joined()))
        #else
        for part: Data in response.parts { client?.urlProtocol(urlProtocol, didLoad: part) }
        #endif
        switch response.ending {
        case .finished: client?.urlProtocolDidFinishLoading(urlProtocol)
        case .stalled: break
        case .failed(let error): fail(error)
        }
    }
}

private func wholeBody(of request: URLRequest) -> Data {
    if let body: Data = request.httpBody { return body }
    guard let stream: InputStream = request.httpBodyStream else { return Data() }
    stream.open()
    defer { stream.close() }
    var body: Data = Data()
    var buffer: [UInt8] = [UInt8](repeating: 0, count: 16_384)
    while true {
        let count: Int = stream.read(&buffer, maxLength: buffer.count)
        if count <= 0 { return body }
        body.append(contentsOf: buffer[..<count])
    }
}
