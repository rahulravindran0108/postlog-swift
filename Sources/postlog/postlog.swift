import Foundation

/// A lightweight analytics library for SwiftUI applications
/// that sends events to Postlog analytics backend
public class PostlogAnalytics {
    // MARK: - Properties
    
    /// The shared instance for the analytics client
    public static let shared = PostlogAnalytics()
    
    /// Base URL for API requests
    private let baseURL = "https://api.postlog.app/v1"
    
    /// Authentication token for API requests
    private var token: String?
    
    /// Guards the token and the waiting requests
    private let queue = DispatchQueue(label: "com.postlog.analytics", qos: .utility)
    
    /// Completion queue for callbacks (defaults to main)
    private let completionQueue = DispatchQueue.main
    
    /// Session configuration
    private let session: URLSession
    
    /// Requests not yet accepted by Postlog, oldest first. Only used on `queue`.
    private let outbox: Outbox
    private var completions: [String: (Error?) -> Void] = [:]
    private var isSending = false
    private var failures = 0
    
    /// The running experiments of one user, guarded by `lock`.
    private let lock = NSLock()
    private let defaults: UserDefaults
    private var experiments = ExperimentStore.Saved()
    private var experimentRequest = 0
    
    /// Flag to enable debug logging
    public var debugLoggingEnabled = false
    
    // MARK: - Initialization
    
    private convenience init() {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 30
        config.timeoutIntervalForResource = 30
        
        self.init(session: URLSession(configuration: config), outboxURL: Outbox.defaultURL, defaults: .standard)
    }
    
    /// Initializer with custom URL session for testing. Without an `outboxURL`
    /// waiting requests are only kept in memory.
    internal init(session: URLSession, outboxURL: URL? = nil, defaults: UserDefaults = .standard) {
        self.session = session
        self.outbox = Outbox(url: outboxURL)
        self.defaults = defaults
        self.experiments = ExperimentStore.load(from: defaults)
    }
    
    // MARK: - Public Methods
    
    /// Initialize the analytics client with an API token
    /// - Parameter token: Your Postlog API token
    /// - Parameter completion: Optional completion handler called when initialization is complete
    public func initialize(token: String, completion: ((Error?) -> Void)? = nil) {
        queue.sync { self.token = token }
        debugLog("Postlog Analytics initialized with token")
        
        // Send what earlier runs could not.
        queue.async { [weak self] in self?.sendNext() }
        
        // Call completion handler if provided
        if let completion = completion {
            completionQueue.async {
                completion(nil)
            }
        }
    }
    
    /// Identify a user with custom properties
    /// - Parameters:
    ///   - userId: The unique identifier for the user
    ///   - project: The project name
    ///   - properties: A dictionary of user properties (values must be String, Int, Double, or Bool)
    ///   - completion: Optional completion handler (called on main thread)
    public func identify(
        userId: String,
        project: String,
        properties: [String: Any],
        completion: ((Error?) -> Void)? = nil
    ) {
        queue.async { [weak self] in
            guard let self = self else { return }
            
            // Verify the token is set
            guard self.token != nil else {
                self.debugLog("Error: Analytics not initialized with token")
                self.handleCompletion(PostlogError.notInitialized, completion: completion)
                return
            }
            
            // Validate properties
            guard self.validateProperties(properties) else {
                self.debugLog("Error: Invalid property types in identify call")
                self.handleCompletion(PostlogError.invalidProperties, completion: completion)
                return
            }
            
            // Create the identification payload
            let payload: [String: Any] = [
                "user_id": userId,
                "project": project,
                "properties": properties
            ]
            
            self.enqueue(endpoint: "/user/identify", payload: payload, completion: completion)
        }
    }
    
