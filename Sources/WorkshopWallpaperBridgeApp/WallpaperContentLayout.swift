import AVFoundation
import CoreGraphics
import QuartzCore

enum WallpaperDisplayMode: String, CaseIterable, Codable, Identifiable {
    case fill
    case fit
    case center
    case stretch
    case free

    var id: String {
        rawValue
    }

    var title: String {
        switch self {
        case .fit:
            return "Fit"
        case .fill:
            return "Fill"
        case .center:
            return "Center"
        case .stretch:
            return "Stretch"
        case .free:
            return "Free"
        }
    }
}

/// Where the picture sits. `position` chooses the shown part of `fill` and the side `fit` leans to; `center` and `free` move sideways and up and down, `free` also scales.
struct WallpaperPlacement: Equatable {
    var position = 50.0
    var horizontal = 50.0
    var vertical = 50.0
    var zoom = 100.0
    /// The finished picture is turned over sideways afterwards; its place on the screen stays.
    var isFlipped = false

    func isNeutral(for mode: WallpaperDisplayMode) -> Bool {
        switch mode {
        case .fill, .fit: position == 50
        case .center, .free: false
        case .stretch: true
        }
    }
}

enum WallpaperContentLayout {
    static func contentFrame(for windowFrame: CGRect) -> CGRect {
        CGRect(origin: .zero, size: windowFrame.size)
    }

    static func videoGravity(for mode: WallpaperDisplayMode) -> AVLayerVideoGravity {
        switch mode {
        case .fit:
            return .resizeAspect
        case .fill, .free:
            return .resizeAspectFill
        case .center:
            return .resizeAspect
        case .stretch:
            return .resize
        }
    }

    static func imageContentsGravity(for mode: WallpaperDisplayMode) -> CALayerContentsGravity {
        switch mode {
        case .fit:
            return .resizeAspect
        case .fill, .free:
            return .resizeAspectFill
        case .center:
            return .center
        case .stretch:
            return .resize
        }
    }

    /// Where all of the content lies in `bounds` when the chosen part of it fills them.
    static func scaledContentFrame(
        for contentSize: CGSize,
        in bounds: CGRect,
        displayMode: WallpaperDisplayMode,
        placement: WallpaperPlacement = WallpaperPlacement(),
        pixelScale: CGFloat = 1,
        isFilm: Bool = false
    ) -> CGRect {
        guard contentSize.width > 0, contentSize.height > 0, bounds.width > 0, bounds.height > 0 else { return bounds }
        let part = visiblePart(of: contentSize, on: CGSize(width: bounds.width * pixelScale, height: bounds.height * pixelScale),
                               displayMode: displayMode, placement: placement, isFilm: isFilm)
        let x = bounds.width / part.width, y = bounds.height / part.height
        return CGRect(x: bounds.minX - part.minX * x, y: bounds.minY - part.minY * y, width: contentSize.width * x, height: contentSize.height * y)
    }

    /// The part of the content, seen from its lower left corner, that fills a screen of so many pixels. It may reach beyond the content.
    static func visiblePart(of content: CGSize, on screen: CGSize, displayMode: WallpaperDisplayMode, placement: WallpaperPlacement = WallpaperPlacement(),
                            isFilm: Bool = false) -> CGRect {
        guard content.width > 0, content.height > 0, screen.width > 0, screen.height > 0 else { return CGRect(origin: .zero, size: content) }
        var left = 0.0, right = 0.0, bottom = 0.0, top = 0.0
        let isWider = content.width / content.height > screen.width / screen.height, position = placement.position / 100
        let spareWidth = content.width - content.height / screen.height * screen.width, spareHeight = content.height - content.width / screen.width * screen.height
        switch displayMode {
        case .fill:
            if isWider { left = (1 - position) * spareWidth; right = position * spareWidth } else { bottom = (1 - position) * spareHeight; top = position * spareHeight }
        case .fit:
            if isWider { bottom = (1 - position) * spareHeight; top = position * spareHeight } else { left = position * spareWidth; right = (1 - position) * spareWidth }
        case .stretch: break
        case .center:
            // One pixel of the content on one of the screen.
            let x = placement.horizontal / 100, y = placement.vertical / 100
            left = x * (content.width - screen.width); right = (1 - x) * (content.width - screen.width)
            bottom = (1 - y) * (content.height - screen.height); top = y * (content.height - screen.height)
        case .free:
            // Starts with one pixel on one, may leave the screen on every side and scales about the chosen place.
            let x = placement.horizontal / 100, y = placement.vertical / 100, scale = max(pow(2 - placement.zoom / 100, 4) - 1, -0.99)
            left = content.width - x * (content.width + screen.width + screen.width * scale)
            right = content.width - (1 - x) * (content.width + screen.width + screen.width * scale)
            bottom = content.height - (1 - y) * (content.height + screen.height + screen.height * scale)
            top = content.height - y * (content.height + screen.height + screen.height * scale)
        }
        if placement.isFlipped { swap(&left, &right) }
        // Films are measured from the top.
        if isFilm, displayMode != .fit { swap(&bottom, &top) }
        return CGRect(x: left, y: bottom, width: max(1e-6, content.width - left - right), height: max(1e-6, content.height - bottom - top))
    }
}
