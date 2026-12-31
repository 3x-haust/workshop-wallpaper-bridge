import SwiftUI
import WorkshopWallpaperCore

struct LibraryImportSheet: View {
    @ObservedObject var model: AppViewModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        BrowserDialog(title: model.L("library.open.folder"), symbol: .folder, closeLabel: model.L("common.close")) {
            sheetContent
        }
        .frame(width: 600, height: 540)
    }

    private var sheetContent: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 6) {
                TextField(model.L("library.source.placeholder"), text: $model.sourcePath)
                    .onSubmit { if !model.isWorking { model.scanSource() } }
                    .accessibilityLabel(model.L("library.source.title"))
                Button(model.L("library.browse")) { model.chooseFolder() }
                    .buttonStyle(BrowserButtonStyle(height: 28)).disabled(model.isWorking)
                Button(model.L("library.scan")) { model.scanSource() }
                    .buttonStyle(BrowserButtonStyle(kind: .primary, height: 28)).disabled(model.isWorking)
                HelpPopoverButton(title: model.L("library.import.help.title"), message: model.L("library.import.help.body"))
            }
            HStack {
                Text("\(model.L("library.scanned.empty")) (\(model.scannedAssets.count))")
                    .font(.browser(14))
                Spacer()
                BrowserDropdown(
                    title: model.L("library.sort.title"), selection: $model.scannedSortOrder,
                    options: ScannedAssetSortOrder.allCases.map { ($0, model.L("library.sort.\($0.rawValue)")) }
                )
                .frame(width: 170)
            }
            List(selection: Binding(
                get: { model.selectedScannedAssetIds },
                set: { model.selectScannedAssets($0) }
            )) {
                ForEach(model.scannedAssets) { asset in
                    HStack(spacing: 10) {
                        BrowserThumbnail(url: libraryThumbnailURL(for: asset), contentMode: .fit)
                            .frame(width: 64, height: 44).clipped()
                        VStack(alignment: .leading, spacing: 4) {
                            Text(asset.title).font(.browser(14)).lineLimit(1)
                            Text("\(model.L("library.kind.\(asset.kind.rawValue)")) · \(model.L("library.support.\(asset.supportStatus.rawValue)"))")
                                .font(.browser(12.6)).foregroundStyle(BrowserPalette.secondary)
                        }
                        Spacer(minLength: 4)
                        if model.isNewScannedAsset(asset) {
                            Text(model.L("library.new.badge"))
                                .font(.caption2.weight(.bold)).foregroundStyle(BrowserPalette.accent)
                        }
                    }
                    .padding(.vertical, 3)
                    .tag(asset.id)
                    .listRowBackground(
                        model.selectedScannedAssetIds.contains(asset.id) ? BrowserPalette.raised : Color.clear
                    )
                }
            }
            .scrollContentBackground(.hidden)
            .background(BrowserPalette.field.opacity(0.6))
            .overlay { Rectangle().strokeBorder(BrowserPalette.border) }
            .overlay {
                if model.scannedAssets.isEmpty {
                    Text(model.L("library.import.local.help"))
                        .font(.browser(14)).foregroundStyle(BrowserPalette.secondary)
                        .multilineTextAlignment(.center).padding(24)
                }
            }
            if let selected = model.selectedScannedAsset {
                HStack(spacing: 12) {
                    BrowserThumbnail(url: libraryThumbnailURL(for: selected), contentMode: .fit)
                        .frame(width: 80, height: 48).clipped()
                    VStack(alignment: .leading, spacing: 4) {
                        Text(selected.title).font(.browser(14)).lineLimit(1)
                        if let reason = model.unplayableReason(for: selected) {
                            Text(reason).font(.browser(12.6)).foregroundStyle(BrowserPalette.secondary).lineLimit(2)
                        }
                    }
                    Spacer(minLength: 0)
                }
            }
            HStack(spacing: 12) {
                if let progress = model.importProgress {
                    ProgressView(value: progress.fraction).frame(width: 90)
                } else if model.isWorking {
                    ProgressView().controlSize(.small)
                }
                Text(model.status).font(.browser(12.6)).foregroundStyle(BrowserPalette.secondary).lineLimit(2)
                Spacer(minLength: 0)
                Button(importTitle) { model.importSelected() }
                    .buttonStyle(BrowserButtonStyle(kind: .primary, height: 28))
                    .disabled(model.selectedScannedAssetIds.isEmpty || model.isWorking)
            }
        }
    }

    private var importTitle: String {
        model.selectedScannedAssetCount > 1
            ? "\(model.L("library.import")) (\(model.selectedScannedAssetCount))"
            : model.L("library.import")
    }
}
