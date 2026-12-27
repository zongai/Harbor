import Foundation
import Darwin

/// 拦截明显危险/内网目标，降低恶意 feed / 正文链接的 SSRF 面
enum NetworkURLPolicy {
    static func isAllowed(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" else {
            return false
        }
        var host = url.host?.lowercased() ?? ""
        while host.hasSuffix(".") { host = String(host.dropLast()) }
        guard !host.isEmpty else { return false }
        if host == "localhost" || host.hasSuffix(".localhost") { return false }
        if host.hasSuffix(".local") { return false }
        if host == "0.0.0.0" { return false }

        // 仅当 host 是 IP 字面量时做地址分类；普通域名一律放行。
        // 这样不会误拒 fc2.com / fdroid.org / fda.gov 等域名（原 hasPrefix("fc")/("fd") 会误拒它们）。
        if let ipv4 = parseIPv4(host) {
            return !isPrivateIPv4(ipv4)
        }
        if isIPv6Literal(host) {
            return !isPrivateIPv6Literal(host)
        }
        return true
    }

    static func validate(_ urlString: String) -> URL? {
        guard let url = URL(string: urlString), isAllowed(url) else { return nil }
        return url
    }

    // MARK: - OPDS（用户主动输入，规则更宽松）

    /// 规范化用户输入并校验：自动补全 https、允许局域网，拒绝空主机
    static func validateOPDS(_ urlString: String) -> URL? {
        guard let url = normalizeUserEnteredURL(urlString) else { return nil }
        return isAllowedOPDS(url) ? url : nil
    }

    static func normalizeUserEnteredURL(_ raw: String) -> URL? {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        // 不可见字符 / BOM / 不间断空格
        let junk: [String] = [
            "\u{200B}", "\u{200C}", "\u{200D}", "\u{FEFF}", "\u{00A0}"
        ]
        for j in junk {
            s = s.replacingOccurrences(of: j, with: j == "\u{00A0}" ? " " : "")
        }
        // 去掉包裹引号
        while s.count >= 2 {
            let pairs: [(Character, Character)] = [
                ("\"", "\""), ("'", "'"), ("“", "”"), ("‘", "’")
            ]
            var stripped = false
            for (a, b) in pairs {
                if s.first == a, s.last == b {
                    s = String(s.dropFirst().dropLast())
                    stripped = true
                    break
                }
            }
            if !stripped { break }
            s = s.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        guard !s.isEmpty else { return nil }

        let lower = s.lowercased()
        // 已写明 http:// 或 https:// 时原样保留（明确允许明文 HTTP）
        if !lower.hasPrefix("http://"), !lower.hasPrefix("https://") {
            // 无 scheme：局域网 / localhost 默认 http，其余默认 https
            let hostPart = s.split(separator: "/", maxSplits: 1).first.map(String.init) ?? s
            let hostOnly = hostPart.split(separator: ":").first.map(String.init)?.lowercased() ?? ""
            if hostOnly == "localhost"
                || hostOnly.hasSuffix(".local")
                || hostOnly.hasSuffix(".lan")
                || looksLikePrivateIPv4Host(hostOnly) {
                s = "http://" + s
            } else {
                s = "https://" + s
            }
        }

        if let components = URLComponents(string: s), let url = components.url,
           url.host?.isEmpty == false {
            return url
        }
        // 空格 → %20 再试
        let spaced = s.replacingOccurrences(of: " ", with: "%20")
        if let components = URLComponents(string: spaced), let url = components.url,
           url.host?.isEmpty == false {
            return url
        }
        return nil
    }

    /// OPDS 允许私有网段（Calibre / 家庭服务器）；仍要求 http(s) + 非空 host
    static func isAllowedOPDS(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" else {
            return false
        }
        guard let host = url.host?.lowercased(), !host.isEmpty else { return false }
        if host == "0.0.0.0" { return false }
        return true
    }

    /// 供 RedirectValidatingDelegate 使用：判断主机是否为私网/危险地址（仅 IP 字面量）
    static func isPrivateHost(_ host: String) -> Bool {
        var h = host.lowercased()
        while h.hasSuffix(".") { h = String(h.dropLast()) }
        if h == "localhost" || h.hasSuffix(".localhost") { return true }
        if h.hasSuffix(".local") { return true }
        if h == "0.0.0.0" { return true }
        if let ipv4 = parseIPv4(h) {
            return isPrivateIPv4(ipv4)
        }
        if isIPv6Literal(h) {
            return isPrivateIPv6Literal(h)
        }
        return false
    }

    // MARK: - Private

    private static func looksLikePrivateIPv4Host(_ host: String) -> Bool {
        if let parts = ipv4Parts(host) {
            return isPrivateIPv4(parts)
        }
        return false
    }

    private static func ipv4Parts(_ host: String) -> [UInt8]? {
        return parseIPv4(host)
    }

    private static func isPrivateIPv4(_ p: [UInt8]) -> Bool {
        guard p.count == 4 else { return false }
        if p[0] == 10 { return true }
        if p[0] == 127 { return true }
        if p[0] == 0 { return true }
        if p[0] == 169 && p[1] == 254 { return true }
        if p[0] == 172 && (16...31).contains(p[1]) { return true }
        if p[0] == 192 && p[1] == 168 { return true }
        if p[0] == 100 && (64...127).contains(p[1]) { return true } // CGNAT
        if p[0] >= 224 { return true } // 多播/保留 224.0.0.0/4
        return false
    }

    /// 解析 IPv4 字面量，返回 4 个八位组；不是 IPv4 则返回 nil。
    /// 支持：点分十进制、单整数（如 2130706433）、十六进制（0x7f000001）、八进制（0177）、少于 4 段（127.1 → 127.0.0.1）
    private static func parseIPv4(_ host: String) -> [UInt8]? {
        let parts = host.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count >= 1, parts.count <= 4 else { return nil }

        var values: [UInt32] = []
        for part in parts {
            let p = part.trimmingCharacters(in: .whitespaces)
            guard !p.isEmpty else { return nil }
            var value: UInt32
            if p.hasPrefix("0x") || p.hasPrefix("0X") {
                guard let v = UInt32(String(p.dropFirst(2)), radix: 16) else { return nil }
                value = v
            } else if p.hasPrefix("0") && p.count > 1 {
                guard let v = UInt32(p, radix: 8) else { return nil }
                value = v
            } else {
                guard let v = UInt32(p) else { return nil }
                value = v
            }
            values.append(value)
        }

        var result: [UInt8] = Array(repeating: 0, count: 4)

        switch values.count {
        case 1:
            // 单整数：32 位 IPv4（如 2130706433 → 127.0.0.1）
            let v = values[0]
            result[0] = UInt8((v >> 24) & 0xFF)
            result[1] = UInt8((v >> 16) & 0xFF)
            result[2] = UInt8((v >> 8) & 0xFF)
            result[3] = UInt8(v & 0xFF)
        case 2:
            guard values[0] <= 255, values[1] <= 0xFFFFFF else { return nil }
            result[0] = UInt8(values[0])
            result[1] = UInt8((values[1] >> 16) & 0xFF)
            result[2] = UInt8((values[1] >> 8) & 0xFF)
            result[3] = UInt8(values[1] & 0xFF)
        case 3:
            guard values[0] <= 255, values[1] <= 255, values[2] <= 0xFFFF else { return nil }
            result[0] = UInt8(values[0])
            result[1] = UInt8(values[1])
            result[2] = UInt8((values[2] >> 8) & 0xFF)
            result[3] = UInt8(values[2] & 0xFF)
        case 4:
            guard values.allSatisfy({ $0 <= 255 }) else { return nil }
            result[0] = UInt8(values[0])
            result[1] = UInt8(values[1])
            result[2] = UInt8(values[2])
            result[3] = UInt8(values[3])
        default:
            return nil
        }

        return result
    }

    /// 是否为 IPv6 字面量（经 inet_pton 验证；去掉 zone id 与方括号）
    private static func isIPv6Literal(_ host: String) -> Bool {
        return parseIPv6Bytes(host) != nil
    }

    /// 去掉 zone id（%en0）与方括号，末尾的点不适用于 IPv6
    private static func normalizeIPv6Host(_ host: String) -> String {
        var h = host.trimmingCharacters(in: .whitespacesAndNewlines)
        h = h.trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        if let pct = h.firstIndex(of: "%") {
            h = String(h[..<pct])
        }
        return h.lowercased()
    }

    /// inet_pton 解析为 16 字节；失败返回 nil
    private static func parseIPv6Bytes(_ host: String) -> [UInt8]? {
        let h = normalizeIPv6Host(host)
        guard h.contains(":") else { return nil }
        var addr = in6_addr()
        let result = h.withCString { inet_pton(AF_INET6, $0, &addr) }
        guard result == 1 else { return nil }
        return withUnsafeBytes(of: addr) { Array($0.prefix(16)) }
    }

    /// IPv6 分类：回环、未指定、链路本地、ULA、多播、IPv4-mapped/compatible、NAT64 内嵌
    private static func isPrivateIPv6Literal(_ host: String) -> Bool {
        guard let bytes = parseIPv6Bytes(host), bytes.count == 16 else {
            // 无法解析的冒号串按危险处理（isIPv6Literal 已要求能解析）
            return true
        }
        // 未指定 ::
        if bytes.allSatisfy({ $0 == 0 }) { return true }
        // 回环 ::1
        if bytes.dropLast().allSatisfy({ $0 == 0 }) && bytes[15] == 1 { return true }
        // 多播 ff00::/8
        if bytes[0] == 0xff { return true }
        // 链路本地 fe80::/10 → 前 10 位 1111111010
        if bytes[0] == 0xfe && (bytes[1] & 0xc0) == 0x80 { return true }
        // ULA fc00::/7
        if (bytes[0] & 0xfe) == 0xfc { return true }
        // IPv4-mapped ::ffff:0:0/96
        if bytes[0..<10].allSatisfy({ $0 == 0 }) && bytes[10] == 0xff && bytes[11] == 0xff {
            return isPrivateIPv4([bytes[12], bytes[13], bytes[14], bytes[15]])
        }
        // IPv4-compatible ::a.b.c.d（已弃用，仍按内嵌 IPv4 判断）
        if bytes[0..<12].allSatisfy({ $0 == 0 }) {
            let v4 = [bytes[12], bytes[13], bytes[14], bytes[15]]
            if !(v4[0] == 0 && v4[1] == 0 && v4[2] == 0 && (v4[3] == 0 || v4[3] == 1)) {
                return isPrivateIPv4(v4)
            }
        }
        // NAT64 well-known prefix 64:ff9b::/96
        if bytes[0] == 0x00 && bytes[1] == 0x64 && bytes[2] == 0xff && bytes[3] == 0x9b
            && bytes[4..<12].allSatisfy({ $0 == 0 }) {
            return isPrivateIPv4([bytes[12], bytes[13], bytes[14], bytes[15]])
        }
        return false
    }


    /// 协议、主机、端口均相同（主机大小写不敏感）
    static func isSameOrigin(_ a: URL, _ b: URL) -> Bool {
        let sa = (a.scheme ?? "").lowercased()
        let sb = (b.scheme ?? "").lowercased()
        guard sa == sb, !sa.isEmpty else { return false }
        let ha = (a.host ?? "").lowercased()
        let hb = (b.host ?? "").lowercased()
        guard ha == hb, !ha.isEmpty else { return false }
        let pa = a.port ?? defaultPort(for: sa)
        let pb = b.port ?? defaultPort(for: sb)
        return pa == pb
    }

    private static func defaultPort(for scheme: String) -> Int {
        switch scheme {
        case "https": return 443
        case "http": return 80
        default: return -1
        }
    }


}
