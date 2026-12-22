import Foundation
import CryptoKit
import Security
import os

public protocol HTTPTransport: Sendable {
    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse)
}

public protocol WebSocketTransport: Sendable {
    func connect(request: URLRequest) async throws
    func send(text: String) async throws
    func receive() async throws -> String
    func close() async
}

public struct CertificatePinningValidator: Sendable {
    public static func sha256Hex(of derData: Data) -> String {
        SHA256.hash(data: derData).map { String(format: "%02x", $0) }.joined()
    }

    public static func validFingerprint(_ pin: String) -> Bool {
        pin.utf8.count == 64 && pin.allSatisfy { $0.isASCII && $0.isHexDigit }
    }

    public static func matches(derData: Data, expectedFingerprint: String) -> Bool {
        validFingerprint(expectedFingerprint) && sha256Hex(of: derData) == expectedFingerprint.lowercased()
    }
}

// Each request/handshake owns its challenge result, including during concurrent retries.
private final class BridgeDelegate: NSObject, URLSessionWebSocketDelegate {
    let pin: String?
    let rejected = OSAllocatedUnfairLock(initialState: false)
    let opening = AsyncThrowingStream<Void, any Error>.makeStream()

    init(pin: String?) { self.pin = pin }

    func urlSession(_ session: URLSession, task: URLSessionTask, didReceive challenge: URLAuthenticationChallenge,
                    completionHandler: @escaping @Sendable (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        guard challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust,
              let pin else { return completionHandler(.performDefaultHandling, nil) }
        guard let trust = challenge.protectionSpace.serverTrust,
              let leaf = (SecTrustCopyCertificateChain(trust) as? [SecCertificate])?.first,
              CertificatePinningValidator.matches(derData: SecCertificateCopyData(leaf) as Data, expectedFingerprint: pin)
        else {
            rejected.withLock { $0 = true }
            return completionHandler(.cancelAuthenticationChallenge, nil)
        }
        completionHandler(.useCredential, URLCredential(trust: trust))
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }

    func urlSession(_ session: URLSession, webSocketTask: URLSessionWebSocketTask, didOpenWithProtocol protocol: String?) {
        opening.continuation.yield(())
        opening.continuation.finish()
    }

    func urlSession(_ session: URLSession, webSocketTask: URLSessionWebSocketTask,
                    didCloseWith closeCode: URLSessionWebSocketTask.CloseCode, reason: Data?) {
        opening.continuation.finish(throwing: URLError(.networkConnectionLost))
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
        if rejected.withLock({ $0 }) { opening.continuation.finish(throwing: BridgeClientError.certificatePinMismatch) }
        else if let response = task.response as? HTTPURLResponse, response.statusCode >= 300 {
            opening.continuation.finish(throwing: BridgeClientError.response(status: response.statusCode, data: Data()))
        } else {
            opening.continuation.finish(throwing: error ?? URLError(.networkConnectionLost))
        }
    }
}

struct SessionHTTP: HTTPTransport {
    let pin: String?
    private let session = URLSession(configuration: .ephemeral)
    init(pin: String?) { self.pin = pin }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let delegate = BridgeDelegate(pin: pin)
        do {
            let (data, response) = try await session.data(for: request, delegate: delegate)
            guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
            return (data, http)
        } catch {
            if delegate.rejected.withLock({ $0 }) { throw BridgeClientError.certificatePinMismatch }
            throw error
        }
    }
}

actor SessionWebSocket: WebSocketTransport {
    let pin: String?
    private var session: URLSession?
    private var task: URLSessionWebSocketTask?

    init(pin: String?) { self.pin = pin }

    func connect(request: URLRequest) async throws {
        let delegate = BridgeDelegate(pin: pin)
        let session = URLSession(configuration: .ephemeral, delegate: delegate, delegateQueue: nil)
        let task = session.webSocketTask(with: request)
        self.session = session
        self.task = task
        task.resume()
        for try await _ in delegate.opening.stream { return }
        throw CancellationError()
    }

    func send(text: String) async throws {
        guard let task else { throw URLError(.notConnectedToInternet) }
        try await task.send(.string(text))
    }

    func receive() async throws -> String {
        guard let task else { throw URLError(.notConnectedToInternet) }
        switch try await task.receive() {
        case .string(let text): return text
        case .data(let data): return String(decoding: data, as: UTF8.self)
        @unknown default: throw URLError(.cannotDecodeContentData)
        }
    }

    func close() async {
        task?.cancel(with: .goingAway, reason: nil)
        session?.invalidateAndCancel()
        task = nil
        session = nil
    }
}

public enum BridgeClientError: Error, LocalizedError, Sendable, Equatable {
    case unauthorized, forbiddenNetwork, approvalAlreadyResolved
    case notFound(String), agentApiUnavailable(String), invalidRequest(String)
    case pairError(code: String, message: String), network(String), invalidURL, certificatePinMismatch

    public var errorDescription: String? {
        switch self {
        case .unauthorized: "The device token was rejected."
        case .forbiddenNetwork: "The bridge rejected this network."
        case .approvalAlreadyResolved: "Another device already resolved this approval."
        case let .notFound(message), let .agentApiUnavailable(message), let .invalidRequest(message),
             let .pairError(_, message), let .network(message): message
        case .invalidURL: "Invalid bridge address."
        case .certificatePinMismatch: "The bridge certificate does not match the paired fingerprint."
        }
    }

    static func response(status: Int, data: Data) -> Self {
        let detail = (try? BridgeCoding.decoder().decode(BridgeErrorEnvelope.self, from: data))?.error
        let message = detail?.message ?? HTTPURLResponse.localizedString(forStatusCode: status)
        switch status {
        case 401: return .unauthorized
        case 403: return .forbiddenNetwork
        case 404: return .notFound(message)
        case 409 where detail?.code == "APPROVAL_ALREADY_RESOLVED": return .approvalAlreadyResolved
        case 503 where detail?.code == "AGENTAPI_UNAVAILABLE": return .agentApiUnavailable(message)
        case 502, 503, 504: return .network(message)
        default:
            if let code = detail?.code, code.hasPrefix("PAIR_CODE_") { return .pairError(code: code, message: message) }
            return .invalidRequest(message)
        }
    }
}

func transportError(_ error: any Error) -> any Error {
    if error is CancellationError || error is BridgeClientError { return error }
    if let urlError = error as? URLError {
        switch urlError.code {
        case .cancelled: return CancellationError()
        case .serverCertificateUntrusted, .serverCertificateHasBadDate, .serverCertificateHasUnknownRoot,
             .serverCertificateNotYetValid, .secureConnectionFailed, .clientCertificateRejected, .clientCertificateRequired:
            return BridgeClientError.invalidRequest(urlError.localizedDescription)
        case .userAuthenticationRequired: return BridgeClientError.unauthorized
        default: break
        }
    }
    return BridgeClientError.network(error.localizedDescription)
}
