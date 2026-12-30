import Foundation

/// Requests waiting to be accepted, saved to a file so they survive the app closing.
final class Outbox {
    struct Request: Codable {
        let id: String
        let endpoint: String
        let body: Data
        let created: Date
    }
    
    static let limit = 200
    static let maxAge: TimeInterval = 7 * 24 * 60 * 60
    
    static var defaultURL: URL? {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appendingPathComponent("PostlogAnalytics/outbox.json")
    }
    
    private let url: URL?
    private var requests: [Request] = []
    
    init(url: URL?) {
        self.url = url
        if let url = url, let data = try? Data(contentsOf: url),
           let saved = try? JSONDecoder().decode([Request].self, from: data) {
            requests = saved.filter { Date().timeIntervalSince($0.created) < Outbox.maxAge }
        }
    }
    
    var first: Request? { requests.first }
    var count: Int { requests.count }
    
    /// Returns the new request's ID. The oldest is dropped when there are too many.
    func add(endpoint: String, body: Data) -> String {
        let request = Request(id: UUID().uuidString, endpoint: endpoint, body: body, created: Date())
        requests.append(request)
        if requests.count > Outbox.limit {
            requests.removeFirst(requests.count - Outbox.limit)
        }
        save()
        return request.id
    }
    
    func remove(_ id: String) {
        requests.removeAll { $0.id == id }
        save()
    }
    
    private func save() {
        guard let url = url, let data = try? JSONEncoder().encode(requests) else { return }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: url, options: .atomic)
    }
}