    /// Track an event
    /// - Parameters:
    ///   - name: The name of the event
    ///   - channel: The channel for the event
    ///   - project: The project name
    ///   - userId: The unique identifier for the user
    ///   - icon: An emoji icon for the event
    ///   - description: A description of the event
    ///   - tags: Additional tags for the event (values must be String, Int, Double, or Bool)
    ///   - completion: Optional completion handler (called on main thread)
    public func track(
        name: String,
        channel: String,
        project: String,
        userId: String,
        icon: String = "",
        description: String = "",
        tags: [String: Any] = [:],
        completion: ((Error?) -> Void)? = nil
    ) {
        queue.async { [weak self] in
            guard let self = self else { return }
            
            // Verify the token is set
            guard self.token != nil else {
                self.debugLog("Error: Analytics not initialized with token")
                self.handleCompletion(PostlogError.notInitialized, completion: completion)
                return
            }
            
            // Validate tags
            guard self.validateProperties(tags) else {
                self.debugLog("Error: Invalid tag types in track call")
                self.handleCompletion(PostlogError.invalidProperties, completion: completion)
                return
            }
            
            // Create the event payload. The ID lets Postlog ignore a repeat.
            let payload: [String: Any] = [
                "event_id": UUID().uuidString,
                "name": name,
                "channel": channel,
                "project": project,
                "user_id": userId,
                "icon": icon,
                "description": description,
                "tags": tags,
                "timestamp": Int(Date().timeIntervalSince1970 * 1000)
            ]
            
            self.enqueue(endpoint: "/log", payload: payload, completion: completion)
        }
    }
    
    // MARK: - Experiments
    
