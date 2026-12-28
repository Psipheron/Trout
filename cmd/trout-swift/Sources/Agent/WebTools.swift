import AppKit
import Foundation

/// Web search + page fetching shared by the conductor and task agents.
///
/// `fetch_page` works directly over HTTPS so it does not depend on the local
/// Flounder server (which may be absent or conflict with a model server on
/// port 8000). Search prefers Flounder when it is actually responding, then
/// falls back to a lightweight DuckDuckGo Lite scrape.
enum WebTools {
    static let userAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/126.0 Safari/537.36"

    enum WebError: LocalizedError {
        case message(String)
        var errorDescription: String? {
            switch self { case .message(let m): return m }
        }
    }

    private static func session(timeout: TimeInterval) -> URLSession {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = timeout
        cfg.timeoutIntervalForResource = timeout + 10
        cfg.httpAdditionalHeaders = [
            "User-Agent": userAgent,
            "Accept": "text/html,application/xhtml+xml,application/json,text/plain;q=0.9,*/*;q=0.8",
            "Accept-Language": "en-US,en;q=0.9",
        ]
        return URLSession(configuration: cfg)
    }

    static func normalizeURL(_ raw: String) -> URL? {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty else { return nil }
        s = s.trimmingCharacters(in: CharacterSet(charactersIn: "<>\"'"))
        if !s.lowercased().hasPrefix("http://") && !s.lowercased().hasPrefix("https://") {
            s = "https://" + s
        }
        guard let url = URL(string: s), let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https", url.host != nil else { return nil }
        return url
    }

    // MARK: - Fetch page

    static func fetchPage(urlString: String, query: String = "") async throws -> String {
        guard let url = normalizeURL(urlString) else {
            throw WebError.message("invalid URL: \(urlString)")
        }
        let req = URLRequest(url: url)
        let (data, response) = try await session(timeout: 20).data(for: req)
        guard let http = response as? HTTPURLResponse else {
            throw WebError.message("no response from \(url.host ?? urlString)")
        }
        guard (200..<300).contains(http.statusCode) else {
            throw WebError.message("fetch_page: HTTP \(http.statusCode) for \(url.absoluteString)")
        }
        let finalURL = http.url?.absoluteString ?? url.absoluteString
        let mime = (http.mimeType ?? "").lowercased()
        let encodingName = http.textEncodingName ?? ""
        let bytes = data.prefix(6_000_000)
        guard bytes.count < 6_000_000 else {
            throw WebError.message("fetch_page: page is too large")
        }

        var text: String
        var title = ""
        let looksHTML = mime.contains("html") || mime.contains("xml")
            || (mime.isEmpty && String(decoding: data.prefix(512), as: UTF8.self).lowercased().contains("<html"))
        if looksHTML {
            let html = decodeText(Data(bytes), encodingName: encodingName)
            title = extractTitle(html)
            text = htmlToText(html)
        } else if mime.contains("json") {
            if let obj = try? JSONSerialization.jsonObject(with: data),
               let pretty = try? JSONSerialization.data(withJSONObject: obj, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]),
               let s = String(data: pretty, encoding: .utf8) {
                text = s
            } else {
                text = decodeText(Data(bytes), encodingName: encodingName)
            }
        } else if mime.contains("image") || mime.contains("audio") || mime.contains("video") || mime.contains("pdf") || mime.contains("octet-stream") {
            throw WebError.message("fetch_page: \(url.host ?? urlString) returned \(mime.isEmpty ? "binary" : mime) content, which cannot be read as text")
        } else {
            text = decodeText(Data(bytes), encodingName: encodingName)
        }

