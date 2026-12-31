import Foundation
import WorkshopWallpaperCore

/// Deletes for good, so test runs leave nothing in the Trash of whoever runs them.
private struct PermanentTrasher: AssetTrashing {
    func trashItem(at url: URL) throws { try removeItem(at: url) }
    func removeItem(at url: URL) throws { try FileManager.default.removeItem(at: url) }
}

extension LibraryStore {
    init(testRoot root: URL) { self.init(root: root, trasher: PermanentTrasher()) }
}