    /// Asks Postlog which experiments are running for this user, and saves the answer.
    /// Call it at launch and after sign-in. It waits 2 seconds at most; if there is no
    /// answer by then, the last saved answer for this user stays in place.
    public func loadExperiments(userId: String, project: String) async {
        guard let token = queue.sync(execute: { self.token }) else {
            debugLog("Error: Analytics not initialized with token")
            return
        }
        let owner = "\(project)/\(userId)"
        let number: Int = locked {
            // Another user's configs must never be handed out.
            if experiments.owner != owner {
                experiments = ExperimentStore.Saved(owner: owner)
                ExperimentStore.save(experiments, to: defaults)
            }
            experimentRequest += 1
            return experimentRequest
        }
        
        guard let body = try? JSONSerialization.data(withJSONObject: ["project": project, "user_id": userId]),
              var request = makeRequest(endpoint: "/user/experiments", body: body, token: token) else { return }
        request.timeoutInterval = 2
        
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            let once = Once { done.resume() }
            let task = session.dataTask(with: request) { data, response, error in
                defer { once.run() }
                guard error == nil, (response as? HTTPURLResponse)?.statusCode == 200, let data = data,
                      let running = ExperimentStore.parse(data) else {
                    self.debugLog("Error: Could not load experiments")
                    return
                }
                self.locked {
                    // A newer load, or a sign-out, makes this answer stale.
                    guard number == self.experimentRequest else { return }
                    self.experiments.running = running
                    ExperimentStore.save(self.experiments, to: self.defaults)
                }
            }
            task.resume()
            DispatchQueue.global().asyncAfter(deadline: .now() + 2) {
                once.run { task.cancel() }
            }
        }
    }
    
    /// The config of a running experiment this user is in, or nil to use your defaults.
    public func config(_ key: String) -> [String: Any]? {
        locked { experiments.running[key]?.config }
    }
    
    /// The variant this user got, such as "control", or nil. Useful as an event tag.
    public func variant(_ key: String) -> String? {
        locked { experiments.running[key]?.variant }
    }
    
    /// Forgets the saved experiments. Call it at sign-out.
    public func clearExperiments() {
        locked {
            experimentRequest += 1
            experiments = ExperimentStore.Saved()
            ExperimentStore.save(experiments, to: defaults)
        }
    }
    
    // MARK: - Private Methods
    
    private func locked<T>(_ work: () -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return work()
    }
    
    /// Validates that properties only contain allowed value types
    /// - Parameter properties: The properties to validate
    /// - Returns: Whether the properties are valid
    private func validateProperties(_ properties: [String: Any]) -> Bool {
        for (_, value) in properties {
            if !(value is String || value is Int || value is Double || value is Bool) {
                return false
            }
        }
        return true
    }
    
    private func makeRequest(endpoint: String, body: Data, token: String) -> URLRequest? {
        guard let url = URL(string: baseURL + endpoint) else { return nil }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.addValue("application/json", forHTTPHeaderField: "Content-Type")
        request.addValue("application/json", forHTTPHeaderField: "Accept")
        request.addValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.httpBody = body
        return request
    }
    
    /// Saves a request and sends it after the ones before it. Call on `queue`.
    private func enqueue(endpoint: String, payload: [String: Any], completion: ((Error?) -> Void)?) {
        guard JSONSerialization.isValidJSONObject(payload),
              let body = try? JSONSerialization.data(withJSONObject: payload) else {
            debugLog("Error: Failed to serialize JSON")
            handleCompletion(PostlogError.serializationFailed, completion: completion)
            return
        }
        let id = outbox.add(endpoint: endpoint, body: body)
        completions[id] = completion
        sendNext()
    }
    
    /// Sends the oldest waiting request. One at a time, so a user is identified before
    /// their first event arrives. Call on `queue`.
    private func sendNext() {
        guard !isSending, let token = token, let next = outbox.first else { return }
        guard let request = makeRequest(endpoint: next.endpoint, body: next.body, token: token) else {
            finish(next, error: PostlogError.invalidURL)
            return
        }
        isSending = true
        session.dataTask(with: request) { [weak self] _, response, error in
            guard let self = self else { return }
            self.queue.async {
                self.isSending = false
                let status = (response as? HTTPURLResponse)?.statusCode
                if error == nil, let status = status, (200...299).contains(status) {
                    self.debugLog("Request succeeded")
                    self.finish(next, error: nil)
                } else if let status = status, (400...499).contains(status), status != 408, status != 429 {
                    // Sending it again would get the same answer.
                    self.debugLog("Error: Request refused with status code \(status)")
                    self.finish(next, error: PostlogError.requestFailed(statusCode: status))
                } else {
                    let problem = error ?? status.map { PostlogError.requestFailed(statusCode: $0) }
                        ?? PostlogError.invalidResponse
                    self.debugLog("Error: Request failed, will retry: \(problem)")
                    self.retryLater(problem)
                }
            }
        }.resume()
    }
    
    private func finish(_ request: Outbox.Request, error: Error?) {
        outbox.remove(request.id)
        failures = 0
        handleCompletion(error, completion: completions.removeValue(forKey: request.id))
        sendNext()
    }
    
    /// Tries again after 4, 8, 16... seconds, up to 5 minutes. A new event or the next
    /// launch also tries again.
    private func retryLater(_ error: Error) {
        // Completion handlers report the first attempt.
        for completion in completions.values {
            handleCompletion(error, completion: completion)
        }
        completions = [:]
        failures += 1
        let delay = min(pow(2, Double(failures + 1)), 300)
        queue.asyncAfter(deadline: .now() + delay) { [weak self] in self?.sendNext() }
    }
    
    /// Handles calling the completion handler on the main thread
    /// - Parameters:
    ///   - error: Optional error to pass to the completion handler
    ///   - completion: The completion handler to call
    private func handleCompletion(_ error: Error?, completion: ((Error?) -> Void)?) {
        guard let completion = completion else { return }
        
        completionQueue.async {
            completion(error)
        }
    }
    
    /// Logs debug messages if debug logging is enabled
    /// - Parameter message: The message to log
    private func debugLog(_ message: String) {
        if debugLoggingEnabled {
            print("[PostlogAnalytics] \(message)")
        }
    }
}

/// Errors that can occur during analytics operations
public enum PostlogError: Error, Equatable {
    /// The analytics client has not been initialized
    case notInitialized
    
    /// The provided properties contain invalid value types
    case invalidProperties
    
    /// The URL is invalid
    case invalidURL
    
    /// JSON serialization failed
    case serializationFailed
    
    /// The response is invalid
    case invalidResponse
    
    /// The request failed with the given status code
    case requestFailed(statusCode: Int)
    
    /// Implement Equatable conformance
    public static func == (lhs: PostlogError, rhs: PostlogError) -> Bool {
        switch (lhs, rhs) {
        case (.notInitialized, .notInitialized),
             (.invalidProperties, .invalidProperties),
             (.invalidURL, .invalidURL),
             (.serializationFailed, .serializationFailed),
             (.invalidResponse, .invalidResponse):
            return true
        case (.requestFailed(let lhsCode), .requestFailed(let rhsCode)):
            return lhsCode == rhsCode
        default:
            return false
        }
    }
}
