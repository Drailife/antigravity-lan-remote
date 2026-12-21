import Foundation
import Network
import Observation

@Observable @MainActor public final class BonjourDiscovery {
    public private(set) var discoveredBridges: [DiscoveredBridge] = []
    public private(set) var isSearching = false
    @ObservationIgnored private var browser: NWBrowser?
    @ObservationIgnored private var pending: [NWEndpoint: NWConnection] = [:]
    @ObservationIgnored private var results: [NWEndpoint: NWBrowser.Result] = [:]
    @ObservationIgnored private var resolved: [NWEndpoint: DiscoveredBridge] = [:]

    public init() {}

    public func start() {
        guard browser == nil else { return }
        let scan = NWBrowser(for: .bonjourWithTXTRecord(type: "_agyremote._tcp", domain: nil), using: .tcp)
        browser = scan
        isSearching = true
        scan.browseResultsChangedHandler = { [weak self, weak scan] results, _ in
            MainActor.assumeIsolated {
                guard let self, let scan, self.browser === scan else { return }
                self.update(results)
            }
        }
        scan.stateUpdateHandler = { [weak self, weak scan] state in
            MainActor.assumeIsolated {
                guard let self, let scan, self.browser === scan else { return }
                if case .failed = state { self.stop() }
            }
        }
        scan.start(queue: .main)
    }

    public func stop() {
        browser?.cancel()
        browser = nil
        for connection in pending.values { connection.cancel() }
        pending.removeAll()
        results.removeAll()
        resolved.removeAll()
        discoveredBridges = []
        isSearching = false
    }

    private func update(_ current: Set<NWBrowser.Result>) {
        let endpoints = Set(current.map(\.endpoint))
        for endpoint in results.keys.filter({ !endpoints.contains($0) }) {
            pending.removeValue(forKey: endpoint)?.cancel()
            results[endpoint] = nil
            resolved[endpoint] = nil
        }
        for result in current where results[result.endpoint] != result {
            let endpoint = result.endpoint
            guard case .service(let name, _, _, _) = endpoint else { continue }
            results[endpoint] = result
            pending[endpoint]?.cancel()
            let connection = NWConnection(to: endpoint, using: .tcp)
            pending[endpoint] = connection
            connection.stateUpdateHandler = { [weak self, weak connection] state in
                MainActor.assumeIsolated {
                    guard let self, let connection, self.pending[endpoint] === connection else { return }
                    switch state {
                    case .ready:
                        if case .hostPort(let host, let port) = connection.currentPath?.remoteEndpoint {
                            var txt: [String: String] = [:]
                            if case .bonjour(let record) = result.metadata { txt = record.dictionary }
                            self.resolved[endpoint] = Self.bridge(name: name, host: host, port: port, txt: txt)
                            self.publish()
                        }
                    case .failed: self.resolved[endpoint] = nil; self.publish()
                    default: return
                    }
                    self.pending[endpoint] = nil
                    connection.cancel()
                }
            }
            connection.start(queue: .main)
        }
        publish()
    }

    static func bridge(name: String, host: NWEndpoint.Host, port: NWEndpoint.Port, txt: [String: String]) -> DiscoveredBridge {
        let address: String
        switch host {
        case let .name(value, _): address = value
        case let .ipv4(ip): address = IPv4Address(ip.rawValue)?.debugDescription ?? ip.debugDescription
        case let .ipv6(ip): address = ip.debugDescription
        @unknown default: address = host.debugDescription
        }
        return .init(id: txt["id"] ?? "\(address):\(port.rawValue)", name: txt["host"] ?? name,
                     host: address, port: Int(port.rawValue), bridgeId: txt["id"], protocolVersion: Int(txt["ver"] ?? "") ?? 1)
    }

    private func publish() {
        var seen: Set<String> = []
        discoveredBridges = resolved.values.sorted { ($0.name, $0.host) < ($1.name, $1.host) }
            .filter { seen.insert($0.id).inserted }
    }
}
