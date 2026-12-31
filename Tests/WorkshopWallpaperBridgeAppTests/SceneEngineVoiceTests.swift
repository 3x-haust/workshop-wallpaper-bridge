import AVFoundation
import XCTest
@testable import WorkshopWallpaperBridgeApp

@MainActor
final class SceneEngineVoiceTests: XCTestCase {
    /// Silence of a length, as a small sound file.
    private func silence(_ seconds: Double) -> Data {
        let count = UInt32(8000 * seconds) * 2
        func bytes<Value: FixedWidthInteger>(_ value: Value) -> Data { withUnsafeBytes(of: value.littleEndian) { Data($0) } }
        var data = Data("RIFF".utf8)
        data += bytes(36 + count)
        data += Data("WAVEfmt ".utf8)
        data += bytes(UInt32(16)); data += bytes(UInt16(1)); data += bytes(UInt16(1))
        data += bytes(UInt32(8000)); data += bytes(UInt32(16000)); data += bytes(UInt16(2)); data += bytes(UInt16(16))
        data += Data("data".utf8); data += bytes(count)
        return data + Data(count: Int(count))
    }

    private func voice(_ tracks: [Data], _ mode: SceneEngine.Sound.Mode, silent: Bool = false) throws -> SceneEngineVoice {
        let voice = try XCTUnwrap(SceneEngineVoice(.init(id: 1, tracks: tracks, volume: 1, mode: mode, silent: silent)))
        voice.update(isAllowed: true, volume: 0.0001)
        addTeardownBlock { @MainActor in voice.close() }
        if !silent, !voice.isPlaying { throw XCTSkip("This computer has nothing to play sound with") }
        return voice
    }

