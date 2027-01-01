import SwiftUI

struct LogView: View {
    enum Selection: Hashable {
        case metric(Metric)
        case tape(BodyPart)
    }

    @Binding var selection: Selection?
    @Environment(HealthStore.self) private var health
    @State private var search = ""
    @State private var askingAssistant = false

    var body: some View {
        // The list beside the entry form on a wide screen, like iPhone Duo's inner display; a stack everywhere else.
        SidebarDetailView(selection: $selection) {
            List {
                if search.isEmpty {
                    Section {
                        ForEach(health.favorites) { row(for: $0) }
                    } header: {
                        Label("Favorites", systemImage: "star")
                    } footer: {
                        if health.favorites.isEmpty {
                            Text("Swipe right on a metric, or touch and hold it, to add it to Favorites.")
                        }
                    }
                    ForEach(MetricCategory.allCases) { category in
                        Section {
                            if category == .body { tapeLink(part: .neck) }
                            ForEach(Metric.metrics(in: category)) { row(for: $0) }
                        } header: {
                            Label(category.title, systemImage: category.systemImage)
                        }
                    }
                } else {
                    if let part = BodyPart.search(search) { tapeLink(part: part) }
                    ForEach(searchResults) { row(for: $0) }
                }
            }
            .overlay {
                if !search.isEmpty && searchResults.isEmpty && BodyPart.search(search) == nil {
                    ContentUnavailableView.search(text: search)
                }
            }
            .searchable(text: $search, prompt: "Search Metrics")
            .navigationTitle("Log Health Data")
            .toolbar {
                // Only where Apple Intelligence can run it.
                if Assistant.isAvailable {
                    ToolbarItem(placement: .primaryAction) {
                        Button("Ask Logalyst", systemImage: "sparkles") { askingAssistant = true }
                    }
                }
            }
            .sheet(isPresented: $askingAssistant) { AssistantView() }
        } detail: { item in
            switch item {
            case .metric(let metric):
                EntryView(metric: metric, onSaved: { selection = nil }).id(metric)
            case .tape(let part):
                TapeMeasurementsView(part: part).id(part)
            }
        } placeholder: {
            ContentUnavailableView("No Metric Selected", systemImage: "plus.circle",
                                   description: Text("Choose a metric to log."))
        }
    }

    private var searchResults: [Metric] {
        Metric.search(search)
    }

    private func tapeLink(part: BodyPart) -> some View {
        SidebarLink(value: .tape(part), selection: $selection) {
            Label {
                VStack(alignment: .leading) {
                    Text("Tape Measurements")
                    Text(search.isEmpty ? "Bluetooth or manual entry" : part.name)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            } icon: {
                Image(systemName: "figure.arms.open")
            }
        }
    }

    private func row(for metric: Metric) -> some View {
        SidebarLink(value: .metric(metric), selection: $selection) {
            Label(metric.name, systemImage: metric.systemImage)
        }
        .favoriteActions(for: metric)
    }
}

extension View {
    /// Swipe and context menu actions to star or unstar a metric.
    func favoriteActions(for metric: Metric) -> some View {
        modifier(FavoriteActions(metric: metric))
    }
}

private struct FavoriteActions: ViewModifier {
    let metric: Metric
    @Environment(HealthStore.self) private var health

    func body(content: Content) -> some View {
        let isFavorite = health.isFavorite(metric)
        let title = isFavorite ? "Unfavorite" : "Favorite"
        let image = isFavorite ? "star.slash" : "star"
        content
            .swipeActions(edge: .leading) {
                Button(title, systemImage: image) { health.toggleFavorite(metric) }
                    .tint(.yellow)
            }
            .contextMenu {
                Button(title, systemImage: image) { health.toggleFavorite(metric) }
            }
    }
}
