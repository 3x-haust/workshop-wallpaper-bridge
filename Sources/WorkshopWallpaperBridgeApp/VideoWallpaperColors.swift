import AVFoundation

/// macOS brightens ordinary videos on their way to the screen. The original shows their colors as they are,
/// so the wallpaper says that they were made for an sRGB display. The file stays as it is.
enum VideoWallpaperColors {
    static func asset(url: URL) async -> AVAsset {
        let source = AVURLAsset(url: url)
        return (try? await composition(of: source)) ?? source
    }

    private static func composition(of source: AVAsset) async throws -> AVAsset? {
        let composition = AVMutableComposition()
        var isChanged = false
        for track in try await source.load(.tracks) where [.video, .audio].contains(track.mediaType) {
            let (range, transform, descriptions) = try await track.load(.timeRange, .preferredTransform, .formatDescriptions)
            guard let copy = composition.addMutableTrack(withMediaType: track.mediaType, preferredTrackID: track.trackID) else { return nil }
            try copy.insertTimeRange(range, of: track, at: range.start)
            guard track.mediaType == .video else { continue }
            copy.preferredTransform = transform
            for description in descriptions {
                guard let corrected = corrected(description) else { continue }
                copy.replaceFormatDescription(description, with: corrected)
                isChanged = true
            }
        }
        return isChanged ? composition.copy() as? AVAsset : nil
    }

    /// Nothing for videos with a wider range of brightness, which macOS has to convert.
    static func corrected(_ description: CMFormatDescription) -> CMFormatDescription? {
        var extensions = CMFormatDescriptionGetExtensions(description) as? [CFString: Any] ?? [:]
        let transfer = extensions[kCMFormatDescriptionExtension_TransferFunction] as? String
        let ordinary = [kCMFormatDescriptionTransferFunction_ITU_R_709_2, kCMFormatDescriptionTransferFunction_SMPTE_240M_1995].map { $0 as String }
        guard transfer.map(ordinary.contains) ?? true else { return nil }
        let size = CMVideoFormatDescriptionGetDimensions(description)
        extensions[kCMFormatDescriptionExtension_TransferFunction] = kCMFormatDescriptionTransferFunction_sRGB
        if extensions[kCMFormatDescriptionExtension_ColorPrimaries] == nil {
            extensions[kCMFormatDescriptionExtension_ColorPrimaries] = kCMFormatDescriptionColorPrimaries_ITU_R_709_2
        }
        if extensions[kCMFormatDescriptionExtension_YCbCrMatrix] == nil {
            extensions[kCMFormatDescriptionExtension_YCbCrMatrix] = size.height < 720
                ? kCMFormatDescriptionYCbCrMatrix_ITU_R_601_4 : kCMFormatDescriptionYCbCrMatrix_ITU_R_709_2
        }
        var result: CMFormatDescription?
        CMVideoFormatDescriptionCreate(allocator: nil, codecType: CMFormatDescriptionGetMediaSubType(description), width: size.width, height: size.height,
                                       extensions: extensions as CFDictionary, formatDescriptionOut: &result)
        return result
    }
}
