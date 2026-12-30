import Foundation
import Network

/// Where to reach a collaborator: a hostname (`mycomputer.local`) or an IP address, plus a port.
public struct PeerAddress: Hashable, Codable, Sendable, CustomStringConvertible {
    public static let defaultPort: UInt16 = 9999

    public let host: String
    public let port: UInt16

    public init(host: String, port: UInt16) {
        self.host = host
        self.port = port
    }

    /// Accepts `host`, `host:port`, an IPv6 address, or `[IPv6]:port`. Returns nil if it is none of these.
    public init?(_ text: String) {
        var host = text.trimmingCharacters(in: .whitespacesAndNewlines)
        var portText: String?

        if host.hasPrefix("[") {
            guard let end = host.firstIndex(of: "]") else { return nil }
            let rest = host[host.index(after: end)...]
            if !rest.isEmpty {
                guard rest.hasPrefix(":") else { return nil }
                portText = String(rest.dropFirst())
            }
            host = String(host[host.index(after: host.startIndex)..<end])
            guard IPv6Address(host) != nil else { return nil }
        } else if host.filter({ $0 == ":" }).count > 1 {
            guard IPv6Address(host) != nil else { return nil }
        } else {
            if let colon = host.firstIndex(of: ":") {
                portText = String(host[host.index(after: colon)...])
                host = String(host[..<colon])
            }
            if host.hasSuffix(".") { host.removeLast() }
            guard Self.isValidName(host) else { return nil }
        }

        var port = Self.defaultPort
        if let portText {
            guard let value = UInt16(portText), value > 0 else { return nil }
            port = value
        }
        self.init(host: host, port: port)
    }

    private static func isValidName(_ host: String) -> Bool {
        let labels = host.split(separator: ".", omittingEmptySubsequences: false)
        guard host.count <= 253, labels.allSatisfy({ !$0.isEmpty && $0.count <= 63 }) else { return false }
        if labels.allSatisfy({ $0.allSatisfy(\.isNumber) }) {
            // Looks like an IPv4 address, so it has to be a complete one.
            return labels.count == 4 && labels.allSatisfy { UInt8($0) != nil }
        }
        return labels.allSatisfy { label in
            label.allSatisfy { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" }
        }
    }

    /// The port is left out when it is the default.
    public var description: String {
        if port == Self.defaultPort { return host }
        return host.contains(":") ? "[\(host)]:\(port)" : "\(host):\(port)"
    }
}
