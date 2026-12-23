import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Sends requests: `URLSession` in the app, a fake server in the tests.
public protocol HTTPTransport: Sendable {
    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse)
}

extension URLSession: HTTPTransport {
    public func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let (data, response) = try await data(for: request)
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        return (data, http)
    }
}

/// Something went wrong in a way that can be explained to the user; the message is shown as it is.
public struct UserFacingError: LocalizedError, Equatable, Sendable {
    public var message: String
    public init(_ message: String) { self.message = message }
    public var errorDescription: String? { message }
}

func isCancellation(_ error: Error) -> Bool {
    error is CancellationError || (error as? URLError)?.code == .cancelled
}

extension KeyedDecodingContainer {
    /// A value, or nil when it's missing or isn't what was expected: one odd field in one show shouldn't stop
    /// a whole scan.
    func lenient<T: Decodable>(_ type: T.Type, _ key: Key) -> T? { (try? decodeIfPresent(type, forKey: key)) ?? nil }
}
