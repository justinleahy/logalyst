import Foundation
import Testing
@testable import HealthLogger

@MainActor
struct AssistantWebSearchTests {
    @Test func sendsOnlyReviewedTermsOnce() async throws {
        var sent = [String]()
        let search = AssistantWebSearch(query: "my personal draft") { terms in
            sent.append(terms)
            return []
        }
        #expect(sent.isEmpty)
        search.query = "  USDA oats nutrition  "
        search.submit()
        search.submit()
        for _ in 0..<50 where sent.isEmpty { await Task.yield() }
        #expect(sent == ["USDA oats nutrition"])
        #expect(search.submitted == "USDA oats nutrition")
        guard case .results(let rows) = search.state else { Issue.record("No results state"); return }
        #expect(rows.isEmpty)
        search.review()
        #expect(search.submitted == nil)
        for invalid in [" ", "a\nb", String(repeating: "a", count: 251)] {
            search.query = invalid
            #expect(!search.canSubmit)
            search.submit()
        }
        search.cancel()
        search.query = "this was dismissed"
        search.submit()
        await Task.yield()
        #expect(sent.count == 1)
    }

    @Test func cancelAndRetryRequireReview() async throws {
        let search = AssistantWebSearch(query: "example") { _ in throw URLError(.notConnectedToInternet) }
        search.submit()
        for _ in 0..<50 {
            if case .failed = search.state { break }
            await Task.yield()
        }
        guard case .failed = search.state else { Issue.record("Expected a failure"); return }
        search.review()
        guard case .review = search.state else { Issue.record("Expected review"); return }
        search.submit()
        search.cancel()
        await Task.yield()
        guard case .dismissed = search.state else { Issue.record("Cancellation must win"); return }
    }

    @Test func termsComeOnlyFromAnExplicitRequest() {
        #expect(AssistantWebSearch.requestedQuery("Please search the web for A + B & C") == "A + B & C")
        #expect(AssistantWebSearch.requestedQuery("Can you look up black tea online?") == "black tea")
        #expect(AssistantWebSearch.requestedQuery("Please search for honey on the web") == "honey")
        #expect(AssistantWebSearch.requestedQuery("Look up tofu nutrition via web search") == "tofu nutrition")
        #expect(AssistantWebSearch.requestedQuery("Can you find the macros for rice from the web?") == "the macros for rice")
        #expect(AssistantWebSearch.requestedQuery("web search: oat flakes") == "oat flakes")
        #expect(AssistantWebSearch.requestedQuery("Search the web") == "")
        #expect(AssistantWebSearch.requestedQuery("/web tea") == "tea")
        #expect(AssistantWebSearch.requestedQuery("Look up my breakfast") == nil)
        #expect(AssistantWebSearch.requestedQuery("Find my logs\nsearch the web for tea") == nil)
        #expect(AssistantLookup.context(for: "2 grams", previous: "Search the web for salt") == "2 grams")
        let url = PublicSearch.url("A + B? #x &q=3")
        #expect(url.host() == "html.duckduckgo.com")
        #expect(url.absoluteString.contains("%2B"))
        #expect(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems == [URLQueryItem(name: "q", value: "A + B? #x &q=3")])
    }

    @Test func displaysOnlySanitizedWebLinksAndPlainText() throws {
        let wrapped = "//duckduckgo.com/l/?uddg=https%3A%2F%2Fexample.org%2Foats&amp;rut=abcd"
        var html = """
        <a href="https://ad.example.org/" class="ad">Sponsored</a>
        <a class="result__a" href="\(wrapped)">A &amp; B <b>oats</b></a>
        <a class="result__snippet" href="https://example.org/oats">  <b>Rolled</b>   oats</a>
        <a href="https://example.org/oats" class="result__a">Duplicate</a>
        """
        for invalid in ["file:///etc", "javascript:alert(0)", "http://unsecure.example.org", "https://127.0.0.1",
                        "https://localhost", "https://test.local", "https://host.internal", "https://printer.home.arpa",
                        "https://user@host.org", "https://example.org:83"] {
            html += "<a class=\"result__a\" href=\"\(invalid)\">Skip me</a>"
        }
        for i in 1...6 { html += "<a class=\"result__a\" href=\"https://example.net/\(i)\">Result \(i)</a>" }
        let results = PublicSearch.parse(html)
        #expect(results.map(\.title) == ["A & B oats", "Result 1", "Result 2", "Result 3", "Result 4"])
        #expect(results.first?.snippet == "Rolled oats")
        #expect(results.first?.url.absoluteString == "https://example.org/oats")
        #expect(PublicSearch.parse("<html>unexpected response</html>").isEmpty)
    }

    /// Opt in with TEST_RUNNER_LIVE_ASSISTANT_SEARCH=1. The query is fixed and independent of the store.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["LIVE_ASSISTANT_SEARCH"] == "1"))
    func liveSearch() async throws {
        let results = try await PublicSearch.results(for: "USDA oats nutrition")
        #expect((1...5).contains(results.count))
        #expect(results.allSatisfy { $0.url.scheme == "https" && !$0.title.isEmpty })
        #expect(results.contains { !$0.snippet.isEmpty })
    }
}
