import Foundation
import WorkshopWallpaperCore

/// What the library's filters go by.
struct LibraryFilter: Equatable, Sendable {
    enum Source: String, CaseIterable, Codable, Sendable { case official, workshop, own }

    var tags: Set<String> = []
    var source = Source.workshop
    var isApproved: Bool { tags.contains("Approved") }

    func passes(_ filters: WorkshopSearchFilters) -> Bool {
        filters.includedTags.intersection(WorkshopSearchFilters.Category.miscellaneous.tags).isSubset(of: tags)
            && [WorkshopSearchFilters.Category.type, .ageRating, .genre, .resolution].allSatisfy { category in
                category.tags.contains { tags.contains($0) && filters.isShown($0, in: category) }
            }
    }

    static func load(_ asset: WallpaperAsset) async -> LibraryFilter {
        let directory = URL(filePath: asset.projectDirectory)
        let project = WallpaperProjectFile.object(at: directory)
        let general = project["general"] as? [String: Any] ?? [:]
        let known = WorkshopSearchFilters.allTags
        var tags = Set((project["tags"] as? [String] ?? []).filter(known.contains))
        if tags.isDisjoint(with: WorkshopSearchFilters.Category.genre.tags) { tags.insert("Unspecified") }
        let rating = project["contentrating"] as? String ?? ""
        tags.insert(WorkshopSearchFilters.Category.ageRating.tags.contains(rating) ? rating : "Everyone")
        if project["approved"] as? Bool == true { tags.insert("Approved") }
        if general["supportsaudioprocessing"] as? Bool == true { tags.insert("Audio responsive") }
        if (general["properties"] as? [String: Any] ?? [:]).keys.contains(where: { $0 != "schemecolor" }) { tags.insert("Customizable") }
        switch asset.kind {
        case .scene: tags.insert("Scene")
        case .video, .image: tags.insert("Video")
        case .web: tags.insert("Web")
        case .unknown: tags.insert("Application")
        }
        tags.insert(asset.kind == .web ? "Dynamic resolution" : resolution(await WallpaperFacts.size(of: asset)))
        let source: Source = asset.workshopId.flatMap(UInt64.init) != nil ? .workshop : asset.source == .wallpaperEngineBackup ? .official : .own
        return LibraryFilter(tags: tags, source: source)
    }

    /// The tag Steam's authors would choose for a picture of this size.
    static func resolution(_ size: CGSize?) -> String {
        guard let size, size.width >= 1, size.height >= 1 else { return "Other resolution" }
        let name = "\(Int(size.width)) x \(Int(size.height))"
        if let tag = WorkshopSearchFilters.Category.resolution.tags.first(where: { $0 == name || $0.hasSuffix(" " + name) }) { return tag }
        let ratio = size.width / size.height
        if size.height < 720, size.width < 1280 {
            return ratio < 1 ? "Portrait Standard Definition" : ratio < 2 ? "Standard Definition" : "Ultrawide Standard Definition"
        }
        return "Other resolution"
    }
}
