import Foundation
import XCTest
@testable import WorkshopWallpaperCore

final class LargeDataTests: XCTestCase {
    func testSmallAndLargeDataHoldWhatWasFilledIn() {
        for count in [0, 3, 1 << 20, (1 << 20) + 5] {
            let data = Data.filling(count) { target in
                if count > 0 { target[0] = 7; target[count - 1] = 9 }
            }
            XCTAssertEqual(data.count, count)
            if count > 0 { XCTAssertEqual(data.first, 7); XCTAssertEqual(data.last, 9); XCTAssertEqual(data[1], 0) }
        }
    }

    func testReadingWholeFilesAndRefusingLargerOnes() throws {
        let url = FileManager.default.temporaryDirectory.appending(path: "large-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: url) }
        let content = Data((0..<(1 << 20) + 100).map { UInt8(truncatingIfNeeded: $0 &* 31) })
        try content.write(to: url)
        XCTAssertEqual(try Data.reading(url, maximumBytes: 2 << 20), content)
        XCTAssertThrowsError(try Data.reading(url, maximumBytes: 1 << 20))
    }
}
