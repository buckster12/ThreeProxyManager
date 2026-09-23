import Foundation

/// Where an upstream's address sits geographically.
///
/// This asks a third party (ipinfo.io) about the proxy's address, which means the addresses of
/// the proxies in this list leave the machine. It is off unless the user turns it on, and the
/// setting says so plainly — an app whose whole point is not leaking traffic should not quietly
/// publish its own proxy list.
struct GeoLookup: Sendable {
    struct Place: Sendable, Equatable {
        var city: String?
        var region: String?
        var country: String?
        var organisation: String?

        /// "Франкфурт, DE" — short enough for a list row.
        var summary: String? {
            let parts = [city, country].compactMap { $0?.trimmed }.filter { !$0.isEmpty }
            return parts.isEmpty ? nil : parts.joined(separator: ", ")
        }

        /// Whose address this is, as far as a free lookup can tell.
        enum Hosting: Sendable, Equatable {
            case unknown
            case datacenter
            case residential

            var displayName: String {
                switch self {
                case .unknown: "—"
                case .datacenter: "датацентр"
                case .residential: "residential?"
                }
            }
        }

        /// Networks whose name in the ASN record gives them away as hosting providers.
        ///
        /// Deliberately a keyword list and not a verdict: telling a datacenter address from a
        /// residential one properly needs a paid feed (ipinfo's privacy detection, IPQS and
        /// the like). What is free here is the ASN description, and for the big providers it
        /// is unambiguous — which covers most proxies that get sold as "residential".
        private static let hostingKeywords = [
            "amazon", "aws", "google", "microsoft", "azure", "oracle", "digitalocean",
            "linode", "akamai", "cloudflare", "ovh", "hetzner", "contabo", "vultr",
            "choopa", "leaseweb", "m247", "datacamp", "scaleway", "upcloud", "netcup",
            "servers.com", "hostinger", "namecheap", "godaddy", "ionos", "1&1",
            "datacenter", "data center", "hosting", "server", "cloud", "vps", "colo",
        ]

        /// Best guess from the ASN description. `.unknown` when there is nothing to go on —
        /// never a confident "residential", because that is exactly what cannot be proven
        /// from an ASN name alone.
        var hosting: Hosting {
            guard let org = organisation?.lowercased(), !org.trimmed.isEmpty else { return .unknown }
            if Self.hostingKeywords.contains(where: org.contains) { return .datacenter }
            return .residential
        }

        /// "AS16276 OVH SAS" → "OVH SAS"; the number is already in the tooltip.
        var providerName: String? {
            guard let org = organisation?.trimmed, !org.isEmpty else { return nil }
            let parts = org.split(separator: " ", maxSplits: 1)
            if parts.count == 2, parts[0].hasPrefix("AS") { return String(parts[1]) }
            return org
        }
    }

    private static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 8
        configuration.httpCookieStorage = nil
        return URLSession(configuration: configuration)
    }()

    /// Resolves a host name to an address, then asks where it is. Returns nil on any failure —
    /// a missing location is a cosmetic gap, never a reason to fail a check.
    static func look(up host: String) async -> (place: Place, address: String)? {
        let trimmed = host.trimmed
        guard !trimmed.isEmpty else { return nil }
        let address = isNumericAddress(trimmed) ? trimmed : (resolve(trimmed) ?? trimmed)

        guard let url = URL(string: "https://ipinfo.io/\(address)/json") else { return nil }
        var request = URLRequest(url: url)
        request.setValue("ThreeProxyManager", forHTTPHeaderField: "User-Agent")
        request.setValue("application/json", forHTTPHeaderField: "Accept")

        guard let (data, response) = try? await session.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200,
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return nil }

        let place = Place(city: json["city"] as? String,
                          region: json["region"] as? String,
                          country: json["country"] as? String,
                          organisation: json["org"] as? String)
        return (place, address)
    }

    /// True for a literal IPv4/IPv6 address, which needs no DNS round trip.
    static func isNumericAddress(_ host: String) -> Bool {
        var v4 = in_addr()
        if inet_pton(AF_INET, host, &v4) == 1 { return true }
        var v6 = in6_addr()
        return inet_pton(AF_INET6, host, &v6) == 1
    }

    /// First address `getaddrinfo` returns for a host name.
    static func resolve(_ host: String) -> String? {
        var hints = addrinfo(ai_flags: 0, ai_family: AF_UNSPEC, ai_socktype: SOCK_STREAM,
                             ai_protocol: 0, ai_addrlen: 0, ai_canonname: nil, ai_addr: nil, ai_next: nil)
        var result: UnsafeMutablePointer<addrinfo>?
        guard getaddrinfo(host, nil, &hints, &result) == 0, let first = result else { return nil }
        defer { freeaddrinfo(result) }

        var buffer = [CChar](repeating: 0, count: Int(NI_MAXHOST))
        guard getnameinfo(first.pointee.ai_addr, socklen_t(first.pointee.ai_addrlen),
                          &buffer, socklen_t(buffer.count), nil, 0, NI_NUMERICHOST) == 0
        else { return nil }
        return String(cString: buffer)
    }
}
