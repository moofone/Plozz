import CoreModels
import XCTest
@testable import CoreNetworking

final class OpenAIChatClientTests: XCTestCase {
    private final class Server: HTTPClient, @unchecked Sendable {
        let status: Int, body: String, error: (any Error)?
        var requests: [(Endpoint, URL)] = []

        init(_ status: Int = 200, _ body: String = "", error: (any Error)? = nil) {
            (self.status, self.body, self.error) = (status, body, error)
        }

        func send(_ endpoint: Endpoint, baseURL: URL) async throws -> (Data, HTTPURLResponse) {
            requests.append((endpoint, baseURL))
            if let error { throw error }
            return (Data(body.utf8), HTTPURLResponse(url: baseURL, statusCode: status, httpVersion: nil, headerFields: nil)!)
        }
    }

    private let endpoint = AIEndpoint(baseURL: URL(string: "https://example.com/v1")!, key: "secret", model: "a-model")

    func testSendsThePlainRequest() async throws {
        let server = Server(200, #"{"id":"x","object":"chat.completion","choices":[{"index":0,"message":{"role":"assistant","content":"Hi"},"finish_reason":"stop"}]}"#)
        let answer = try await OpenAIChatClient(http: server).answer([.init(.system, "Be brief."), .init(.user, "Hello")], from: endpoint)
        XCTAssertEqual(answer, "Hi")
        let (request, base) = try XCTUnwrap(server.requests.first)
        XCTAssertEqual(base, endpoint.baseURL)
        XCTAssertEqual(request.path, "/chat/completions")
        XCTAssertEqual(request.method, .post)
        XCTAssertEqual(request.headers["Authorization"], "Bearer secret")
        XCTAssertEqual(request.redirectPolicy, .sameOrigin)
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(request.body)) as? NSDictionary)
        XCTAssertEqual(body, ["model": "a-model", "messages": [["role": "system", "content": "Be brief."], ["role": "user", "content": "Hello"]]])
    }

    func testNoKeySendsNoAuthorization() async throws {
        let server = Server(200, #"{"choices":[{"message":{"content":"OK"}}]}"#)
        var endpoint = endpoint
        endpoint.key = nil
        let result = await OpenAIChatClient(http: server).check(endpoint)
        XCTAssertEqual(result, .working)
        XCTAssertNil(server.requests.first?.0.headers["Authorization"])
    }

    func testFailuresAreToldApart() async {
        for (server, expected) in [
            (Server(401, #"{"error":{"message":"Incorrect API key provided","code":"invalid_api_key"}}"#), .keyRejected),
            (Server(404, #"{"error":{"message":"The model `x` does not exist","code":"model_not_found"}}"#), .unknownModel),
            (Server(400, #"{"error":{"message":"Invalid model name","code":400}}"#), .unknownModel),
            (Server(404, "<html>Not Found</html>"), .notCompatible),
            (Server(200, "<html>Welcome</html>"), .notCompatible),
            (Server(200, #"{"choices":[]}"#), .notCompatible),
            (Server(429, #"{"error":{"message":"You exceeded your current quota","code":"insufficient_quota"}}"#), .limitReached),
            (Server(503, ""), .unreachable),
            (Server(error: AppError.serverUnreachable), .unreachable)
        ] as [(Server, AIEndpointCheck)] {
            let result = await OpenAIChatClient(http: server).check(endpoint)
            XCTAssertEqual(result, expected, "\(server.status) \(server.body)")
        }
    }

    func testCancellationIsNotAFailure() async {
        do {
            _ = try await OpenAIChatClient(http: Server(error: AppError.cancelled)).answer([], from: endpoint)
            XCTFail("Expected cancellation")
        } catch { XCTAssertTrue(error is CancellationError) }
    }
}
