import Foundation
import Observation

/// A separate, user-initiated public search. The query is a substring of the current request,
/// never a model-generated string, a transcript, or a value fetched from Health.
@Observable
final class AssistantWebSearch: Identifiable {
    enum State {
        case review, loading, dismissed
        case results([WebResult])
        case failed(String)
    }

    let id = UUID()
    var query: String
    private(set) var state = State.review
    private(set) var submitted: String?
    private let search: (String) async throws -> [WebResult]
    private var task: Task<Void, Never>?

    init(query: String, search: @escaping (String) async throws -> [WebResult] = { try await PublicSearch.results(for: $0) }) {
        self.query = query
        self.search = search
    }

    static func requestedQuery(_ message: String) -> String? {
        let text = message.trimmingCharacters(in: .whitespacesAndNewlines)
        if let lookup = text.wholeMatch(of: #/(?i)(?:(?:could|can|would) you (?:please )?|please )?(?:look up|search for|find)\s+(.+?)\s+(?:online|on the (?:web|internet))[?.!]?/#) {
            return String(lookup.1).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        guard let instruction = text.prefixMatch(of: #/(?i)^(?:(?:could|can|would) you (?:please )?|please )?(?:\/(?:search|web)|(?:do a )?web search|search (?:the )?(?:web|internet|online)|look up online|search duckduckgo)(?:\s+for\b)?(?:\s*:\s*|\s+|$)/#) else {
            return nil
        }
        return text[instruction.range.upperBound...].trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var canSubmit: Bool {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return !text.isEmpty && text.count <= 250 && text.rangeOfCharacter(from: .controlCharacters) == nil
    }

    /// Only the Search button calls this. Retrying uses a new review, and leaving chat cancels the request.
    func submit() {
        guard case .review = state, canSubmit else { return }
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        submitted = text
        state = .loading
        task = Task { [weak self, search] in
            do {
                let results = try await search(text)
                guard !Task.isCancelled else { return }
                self?.state = .results(results)
            } catch {
                guard !Task.isCancelled else { return }
                self?.state = .failed("Couldn't load search results. Check your connection or open DuckDuckGo.")
            }
        }
    }

    func cancel() {
        task?.cancel()
        task = nil
        state = .dismissed
    }

    func review() {
        cancel()
        submitted = nil
        state = .review
    }
}

nonisolated struct WebResult: Identifiable, Equatable, Sendable {
    var id: URL { url }
    let url: URL
    let title: String
    var snippet: String
}

/// Read one lightweight results page. No external scripts, images, linked pages, redirects or
/// cookies. Never feed untrusted snippets back into a model that can choose actions.
nonisolated enum PublicSearch {
    private final class NoRedirects: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }

    static func url(_ query: String, browser: Bool = false) -> URL {
        var parts = URLComponents()
        parts.scheme = "https"
        parts.host = browser ? "duckduckgo.com" : "html.duckduckgo.com"
        parts.path = browser ? "/" : "/html/"
        parts.queryItems = [URLQueryItem(name: "q", value: query)]
        parts.percentEncodedQuery = parts.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        return parts.url!
    }

    @concurrent static func results(for query: String) async throws -> [WebResult] {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.urlCache = nil
        configuration.urlCredentialStorage = nil
        configuration.timeoutIntervalForRequest = 12
        configuration.timeoutIntervalForResource = 18
        let session = URLSession(configuration: configuration, delegate: NoRedirects(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        var request = URLRequest(url: url(query))
        request.setValue(await FoodDatabase.userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("text/html", forHTTPHeaderField: "Accept")
        let data = try await BoundedDownload.data(for: request, session: session, maxBytes: 512_000,
                                                  accepts: { $0 == "text/html" })
        try Task.checkCancellation()
        let html = String(decoding: data, as: UTF8.self)
        let matches = parse(html)
        if matches.isEmpty, !html.contains("no-results") { throw URLError(.cannotParseResponse) }
        return matches
    }

    static func destination(_ href: String) -> URL? {
        let link = href.replacingOccurrences(of: "&amp;", with: "&")
        guard let candidate = URLComponents(string: link) else { return nil }
        let url: URL?
        if ["duckduckgo.com", "html.duckduckgo.com"].contains(candidate.host?.lowercased()), candidate.path == "/l/" {
            url = candidate.queryItems?.first(where: { $0.name == "uddg" })?.value.flatMap(URL.init(string:))
        } else { url = candidate.url }
        guard let url, url.isSecureWeb, url.user == nil, url.password == nil, url.port == nil || url.port == 443,
              let host = url.host()?.lowercased(), !host.hasSuffix(".local"), !host.hasSuffix(".localhost"),
              host.wholeMatch(of: #/(?:[a-z0-9-]+\.)+[a-z]{2,}/#) != nil else { return nil }
        return url
    }

    /// Extract text, not attributed HTML, including when search terms have been highlighted.
    private static func plain(_ raw: Substring, limit: Int) -> String {
        var text = String(raw.prefix(2500)).replacing(#/<[^>]*>/#, with: "")
        for (entity, value) in [("&quot;", "\""), ("&#39;", "'"), ("&#x27;", "'"), ("&nbsp;", " "),
                                ("&lt;", "<"), ("&gt;", ">"), ("&amp;", "&")] {
            text = text.replacingOccurrences(of: entity, with: value)
        }
        let clean = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return String(clean.prefix(limit))
    }

    /// DuckDuckGo's non-JavaScript page is HTML, not a stable API. If the format changes, keep
    /// the explicit browser link available and never fabricate a result.
    static func parse(_ html: String) -> [WebResult] {
        var results: [WebResult] = []
        for anchor in html.components(separatedBy: "<a ").dropFirst() {
            guard let close = anchor.firstIndex(of: ">") else { continue }
            let tag = anchor[..<close]
            let title = tag.contains("class=\"result__a\"")
            let snippet = tag.contains("class=\"result__snippet\"")
            guard title || snippet, let href = tag.firstMatch(of: #/href="([^"]+)"/#),
                  let url = destination(String(href.1)), let end = anchor.range(of: "</a>")?.lowerBound,
                  end > close else { continue }
            let body = anchor[anchor.index(after: close)..<end]
            if title, results.count < 5, !results.contains(where: { $0.url == url }) {
                let label = plain(body, limit: 160)
                if !label.isEmpty { results.append(WebResult(url: url, title: label, snippet: "")) }
            } else if snippet, let index = results.firstIndex(where: { $0.url == url }) {
                results[index].snippet = plain(body, limit: 300)
                if results.count == 5 { break }
            }
        }
        return results
    }
}