        text = cleanWhitespace(text)
        if text.isEmpty {
            text = "(the page had no readable text content)"
        }
        if !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            text = filterByQuery(text, query: query)
        }
        if text.count > 7000 {
            text = String(text.prefix(7000)) + "\n… (page truncated)"
        }
        let header = "Page: \(title.isEmpty ? (url.host ?? url.absoluteString) : title)\nURL: \(finalURL)\n\n"
        return header + text
    }

    private static func decodeText(_ data: Data, encodingName: String) -> String {
        if let s = String(data: data, encoding: .utf8) { return s }
        let cfEnc = CFStringConvertIANACharSetNameToEncoding(encodingName as CFString)
        if cfEnc != kCFStringEncodingInvalidId {
            let enc = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(cfEnc))
            if let s = String(data: data, encoding: enc) { return s }
        }
        if let s = String(data: data, encoding: .isoLatin1) { return s }
        return String(decoding: data, as: UTF8.self)
    }

    private static func extractTitle(_ html: String) -> String {
        guard let regex = try? NSRegularExpression(pattern: "(?is)<title[^>]*>(.*?)</title>") else { return "" }
        let ns = html as NSString
        guard let m = regex.firstMatch(in: html, range: NSRange(location: 0, length: ns.length)) else { return "" }
        return cleanWhitespace(decodeEntities(ns.substring(with: m.range(at: 1)))).replacingOccurrences(of: "\n", with: " ")
    }

    static func htmlToText(_ raw: String) -> String {
        var html = raw
        func remove(_ pattern: String, _ replacement: String = " ") {
            guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return }
            let range = NSRange(location: 0, length: (html as NSString).length)
            html = regex.stringByReplacingMatches(in: html, range: range, withTemplate: replacement)
        }
        remove("(?is)<!--.*?-->", " ")
        remove("(?is)<head[^>]*>.*?</head>", " ")
        remove("(?is)<script[^>]*>.*?</script>", " ")
        remove("(?is)<style[^>]*>.*?</style>", " ")
        remove("(?is)<noscript[^>]*>.*?</noscript>", " ")
        remove("(?is)<svg[^>]*>.*?</svg>", " ")
        remove("(?is)<template[^>]*>.*?</template>", " ")
        remove("(?is)<br\\s*/?>", "\n")
        remove("(?is)</(p|div|section|article|header|footer|main|aside|li|ul|ol|tr|table|h[1-6]|blockquote|pre|figure|figcaption)>", "\n")
        remove("(?is)<li[^>]*>", "\n• ")
        remove("(?is)<h[1-6][^>]*>", "\n")
        remove("(?is)<[^>]+>", " ")
        html = decodeEntities(html)
        return html
    }

    private static func decodeEntities(_ s: String) -> String {
        var out = s
        let named: [(String, String)] = [
            ("&nbsp;", " "), ("&amp;", "&"), ("&lt;", "<"), ("&gt;", ">"),
            ("&quot;", "\""), ("&#39;", "'"), ("&apos;", "'"), ("&mdash;", "—"),
            ("&ndash;", "–"), ("&hellip;", "…"), ("&rsquo;", "’"), ("&lsquo;", "‘"),
            ("&ldquo;", "“"), ("&rdquo;", "”"), ("&copy;", "©"), ("&trade;", "™"),
            ("&bull;", "•"), ("&middot;", "·"), ("&raquo;", "»"), ("&laquo;", "«"),
        ]
        for (entity, value) in named { out = out.replacingOccurrences(of: entity, with: value) }
        if let regex = try? NSRegularExpression(pattern: "&#(x?)([0-9a-fA-F]+);") {
            let ns = out as NSString
            let matches = regex.matches(in: out, range: NSRange(location: 0, length: ns.length))
            for m in matches.reversed() {
                let hex = ns.substring(with: m.range(at: 1)) == "x"
                let digits = ns.substring(with: m.range(at: 2))
                let value = UInt32(digits, radix: hex ? 16 : 10)
                if let value, let scalar = UnicodeScalar(value) {
                    let nsOut = out as NSString
                    out = nsOut.replacingCharacters(in: m.range, with: String(scalar))
                }
            }
        }
        return out
    }

    private static func cleanWhitespace(_ text: String) -> String {
        var lines: [String] = []
        for rawLine in text.replacingOccurrences(of: "\r", with: "\n").components(separatedBy: "\n") {
            let line = rawLine.replacingOccurrences(of: "[ \\t\\u{00A0}]+", with: " ", options: .regularExpression)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if line.isEmpty {
                if lines.last?.isEmpty == false { lines.append("") }
            } else {
                lines.append(line)
            }
        }
        while lines.first?.isEmpty == true { lines.removeFirst() }
        while lines.last?.isEmpty == true { lines.removeLast() }
        return lines.joined(separator: "\n")
    }

    private static func filterByQuery(_ text: String, query: String) -> String {
        let terms = query.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init).filter { $0.count > 2 }
        guard !terms.isEmpty else { return text }
        let lines = text.components(separatedBy: "\n")
        var picked = Set<Int>()
        for (i, line) in lines.enumerated() {
            let lower = line.lowercased()
            if terms.contains(where: { lower.contains($0) }) {
                picked.insert(i)
                if i > 0 { picked.insert(i - 1) }
                if i + 1 < lines.count { picked.insert(i + 1) }
            }
        }
        if picked.isEmpty { return text }
        let selected = picked.sorted().prefix(40).map { lines[$0] }.joined(separator: "\n")
        return selected.count > 6000 ? String(selected.prefix(6000)) + "\n… (matches truncated)" : selected
    }

    // MARK: - Search

    static func search(query: String) async throws -> String {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { throw WebError.message("query is required") }

        // 1. Prefer Flounder when it is really serving web search on :8000.
        if let encoded = q.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed),
           let url = URL(string: "http://localhost:8000/search/web?format=llm&q=\(encoded)") {
            var req = URLRequest(url: url)
            req.timeoutInterval = 10
            if let (data, response) = try? await session(timeout: 10).data(for: req),
               let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) {
                let body = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
                let looksLikeError = body.hasPrefix("{\"detail\"") || body.hasPrefix("{\"error\"") || body.isEmpty
                if !looksLikeError && body.count > 20 {
                    return String(body.prefix(6000))
                }
            }
        }

        // 2. Fallback: DuckDuckGo Lite HTML.
        guard let encoded = q.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed),
              let url = URL(string: "https://lite.duckduckgo.com/lite/?q=\(encoded)") else {
            throw WebError.message("could not encode query")
        }
        let (data, response) = try await session(timeout: 15).data(for: URLRequest(url: url))
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw WebError.message("web search failed: search provider unavailable")
        }
        let html = String(decoding: data, as: UTF8.self)
        let results = parseDuckDuckGoLite(html)
        if results.isEmpty {
            throw WebError.message("web search returned no results (Flounder is not reachable on localhost:8000 and DuckDuckGo returned no parseable results)")
        }
        return results.enumerated().map { i, r in
            "\(i + 1). \(r.title)\n   \(r.url)\n   \(r.snippet)"
        }.joined(separator: "\n")
    }

    private struct SearchResult { let title: String; let url: String; let snippet: String }

    private static func parseDuckDuckGoLite(_ html: String) -> [SearchResult] {
        var out: [SearchResult] = []
        let pattern = "(?is)<a[^>]*class=['\"]result-link['\"][^>]*>(.*?)</a>"
        // Links and snippets appear in separate table rows; pair them by index.
        let linkRegex = try? NSRegularExpression(pattern: "(?is)<a[^>]*href=['\"]([^'\"]+)['\"][^>]*class=['\"]result-link['\"][^>]*>(.*?)</a>|<a[^>]*class=['\"]result-link['\"][^>]*href=['\"]([^'\"]+)['\"][^>]*>(.*?)</a>")
        let snippetRegex = try? NSRegularExpression(pattern: "(?is)<td[^>]*class=['\"]result-snippet['\"][^>]*>(.*?)</td>")
        let ns = html as NSString
        let full = NSRange(location: 0, length: ns.length)
        var links: [(String, String)] = []
        if let linkRegex {
            for m in linkRegex.matches(in: html, range: full) {
                let href = m.range(at: 1).location != NSNotFound ? ns.substring(with: m.range(at: 1)) : ns.substring(with: m.range(at: 3))
                let titleRaw = m.range(at: 2).location != NSNotFound ? ns.substring(with: m.range(at: 2)) : ns.substring(with: m.range(at: 4))
                let title = cleanWhitespace(decodeEntities(htmlToText(titleRaw))).replacingOccurrences(of: "\n", with: " ")
                if let url = cleanDDGURL(href), !title.isEmpty { links.append((title, url)) }
            }
        }
        var snippets: [String] = []
        if let snippetRegex {
            for m in snippetRegex.matches(in: html, range: full) {
                let s = cleanWhitespace(decodeEntities(htmlToText(ns.substring(with: m.range(at: 1)))))
                    .replacingOccurrences(of: "\n", with: " ")
                snippets.append(s)
            }
        }
        _ = pattern
        for (i, link) in links.prefix(8).enumerated() {
            let snippet = i < snippets.count ? snippets[i] : ""
            out.append(SearchResult(title: link.0, url: link.1, snippet: snippet))
        }
        return out
    }

    private static func cleanDDGURL(_ href: String) -> String? {
        let decoded = decodeEntities(href)
        if let comps = URLComponents(string: decoded), let uddg = comps.queryItems?.first(where: { $0.name == "uddg" })?.value {
            return uddg
        }
        if decoded.hasPrefix("http://") || decoded.hasPrefix("https://") { return decoded }
        if decoded.hasPrefix("//") { return "https:" + decoded }
        return nil
    }
}
