import XCTest
@testable import PostlogAnalytics

final class DeliveryTests: XCTestCase {
    private var outbox: URL!
    private var defaults: UserDefaults!
    private var suite: String!
    private var bodies: [[String: Any]] = []
    
    override func setUp() {
        super.setUp()
        outbox = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID()).json")
        suite = "postlog-tests-\(UUID())"
        defaults = UserDefaults(suiteName: suite)
        bodies = []
    }
    
    override func tearDown() {
        MockURLProtocol.requestHandler = nil
        try? FileManager.default.removeItem(at: outbox)
        defaults.removePersistentDomain(forName: suite)
        super.tearDown()
    }
    
    private func client() -> PostlogAnalytics {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockURLProtocol.self]
        let client = PostlogAnalytics(session: URLSession(configuration: config), outboxURL: outbox, defaults: defaults)
        client.initialize(token: "test_token")
        return client
    }
    
    private func answer(_ status: Int, _ json: String = "{}") {
        MockURLProtocol.requestHandler = { request in
            var data = request.httpBody ?? Data()
            if let stream = request.httpBodyStream {
                var buffer = [UInt8](repeating: 0, count: 4096)
                stream.open()
                while stream.hasBytesAvailable {
                    let read = stream.read(&buffer, maxLength: buffer.count)
                    if read <= 0 { break }
                    data.append(buffer, count: read)
                }
                stream.close()
            }
            let body = (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
            DispatchQueue.main.async { self.bodies.append(body) }
            let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!
            return (response, Data(json.utf8))
        }
    }
    
    private func track(_ client: PostlogAnalytics, _ name: String) -> Error? {
        let done = expectation(description: name)
        var result: Error?
        client.track(name: name, channel: "c", project: "p", userId: "u") { error in
            result = error
            done.fulfill()
        }
        wait(for: [done], timeout: 5)
        return result
    }
    
    func testAFailedEventIsSentAgainAfterARestart() {
        answer(500)
        XCTAssertEqual(track(client(), "sign_up") as? PostlogError, .requestFailed(statusCode: 500))
        XCTAssertEqual(Outbox(url: outbox).count, 1)
        
        answer(200)
        let second = client()
        XCTAssertNil(track(second, "login"))
        XCTAssertEqual(bodies.compactMap { $0["name"] as? String }, ["sign_up", "sign_up", "login"])
        XCTAssertEqual(bodies[0]["event_id"] as? String, bodies[1]["event_id"] as? String)
        XCTAssertEqual(Outbox(url: outbox).count, 0)
    }
    
    func testARefusedEventIsDropped() {
        answer(400)
        XCTAssertEqual(track(client(), "bad") as? PostlogError, .requestFailed(statusCode: 400))
        XCTAssertEqual(Outbox(url: outbox).count, 0)
    }
    
    func testExperimentsAreLoadedSavedAndCleared() async {
        answer(200, #"{"experiments":[{"key":"onboarding","variant":"short","config":{"steps":3}}]}"#)
        let first = client()
        XCTAssertNil(first.config("onboarding"))
        await first.loadExperiments(userId: "u", project: "p")
        XCTAssertEqual(first.config("onboarding")?["steps"] as? Int, 3)
        XCTAssertEqual(first.variant("onboarding"), "short")
        
        // The next launch has the answer before loading, and keeps it if the API is down.
        answer(500)
        let second = client()
        XCTAssertEqual(second.variant("onboarding"), "short")
        await second.loadExperiments(userId: "u", project: "p")
        XCTAssertEqual(second.variant("onboarding"), "short")
        
        // Never another user's.
        await second.loadExperiments(userId: "other", project: "p")
        XCTAssertNil(second.variant("onboarding"))
        
        answer(200, #"{"experiments":[{"key":"onboarding","variant":"short","config":{}}]}"#)
        await second.loadExperiments(userId: "u", project: "p")
        second.clearExperiments()
        XCTAssertNil(client().variant("onboarding"))
    }
}
