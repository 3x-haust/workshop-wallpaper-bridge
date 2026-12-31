import XCTest
@testable import WorkshopWallpaperBridgeApp

final class WallpaperSpectrumAnalyzerTests: XCTestCase {
    private func tone(_ frequency: Double, _ rate: Double, _ strength: Double = 1) -> [Float] {
        (0..<4096).map { Float(strength * sin(2 * .pi * frequency * Double($0) / rate)) }
    }
    private func loudest(_ bands: [Float]) -> Int { bands.indices.max { bands[$0] < bands[$1] }! }

    func testEverySideHasItsOwnToneInItsOwnBand() throws {
        for rate in [44_100.0, 48_000] {
            let analyzer = WallpaperSpectrumAnalyzer(), silence = [Float](repeating: 0, count: 4096)
            let zero = try XCTUnwrap(analyzer.append(left: silence, right: silence, sampleRate: rate))
            XCTAssertEqual(zero.left, Array(repeating: 0, count: 64)); XCTAssertEqual(zero.peak, 0)
            let result = try XCTUnwrap(analyzer.append(left: tone(230, rate), right: silence, sampleRate: rate))
            XCTAssertEqual(loudest(result.left), 9, "Bands are 23 Hz wide at first")
            XCTAssertEqual(result.right, Array(repeating: 0, count: 64)); XCTAssertEqual(result.peak, 1, accuracy: 0.01)
            let high = try XCTUnwrap(analyzer.append(left: tone(6000, rate), right: silence, sampleRate: rate))
            XCTAssertEqual(loudest(high.left), 51, "Then they grow wider")
            XCTAssertGreaterThan(high.left[51], result.left[9] * 4, "Treble counts for more")
        }
    }

    func testAccumulatesShortBuffersAndRejectsNonfiniteSamples() throws {
        let analyzer = WallpaperSpectrumAnalyzer(), samples = [Float](repeating: .nan, count: 960)
        XCTAssertNil(analyzer.append(left: samples, right: samples, sampleRate: 48_000))
        let result = try XCTUnwrap(analyzer.append(left: samples, right: samples, sampleRate: 48_000))
        XCTAssertTrue(result.left.allSatisfy { $0 == 0 })
    }

    func testQuietAndLoudSoundMoveAlikeAfterAWhile() {
        func settled(_ strength: Float) -> WallpaperAudioSpectrum {
            var levels = WallpaperSpectrumLevels(), result = WallpaperAudioSpectrum()
            let sound = WallpaperAudioSpectrum(left: (0..<64).map { $0 < 8 ? strength : 0 }, right: Array(repeating: 0, count: 64), peak: 1)
            for _ in 0..<2000 { result = levels.follow(sound, 1.0 / 60) }
            return result
        }
        XCTAssertEqual(settled(0.05).left[0], 1, accuracy: 0.01); XCTAssertEqual(settled(5).left[0], 1, accuracy: 0.01)
        var levels = WallpaperSpectrumLevels()
        let loud = WallpaperAudioSpectrum(left: Array(repeating: 1, count: 64), right: Array(repeating: 1, count: 64), peak: 1)
        let first = levels.follow(loud, 1.0 / 60).left[0], second = levels.follow(loud, 1.0 / 60).left[0]
        XCTAssertEqual(first, 1.0 / 3, accuracy: 0.001); XCTAssertGreaterThan(second, first)
        XCTAssertEqual(levels.follow(WallpaperAudioSpectrum(), 1.0 / 60).left[0], 0, "Silence is silent at once")
    }
}
