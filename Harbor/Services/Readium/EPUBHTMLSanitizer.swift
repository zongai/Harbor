import Foundation

/// 在资源层剥离可执行内容（E1 安全门槛）。不依赖 Readium，便于单测。
enum EPUBHTMLSanitizer {
    /// 移除 script 元素、事件属性、javascript: 链接
    static func sanitize(_ html: String) -> String {
        var work = html
        // <script>...</script>
        if let re = try? NSRegularExpression(
            pattern: #"<script\b[^>]*>[\s\S]*?</script\s*>"#,
            options: [.caseInsensitive]
        ) {
            work = re.stringByReplacingMatches(
                in: work,
                range: NSRange(location: 0, length: (work as NSString).length),
                withTemplate: ""
            )
        }
        // 自闭合 script
        if let re = try? NSRegularExpression(
            pattern: #"<script\b[^>]*/>"#,
            options: [.caseInsensitive]
        ) {
            work = re.stringByReplacingMatches(
                in: work,
                range: NSRange(location: 0, length: (work as NSString).length),
                withTemplate: ""
            )
        }
        // on* 事件属性
        if let re = try? NSRegularExpression(
            pattern: #"\s+on[a-z]+\s*=\s*(?:\"[^\"]*\"|'[^']*'|[^\s>]+)"#,
            options: [.caseInsensitive]
        ) {
            work = re.stringByReplacingMatches(
                in: work,
                range: NSRange(location: 0, length: (work as NSString).length),
                withTemplate: ""
            )
        }
        // javascript: 链接
        if let re = try? NSRegularExpression(
            pattern: #"(?i)(href|xlink:href|src)\s*=\s*([\"'])\s*javascript:[^\"']*\2"#,
            options: []
        ) {
            work = re.stringByReplacingMatches(
                in: work,
                range: NSRange(location: 0, length: (work as NSString).length),
                withTemplate: "$1=$2#$2"
            )
        }
        return work
    }

    /// CSP：仅允许同源（file/blob）与 Readium 自身，禁止网络脚本与远程子资源
    static var strictContentSecurityPolicy: String {
        "default-src 'none'; img-src file: data: blob:; style-src file: data: 'unsafe-inline'; font-src file: data:; media-src file: data:; script-src 'none'; object-src 'none'; base-uri 'none'; form-action 'none'; frame-ancestors 'none'"
    }

    /// 在文档开始注入 meta CSP（WKUserScript 用）
    static var contentSecurityPolicyScript: String {
        let policy = strictContentSecurityPolicy.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "'", with: "\\'")
        return """
        (function(){
          try {
            var m = document.createElement('meta');
            m.httpEquiv = 'Content-Security-Policy';
            m.content = '\(policy)';
            var h = document.head || document.documentElement;
            if (h) { h.insertBefore(m, h.firstChild); }
          } catch (e) {}
        })();
        """
    }
}
