import Foundation
import Network

/// Reports whether a network route exists (not internet reachability; captive portals report satisfied).
@MainActor
final class NetworkReachability: ObservableObject {
    /// Starts `true` so dictations do not fail before `NWPathMonitor` delivers its first path.
    @Published private(set) var hasNetworkRoute = true

    private let monitor = NWPathMonitor()
    private let queue = DispatchQueue(label: "com.gafiegarcia.scriber.reachability")

    init() {
        monitor.pathUpdateHandler = { [weak self] path in
            let satisfied = path.status == .satisfied
            Task { @MainActor [weak self] in
                guard let self, self.hasNetworkRoute != satisfied else { return }
                self.hasNetworkRoute = satisfied
            }
        }
        monitor.start(queue: queue)
    }

    deinit {
        monitor.cancel()
    }
}
