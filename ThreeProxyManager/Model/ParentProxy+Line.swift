import Foundation

extension ParentProxy {
    /// Parses one proxy line in the shapes providers actually hand out:
    ///
    ///     user:pass@host:port
    ///     host:port:user:pass
    ///     host:port
    ///
    /// each optionally prefixed with a scheme (`socks5://`, `http://`, …).
    ///
    /// A bare `socks5` scheme is read as `socks5+`: plain `socks5` makes the client resolve
    /// host names itself, which sends every lookup around the proxy. Remote resolution is what
    /// this app is for, so it is the default unless the line asks for something else.
    static func parse(_ line: String, defaultKind: Kind = .socks5Plus) -> ParentProxy? {
        var rest = line.trimmed
        guard !rest.isEmpty, !rest.hasPrefix("#") else { return nil }

        var kind = defaultKind
        if let separator = rest.range(of: "://") {
            let scheme = rest[rest.startIndex..<separator.lowerBound].lowercased()
            rest = String(rest[separator.upperBound...])
            switch scheme {
            case "http": kind = .http
            case "connect", "https": kind = .connect
            case "socks4": kind = .socks4
            case "socks4a", "socks4+": kind = .socks4Plus
            case "socks", "socks5", "socks5h", "socks5+": kind = .socks5Plus
            default: return nil
            }
        }
        guard !rest.isEmpty else { return nil }

        var host = ""
        var port = ""
        var username = ""
        var password = ""

        if let at = rest.lastIndex(of: "@") {
            // user:pass@host:port — split on the LAST "@" so a password containing one survives.
            let credentials = String(rest[rest.startIndex..<at])
            let endpoint = String(rest[rest.index(after: at)...])
            let endpointParts = endpoint.split(separator: ":", omittingEmptySubsequences: false)
            guard endpointParts.count == 2 else { return nil }
            host = String(endpointParts[0])
            port = String(endpointParts[1])
            if let colon = credentials.firstIndex(of: ":") {
                username = String(credentials[credentials.startIndex..<colon])
                password = String(credentials[credentials.index(after: colon)...])
            } else {
                username = credentials
            }
        } else {
            let parts = rest.split(separator: ":", omittingEmptySubsequences: false).map(String.init)
            switch parts.count {
            case 2:
                host = parts[0]
                port = parts[1]
            case 4:
                // host:port:user:pass — the other common provider format.
                host = parts[0]
                port = parts[1]
                username = parts[2]
                password = parts[3]
            default:
                return nil
            }
        }

        guard let portNumber = Int(port.trimmed), (1...65_535).contains(portNumber) else { return nil }
        let cleanHost = host.trimmed
        guard !cleanHost.isEmpty, !cleanHost.contains(" ") else { return nil }

        var parent = ParentProxy()
        parent.kind = kind
        parent.host = cleanHost
        parent.port = portNumber
        parent.username = username.trimmed
        parent.password = password
        parent.weight = 1000
        return parent
    }

    /// Parses a pasted block, one proxy per line. Returns what parsed and the lines that did not,
    /// so the UI can show exactly which entries were rejected instead of silently dropping them.
    static func parseList(_ text: String, defaultKind: Kind = .socks5Plus)
    -> (parsed: [ParentProxy], rejected: [String]) {
        var parsed: [ParentProxy] = []
        var rejected: [String] = []
        for rawLine in text.split(whereSeparator: \.isNewline) {
            let line = String(rawLine).trimmed
            guard !line.isEmpty, !line.hasPrefix("#") else { continue }
            if let proxy = parse(line, defaultKind: defaultKind) {
                parsed.append(proxy)
            } else {
                rejected.append(line)
            }
        }
        return (parsed, rejected)
    }

    /// `user:pass@host:port`, the shape this parser accepts back.
    var lineDescription: String {
        let endpoint = "\(host):\(port)"
        guard !username.trimmed.isEmpty else { return endpoint }
        return password.isEmpty ? "\(username)@\(endpoint)" : "\(username):\(password)@\(endpoint)"
    }
}
