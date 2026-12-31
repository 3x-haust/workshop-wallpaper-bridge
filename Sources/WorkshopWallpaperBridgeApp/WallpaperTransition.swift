import Foundation

/// How one wallpaper of a playlist gives way to the next.
enum WallpaperTransition: String, Codable, CaseIterable {
    case noneSteady, none, random, fade, fadeThroughBlack, mosaic, diffuse, slideHorizontal, slideVertical, fadeHorizontal, fadeVertical
    case clouds, burntPaper, circle, zipper, door, lines, wipe, zoom, swirl, drops, pixelate, bricks, paint, blackHole, crt
    case glass, bullet, ice, boiling

    /// Both change at once: a wallpaper only takes its place once its first picture is there, so neither flashes.
    var isInstant: Bool { self == .none || self == .noneSteady }

    var resolved: WallpaperTransition {
        self == .random ? Self.allCases.filter { !$0.isInstant && $0 != .random }.randomElement()! : self
    }
}
