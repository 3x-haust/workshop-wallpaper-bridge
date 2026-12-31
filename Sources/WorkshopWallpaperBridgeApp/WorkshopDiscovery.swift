import Foundation

/// One row of the Discover tab: a ready-made Workshop search.
/// Lists that belong to the signed-in account.
enum WorkshopListing: String, CaseIterable, Sendable {
    case followed, favorites, likes, own, friendFavorites, friendItems

    var titleKey: String { "discover.own.\(rawValue)" }
    var symbol: BrowserSymbol {
        switch self {
        case .followed, .friendItems: .works
        case .favorites, .friendFavorites: .heart
        case .likes: .star
        case .own: .user
        }
    }
    /// Steam sorts some of them itself and lists the others by name.
    var isSort: Bool { [.followed, .friendFavorites, .friendItems].contains(self) }
}

struct WorkshopRow: Identifiable, Equatable, Sendable {
    enum Title: Equatable, Sendable {
        case key(String)
        /// A tag's own name inside "Popular … wallpapers".
        case tag(String)
    }

    enum Content: Equatable {
        case items([WorkshopItem])
        case failed
    }

    let id: String
    let title: Title
    var query = ""
    let sort: String
    let tags: Set<String>

    /// Rows show approved wallpapers only, within the ages the user allows.
    func filters(ages: WorkshopSearchFilters) -> WorkshopSearchFilters {
        var filters = WorkshopSearchFilters()
        let ageTags = Set(WorkshopSearchFilters.Category.ageRating.tags)
        filters.includedTags = ages.includedTags.intersection(ageTags).union(tags).union(["Approved"])
        filters.excludedTags = ages.excludedTags.intersection(ageTags)
        return filters
    }

    static func rows(month: Int = Calendar.current.component(.month, from: Date())) -> [WorkshopRow] {
        let season = switch month {
        case 3...5: "spring"
        case 6...8: "summer"
        case 9...11: "autumn"
        default: "winter"
        }
        return [
            WorkshopRow(id: "approved", title: .key("discover.approved"), sort: "recent", tags: []),
            WorkshopRow(id: "trending", title: .key("discover.trending"), sort: "popular", tags: []),
            WorkshopRow(id: season, title: .key("discover.\(season)"), query: season, sort: "rated", tags: [])
        ] + ["Cyberpunk", "Anime", "Nature", "Pixel art", "Game", "Relaxing", "Sci-Fi", "Vehicle", "Music", "Sports"].map {
            WorkshopRow(id: "tag." + $0, title: .tag($0), sort: "rated", tags: [$0])
        }
    }
}
