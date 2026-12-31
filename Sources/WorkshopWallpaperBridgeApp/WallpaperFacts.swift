import AVFoundation
import ImageIO
import WorkshopWallpaperCore

/// What the details panel says about a wallpaper besides its name.
struct WallpaperFacts: Equatable, Sendable {
    var tags: [String] = []
    var isApproved = false
    var size: CGSize?
    var bytes: Int64 = 0

    static func load(_ asset: WallpaperAsset) async -> WallpaperFacts {
        let directory = URL(filePath: asset.projectDirectory)
        var facts = WallpaperFacts()
        let project = WallpaperProjectFile.object(at: directory)
        let features = await LibraryFilter.load(asset).tags
        let genres = WorkshopSearchFilters.Category.genre.tags.filter { $0 != "Unspecified" && features.contains($0) }
        facts.tags = genres + ["Audio responsive", "Customizable"].filter(features.contains)
            + ((project["contentrating"] as? String).map { [$0] } ?? [])
        facts.isApproved = features.contains("Approved")
        let files = FileManager.default.enumerator(at: directory, includingPropertiesForKeys: [.fileSizeKey, .isRegularFileKey])
        while let file = files?.nextObject() as? URL {
            let values = try? file.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
            if values?.isRegularFile == true { facts.bytes += Int64(values?.fileSize ?? 0) }
        }
        facts.size = await size(of: asset)
        return facts
    }

    static func size(of asset: WallpaperAsset) async -> CGSize? {
        guard let path = asset.entrypoint else { return nil }
        let url = URL(filePath: path)
        switch asset.kind {
        case .scene:
            return (try? SceneRenderPlanBuilder().canvasSize(url: url)).map { CGSize(width: $0.width, height: $0.height) }
        case .video:
            if let track = try? await AVURLAsset(url: url).loadTracks(withMediaType: .video).first,
               let (size, transform) = try? await track.load(.naturalSize, .preferredTransform) {
                let turned = size.applying(transform)
                return CGSize(width: abs(turned.width), height: abs(turned.height))
            }
        case .image:
            if let source = CGImageSourceCreateWithURL(url as CFURL, nil),
               let values = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
               let width = values[kCGImagePropertyPixelWidth] as? Double, let height = values[kCGImagePropertyPixelHeight] as? Double {
                return CGSize(width: width, height: height)
            }
        default: break
        }
        return nil
    }

    var sizeLabel: String? {
        guard let size, size.width >= 1, size.height >= 1 else { return nil }
        let name = [(7680.0, 4320.0, "8K"), (3840, 2160, "4K"), (2560, 1440, "1440p"), (1920, 1080, "1080p"), (1280, 720, "720p")]
            .first { $0.0 == size.width && $0.1 == size.height }?.2
        return "\(Int(size.width)) x \(Int(size.height))" + (name.map { " - \($0)" } ?? "")
    }
}
