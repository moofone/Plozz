import CoreModels
import Foundation

public struct AIChatMessage: Codable, Equatable, Sendable {
    public enum Role: String, Codable, Sendable { case system, user, assistant }
    public var role: Role
    public var content: String

    public init(_ role: Role, _ content: String) {
        self.role = role
        self.content = content
    }
}

public struct AIEndpointFailure: Error, Equatable, Sendable {
    public let reason: AIEndpointCheck

    public init(reason: AIEndpointCheck) {
        self.reason = reason
    }
}

/// The plain OpenAI Chat Completions request. It sends only the two fields every compatible
/// server takes, since many reject the optional ones.
/// https://platform.openai.com/docs/api-reference/chat/create
public struct OpenAIChatClient: Sendable {
    private let http: any HTTPClient

    public init(http: (any HTTPClient)? = nil) {
        self.http = http ?? URLSessionHTTPClient(session: .aiAnswers)
    }

    /// The answer's text.
    public func answer(_ messages: [AIChatMessage], from endpoint: AIEndpoint) async throws -> String {
        // The key must not follow a redirect to another server.
        var request = try Endpoint(
            method: .post, path: "/chat/completions",
            headers: endpoint.key.map { ["Authorization": "Bearer \($0)"] } ?? [:],
            redirectPolicy: .sameOrigin, allowsAutomaticAddressRetry: false
        ).jsonBody(ChatRequest(model: endpoint.model, messages: messages))
        request.maximumResponseBytes = 1_048_576

        let data: Data, response: HTTPURLResponse
        do {
            (data, response) = try await http.sendRaw(request, baseURL: endpoint.baseURL)
        } catch {
            if Task.isCancelled || error is CancellationError || error as? AppError == .cancelled { throw CancellationError() }
            throw AIEndpointFailure(reason: error as? AppError == .invalidResponse ? .notCompatible : .unreachable)
        }
        guard (200...299).contains(response.statusCode) else {
            throw AIEndpointFailure(reason: Self.reason(status: response.statusCode, body: data))
        }
        guard let text = (try? JSONDecoder().decode(ChatResponse.self, from: data))?.choices.first?.message.content
        else { throw AIEndpointFailure(reason: .notCompatible) }
        return text
    }

    /// Asks for one word, which proves the address, key and model together.
    public func check(_ endpoint: AIEndpoint) async -> AIEndpointCheck {
        do {
            _ = try await answer([.init(.user, "Reply with the word OK.")], from: endpoint)
            return .working
        } catch { return (error as? AIEndpointFailure)?.reason ?? .unreachable }
    }

    private static func reason(status: Int, body: Data) -> AIEndpointCheck {
        let error = (try? JSONDecoder().decode(ErrorResponse.self, from: body))?.error
        switch status {
        case 401, 403: return .keyRejected
        case 402, 429: return .limitReached
        case 500...: return .unreachable
        default:
            // A wrong path is a 404 too, but only the API says it in this shape.
            guard let error else { return .notCompatible }
            return error.code == "model_not_found" || error.message?.localizedCaseInsensitiveContains("model") == true
                ? .unknownModel : .notCompatible
        }
    }

    private struct ChatRequest: Encodable {
        let model: String
        let messages: [AIChatMessage]
    }

    private struct ChatResponse: Decodable {
        struct Choice: Decodable { let message: Message }
        struct Message: Decodable { let content: String? }
        let choices: [Choice]
    }

    private struct ErrorResponse: Decodable {
        struct Detail: Decodable {
            let message: String?
            let code: String?

            private enum CodingKeys: CodingKey { case message, code }

            init(from decoder: Decoder) throws {
                let values = try decoder.container(keyedBy: CodingKeys.self)
                message = try? values.decode(String.self, forKey: .message)
                code = try? values.decode(String.self, forKey: .code) // Some servers send a number.
            }
        }
        let error: Detail
    }
}

private extension URLSession {
    /// A model can think for a while before its first byte.
    static let aiAnswers: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 45
        configuration.timeoutIntervalForResource = 60
        configuration.waitsForConnectivity = false
        return URLSession(configuration: configuration)
    }()
}