    private func wait(_ message: String, _ isDone: () -> Bool) async throws {
        for _ in 0..<200 where !isDone() { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(isDone(), message)
    }

    func testASoundOfSeveralFilesGoesOnWithAnyOfThem() async throws {
        let voice = try voice([silence(0.05), silence(0.05)], .forever)
        for index in [0, 1, 0] { try await wait("file \(index) has its turn") { voice.track == index && voice.isPlaying } }
    }

    func testASingleSoundPlaysOnceEachTimeItIsAsked() async throws {
        let voice = try voice([Data("broken".utf8), silence(0.1)], .once, silent: true)
        var ends = 0
        voice.onEnd = { ends += 1 }
        XCTAssertFalse(voice.isPlaying)
        voice.obey("play")
        guard voice.isPlaying else { throw XCTSkip("This computer has nothing to play sound with") }
        XCTAssertEqual(voice.track, 1)
        try await wait("it ends") { ends == 1 }
        voice.update(isAllowed: true, volume: 0.0001)
        XCTAssertFalse(voice.isPlaying)
        voice.obey("play")
        XCTAssertTrue(voice.isPlaying)
        try await wait("it ends again") { ends == 2 }
    }

    func testASoundThatComesAndGoesPausesInBetween() async throws {
        let voice = try voice([silence(0.05)], .sometimes(0.2...0.2))
        try await wait("a pause") { voice.player == nil }
        XCTAssertTrue(voice.isOn)
        try await wait("the next time") { voice.isPlaying }
        try await wait("a pause") { voice.player == nil }
        voice.update(isAllowed: false, volume: 0.0001)
        try await Task.sleep(for: .milliseconds(350))
        XCTAssertNil(voice.player, "Nothing starts while sound is off")
        voice.update(isAllowed: true, volume: 0.0001)
        XCTAssertNil(voice.player, "What was left of the pause is still to come")
        try await wait("the time after") { voice.isPlaying }
    }

    func testPausedAndCoveredSoundsGoOnWhereTheyWere() async throws {
        let voice = try voice([silence(5)], .forever), player = voice.player
        player?.currentTime = 2
        voice.update(isAllowed: false, volume: 0.0001)
        try await wait("it fades out") { !voice.isPlaying }
        voice.update(isAllowed: true, volume: 0.0001); XCTAssertTrue(voice.isPlaying)
        voice.obey("pause"); XCTAssertFalse(voice.isPlaying)
        voice.obey("play"); XCTAssertTrue(voice.player === player)
        XCTAssertGreaterThan(voice.player?.currentTime ?? 0, 1.5)
        voice.obey("play"); XCTAssertFalse(voice.player === player, "Asked again it starts over")
        voice.obey("stop"); XCTAssertNil(voice.player)
        XCTAssertNil(SceneEngineVoice(.init(id: 1, tracks: [Data("broken".utf8)], volume: 1, mode: .once, silent: false)))
    }

    func testNothingBeginsWhileItCannotBeHeard() async throws {
        let voice = try voice([silence(5)], .forever, silent: true)
        voice.update(isAllowed: true, volume: 0)
        voice.obey("play")
        XCTAssertNil(voice.player)
        voice.update(isAllowed: true, volume: 0.0001)
        guard voice.isPlaying else { throw XCTSkip("This computer has nothing to play sound with") }
        voice.update(isAllowed: true, volume: 0)
        XCTAssertTrue(voice.isPlaying, "One that has begun goes on without being heard")
        let single = try self.voice([silence(5)], .once, silent: true)
        var ends = 0
        single.onEnd = { ends += 1 }
        single.update(isAllowed: true, volume: 0)
        single.obey("play")
        single.update(isAllowed: true, volume: 0.0001)
        XCTAssertNil(single.player, "One that plays once is over by then")
        XCTAssertEqual(ends, 1)
        single.update(isAllowed: false, volume: 0.0001)
        single.obey("play", isResting: true)
        single.update(isAllowed: true, volume: 0.0001)
        XCTAssertTrue(single.isPlaying, "A wallpaper that rests makes up for it")
    }

    func testASoundWithAPlaceIsHeardFromThere() throws {
        let flat = SceneEngineView.flat(CGRect(x: 0, y: 0, width: 1920, height: 1080), about: SIMD2(960, 540)), canvas = SIMD2(1920.0, 1080.0)
        func gains(_ point: SIMD3<Double>, falloff: Double = 1, nearest: Double = 1) -> SIMD2<Double> {
            SceneEngineHearing(place: SceneEngineHearing.place(point, in: flat, canvas: canvas), falloff: falloff, nearest: nearest).gains
        }
        // In the middle both sides are as quiet as they get; from the far right more comes out of the right.
        XCTAssertEqual(gains(SIMD3(960, 540, 0)), SIMD2(0.2, 0.2))
        let right = gains(SIMD3(4960, 540, 0)), left = gains(SIMD3(-3040, 540, 0))
        let side: Double = 0.7071 * 2000 / 4000.0.squared(2000).squareRoot()
        XCTAssertEqual(right.x, 0.2); XCTAssertEqual(right.y, (1 + side) / 2, accuracy: 1e-9)
        XCTAssertEqual(left.x, right.y, accuracy: 1e-12); XCTAssertEqual(left.y, right.x)
        // Only the depth makes it quieter.
        XCTAssertEqual(gains(SIMD3(960, 540, -750)), SIMD2(0.1, 0.1))
        XCTAssertEqual(gains(SIMD3(960, 540, -750), falloff: 3), SIMD2(0.05, 0.05))
        XCTAssertEqual(gains(SIMD3(960, 540, -750), nearest: 2), SIMD2(0.2, 0.2))
        XCTAssertEqual(gains(SIMD3(960, 540, 750)), SIMD2(1, 1), "Right at the ear there are no sides")
        // With depth, distances are those of the scene.
        let deep = SceneEngineView.camera(eye: SIMD3(0, 0, 5), center: .zero, up: SIMD3(0, 1, 0), fieldOfView: 50, aspect: 1, near: 0.1, far: 100)
        XCTAssertEqual(SceneEngineHearing.place(SIMD3(1, 2, 3), in: deep, canvas: nil), SIMD3(1, -2, 2))
        XCTAssertEqual(SceneEngineHearing(place: SIMD3(0, 0, -4)).gains.x, (1 + 0.7071) / 8, accuracy: 1e-9)
        XCTAssertEqual(SceneEngineHearing(place: SIMD3(.nan, 0, 0)).gains, .zero)
    }

    func testAPlacedSoundPlaysPausesAndEnds() async throws {
        let sound = SceneEngine.Sound(id: 1, tracks: [silence(0.2)], volume: 1, mode: .once, silent: true, isPlaced: true)
        let voice = try XCTUnwrap(SceneEngineVoice(sound))
        addTeardownBlock { @MainActor in voice.close() }
        var ends = 0
        voice.onEnd = { ends += 1 }
        voice.hear(SceneEngineHearing(place: SIMD3(1, 0, 0)))
        voice.update(isAllowed: true, volume: 0.0001)
        voice.obey("play")
        XCTAssertTrue(voice.player is SceneEngineSpeaker)
        voice.obey("pause"); XCTAssertFalse(voice.isPlaying)
        try await Task.sleep(for: .milliseconds(400))
        XCTAssertEqual(ends, 0)
        voice.obey("play")
        for _ in 0..<300 where ends == 0 && voice.isPlaying { try await Task.sleep(for: .milliseconds(10)) }
        guard ends > 0 else { throw XCTSkip("This computer has nothing to play sound with") }
        XCTAssertEqual(ends, 1); XCTAssertNil(voice.player)
        let read = try XCTUnwrap(SceneEngineSpeaker.read(silence(0.2)))
        XCTAssertEqual(read.channels, 1); XCTAssertEqual(read.rate, 8000); XCTAssertEqual(read.samples.count, 1600)
        XCTAssertNil(SceneEngineSpeaker.read(Data("broken".utf8)))
    }
}

private extension Double {
    /// The square of this and another number together.
    func squared(_ other: Double) -> Double { self * self + other * other }
}
