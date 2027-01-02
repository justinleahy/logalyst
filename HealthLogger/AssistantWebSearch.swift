import Foundation
import Observation

/// A separate, user-initiated public search. Start from typed terms or a drink lookup
/// the user tapped. Never send a transcript, model output or a value fetched from Health.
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
    private(set) var reviewedFoods: [URL: AssistantWebFood] = [:]
    private let originalDrink: AssistantDrink?
    private let initialQuery: String
    /// A replacement query must not inherit the previous drink's amount or date.
    var drink: AssistantDrink? { submitted == initialQuery ? originalDrink : nil }
    func isReviewing(_ id: UUID) -> Bool {
        guard id == originalDrink?.id else { return false }
        switch state {
        case .review, .loading: return true
        default: return false
        }
    }
    private let search: (String) async throws -> [WebResult]
    private var task: Task<Void, Never>?

    init(query: String, drink: AssistantDrink? = nil, search: @escaping (String) async throws -> [WebResult] = { try await PublicSearch.results(for: $0) }) {
        self.query = query
        initialQuery = query
        originalDrink = drink
        self.search = search
    }

    static func requestedQuery(_ message: String) -> String? {
        let text = message.trimmingCharacters(in: .whitespacesAndNewlines)
        if let lookup = text.wholeMatch(of: #/(?i)(?:(?:could|can|would) you (?:please )?|please )?(?:look up|search for|find)\s+(.+?)\s+(?:online|(?:on|from) the (?:web|internet)|(?:via|using) (?:a )?web search)[?.!]?/#) {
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
                self?.state = .failed("Couldn't load web search results. Check your connection or open the search in your browser.")
            }
        }
    }

    func cancel() {
        task?.cancel()
        task = nil
        reviewedFoods.removeAll()
        state = .dismissed
    }

    func review() {
        cancel()
        submitted = nil
        state = .review
    }

    var results: [WebResult] {
        if case .results(let items) = state { return items }
        return []
    }

    /// Only foods the user reviewed for this exact set of results enter the conversation.
    @discardableResult
    func include(_ food: AssistantWebFood) -> Bool {
        guard results.contains(food.result), food.hasMacros else { return false }
        reviewedFoods[food.result.url] = food
        return true
    }

    /// Editing a food that was already included should never leave its old values in use.
    func updateIfIncluded(_ food: AssistantWebFood) {
        guard reviewedFoods[food.result.url]?.result == food.result else { return }
        reviewedFoods[food.result.url] = food.hasMacros ? food : nil
    }
}

nonisolated struct WebResult: Identifiable, Equatable, Sendable {
    var id: URL { url }
    let url: URL
    let title: String
    var snippet: String
}

/// A search reads just the results page. An additional, explicit action can read the selected
/// result's nutrition markup. Neither request runs scripts, follows redirects or sends cookies.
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

    private static func html(at url: URL, limit: Int) async throws -> String {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.urlCache = nil
        configuration.urlCredentialStorage = nil
        configuration.timeoutIntervalForRequest = 12
        configuration.timeoutIntervalForResource = 18
        let session = URLSession(configuration: configuration, delegate: NoRedirects(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        var request = URLRequest(url: url)
        request.setValue(await FoodDatabase.userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("text/html", forHTTPHeaderField: "Accept")
        let data = try await BoundedDownload.data(for: request, session: session, maxBytes: limit,
                                                  accepts: { $0 == "text/html" })
        try Task.checkCancellation()
        return String(decoding: data, as: UTF8.self)
    }

    @concurrent static func results(for query: String) async throws -> [WebResult] {
        #if DEBUG
        if UserDefaults.standard.bool(forKey: "StubNutritionSearch") {
            if query == "Hard Cider nutrition facts" {
                return [WebResult(url: URL(string: "https://example.org/cider")!, title: "Test Hard Cider",
                                  snippet: "Per 1 bottle (12 fl oz): 170 calories, 0 g protein, 20 g carbs and 0 g fat.")]
            }
            return [WebResult(url: URL(string: "https://example.org/bean-bowl")!, title: "Bean bowl",
                              snippet: "Per 1 bowl: 380 calories, 22 g protein, 55 g carbs, 8 g fat and 440 mg sodium.")]
        }
        #endif
        let html = try await html(at: url(query), limit: 512_000)
        let matches = parse(html)
        if matches.isEmpty, !html.contains("no-results") { throw URLError(.cannotParseResponse) }
        return matches
    }

    /// Called only by the review sheet's Read Page confirmation. No search query, referrer
    /// or Health data is added to the selected URL.
    @concurrent static func nutrition(in result: WebResult) async throws -> WebNutritionFacts {
        let url = result.url
        guard destination(url.absoluteString) == url, url.absoluteString.utf8.count <= 2048 else {
            throw URLError(.badURL)
        }
        let page: String
        #if DEBUG
        if UserDefaults.standard.bool(forKey: "StubNutritionSearch") {
            page = """
            <script type="application/ld+json">{"@type":"Recipe","name":"Bean bowl from page",
            "nutrition":{"@type":"NutritionInformation","servingSize":"100 g","calories":"150 kcal",
            "proteinContent":"7 g","fatContent":"2 g","carbohydrateContent":"26 g"}}</script>
            """
        } else {
            page = try await html(at: url, limit: 2_000_000)
        }
        #else
        page = try await html(at: url, limit: 2_000_000)
        #endif
        guard let facts = WebNutritionFacts.structured(in: page) else { throw URLError(.cannotParseResponse) }
        return facts
    }

    static func destination(_ href: String) -> URL? {
        let link = href.replacingOccurrences(of: "&amp;", with: "&")
        guard let candidate = URLComponents(string: link) else { return nil }
        let url: URL?
        if ["duckduckgo.com", "html.duckduckgo.com"].contains(candidate.host?.lowercased()), candidate.path == "/l/" {
            url = candidate.queryItems?.first(where: { $0.name == "uddg" })?.value.flatMap(URL.init(string:))
        } else { url = candidate.url }
        guard let url, url.isSecureWeb, url.user == nil, url.password == nil, url.port == nil || url.port == 443,
              let host = url.host()?.lowercased(),
              ![".local", ".localhost", ".internal", ".lan", ".home.arpa"].contains(where: host.hasSuffix),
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
