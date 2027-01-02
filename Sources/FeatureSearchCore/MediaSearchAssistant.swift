import CoreModels
import CoreNetworking
import Foundation

/// The viewer's AI service, as Search asks it for changes.
public struct MediaSearchAssistant: Sendable {
    public typealias Answer = @Sendable ([AIChatMessage]) async throws -> String

    /// Where the words go, for telling the viewer.
    public let host: String
    public let answer: Answer

    public init(host: String, answer: @escaping Answer) {
        self.host = host
        self.answer = answer
    }

    /// `nil` until a service is saved, and on a kids profile.
    public init?(endpoint: AIEndpoint?, isKids: Bool) {
        guard let endpoint, !isKids, let host = endpoint.baseURL.host() else { return nil }
        self.init(host: host) { try await OpenAIChatClient().answer($0, from: endpoint) }
    }
}
