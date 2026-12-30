import Foundation

/// Reads, saves and restores the answer to "which experiments is this user in".
enum ExperimentStore {
    struct Running {
        let variant: String
        let config: [String: Any]
    }
    
    struct Saved {
        /// "project/user" the answer belongs to.
        var owner = ""
        var running: [String: Running] = [:]
    }
    
    private static let key = "com.postlog.experiments"
    
    static func parse(_ data: Data) -> [String: Running]? {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let list = json["experiments"] as? [[String: Any]] else { return nil }
        var running: [String: Running] = [:]
        for item in list {
            guard let key = item["key"] as? String, let variant = item["variant"] as? String else { continue }
            running[key] = Running(variant: variant, config: item["config"] as? [String: Any] ?? [:])
        }
        return running
    }
    
    static func save(_ saved: Saved, to defaults: UserDefaults) {
        let list = saved.running.map { ["key": $0.key, "variant": $0.value.variant, "config": $0.value.config] as [String: Any] }
        guard let data = try? JSONSerialization.data(withJSONObject: ["owner": saved.owner, "experiments": list]) else { return }
        defaults.set(data, forKey: key)
    }
    
    static func load(from defaults: UserDefaults) -> Saved {
        guard let data = defaults.data(forKey: key),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let owner = json["owner"] as? String, let running = parse(data) else { return Saved() }
        return Saved(owner: owner, running: running)
    }
}

/// Runs its closure the first time only, so a continuation is resumed once.
final class Once {
    private let lock = NSLock()
    private var action: (() -> Void)?
    
    init(_ action: @escaping () -> Void) {
        self.action = action
    }
    
    /// `first` runs before the closure, and only if this call is the one that runs it.
    func run(first: () -> Void = {}) {
        lock.lock()
        let pending = action
        action = nil
        lock.unlock()
        guard let pending = pending else { return }
        first()
        pending()
    }
}
