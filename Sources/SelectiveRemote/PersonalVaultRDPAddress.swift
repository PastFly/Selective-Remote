import Darwin
import Foundation

// Native RDP connects to profile.host. The browser can also store a separate numeric port.
enum PersonalVaultRDPAddress {
    static func applying(port: Int?, to address: String) -> String {
        guard let port, (1...65_535).contains(port), port != 3389 else { return address }
        let host = address.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !host.isEmpty, !host.contains("\0") else { return address }
        if host.hasPrefix("[") && host.hasSuffix("]") {
            guard isIPv6(String(host.dropFirst().dropLast())) else { return address }
        } else if host.contains(":") {
            // Only a bare IPv6 literal may contain colons without already specifying a port.
            guard isIPv6(host) else { return address }
            return "[\(host)]:\(port)"
        }
        return "\(host):\(port)"
    }

    static func explicitPort(in address: String) -> Int? {
        let host = address.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let colon = host.lastIndex(of: ":") else { return nil }
        let name = host[..<colon]
        let suffix = host[host.index(after: colon)...]
        guard !name.isEmpty,
              !name.contains(":") || (name.hasPrefix("[") && name.hasSuffix("]")),
              suffix.allSatisfy({ $0.isASCII && $0.isNumber }),
              let port = Int(suffix), (1...65_535).contains(port)
        else { return nil }
        return port
    }

    private static func isIPv6(_ host: String) -> Bool {
        let parts = host.split(separator: "%", omittingEmptySubsequences: false)
        if parts.count > 1 {
            guard parts.count == 2, !parts[1].isEmpty,
                  parts[1].allSatisfy({ $0.isLetter || $0.isNumber || "._-".contains($0) })
            else { return false }
        }
        var bytes = in6_addr()
        return inet_pton(AF_INET6, String(parts[0]), &bytes) == 1
    }
}
