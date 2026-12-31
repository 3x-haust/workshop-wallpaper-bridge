import AppKit
import SwiftUI
import WorkshopWallpaperCore

/// A sharp five-pointed star.
private struct StarShape: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        for corner in 0..<10 {
            let angle = Double(corner) * .pi / 5 - .pi / 2, reach = corner.isMultiple(of: 2) ? 0.525 : 0.2
            let point = CGPoint(x: rect.midX + cos(angle) * reach * rect.width, y: rect.minY + rect.height * 0.55 + sin(angle) * reach * rect.width)
            if corner == 0 { path.move(to: point) } else { path.addLine(to: point) }
        }
        path.closeSubpath()
        return path
    }
}

/// Under a wallpaper's picture: its author, what it is, its tags and its score.
struct InspectorFacts: View {
    @ObservedObject var model: AppViewModel
    let kind: String?
    let size: String?
    let bytes: UInt64?
    let tags: [String]
    let isApproved: Bool
    let about: WorkshopItem?
    /// The library's wallpaper, which can be a favourite.
    var assetID: WallpaperAsset.ID?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let about, let name = about.creatorName, let id = about.creatorID.flatMap(UInt64.init) { author(name, id, about) }
            HStack(spacing: 7) {
                if isApproved { BrowserIcon(.trophy).foregroundStyle(BrowserPalette.approved) }
                let parts = [kind, size, bytes.flatMap { $0 > 0 ? WorkshopInspector.byteCount($0) : nil }].compactMap { $0 }
                ForEach(Array(parts.enumerated()), id: \.offset) { index, part in
                    if index > 0 { Text(verbatim: "·").foregroundStyle(BrowserPalette.dimmed) }
                    Text(part)
                }
            }
            .font(.browser(12.6)).lineLimit(1).padding(.leading, 10).frame(height: 20).padding(.top, about?.creatorName == nil ? 0 : 6.5)
            if !tags.isEmpty {
                BrowserFlowLayout {
                    ForEach(tags, id: \.self) { tag in
                        BrowserChip(text: WorkshopSearchFilters.allTags.contains(tag) ? model.L(WorkshopSearchFilters.localizationKey(for: tag)) : tag)
                    }
                }
                .padding(.leading, 12).padding(.top, 12)
            }
            if about?.score != nil || assetID != nil { rating.frame(minHeight: 26).padding(.top, 17).padding(.bottom, -7) }
        }
    }

    private func author(_ name: String, _ id: UInt64, _ about: WorkshopItem) -> some View {
        HStack(spacing: 9) {
            BrowserThumbnail(url: WorkshopInspector.remotePreview(about.creatorAvatar)).frame(width: 26, height: 26).clipShape(Circle())
            Button { open("https://steamcommunity.com/profiles/\(id)") } label: {
                Text(name).font(.browser(17)).foregroundStyle(BrowserPalette.accent).lineLimit(1)
            }
            .buttonStyle(.plain)
            Spacer(minLength: 4)
            if let count = about.creatorItems {
                Button { open("https://steamcommunity.com/profiles/\(id)/myworkshopfiles/?appid=431960") } label: {
                    HStack(spacing: 4) {
                        BrowserIcon(.user, size: 13).overlay(alignment: .bottomTrailing) {
                            BrowserIcon(.search, size: 8).padding(1).background(BrowserPalette.surface, in: Circle()).offset(x: 5, y: 1)
                        }
                        .padding(.trailing, 4)
                        Text(verbatim: "\(count)").font(.browser(14))
                    }
                    .padding(.horizontal, 9).frame(height: 24).background(BrowserPalette.surface, in: Capsule())
                }
                .buttonStyle(.plain).padding(.trailing, 10)
                .accessibilityLabel(model.L("workshop.browser.creatorItems")).help(model.L("workshop.browser.creatorItems"))
            }
        }
        .padding(.leading, 10).frame(height: 32).padding(.top, -4)
    }

    private var rating: some View {
        HStack(spacing: 0) {
            if let score = about?.score {
                HStack(spacing: 0) {
                    ForEach(1..<6) { star in
                        StarShape().frame(width: 19, height: 18)
                            .foregroundStyle(Double(star) <= (score * 5).rounded(.up) ? BrowserPalette.accent : BrowserPalette.surface)
                            .frame(width: 35)
                    }
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(String(format: model.L("workshop.detail.score"), Int((score * 5).rounded(.up))))
            }
            Spacer(minLength: 0)
            if let assetID {
                let isFavorite = model.favorites.contains(assetID)
                Button { model.toggleFavorite(assetID) } label: {
                    BrowserIcon(.heart).frame(width: 20).foregroundStyle(isFavorite ? BrowserPalette.favorite : BrowserPalette.text)
                }
                .buttonStyle(BrowserButtonStyle()).fixedSize()
                .accessibilityLabel(model.L(isFavorite ? "library.favorite.remove" : "library.favorite.add"))
                .help(model.L(isFavorite ? "library.favorite.remove" : "library.favorite.add"))
            }
        }
    }

    private func open(_ address: String) { URL(string: address).map { _ = NSWorkspace.shared.open($0) } }
}
