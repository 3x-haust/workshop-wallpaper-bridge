import Foundation
import ImageIO

/// Asks macOS what is playing in any app: a browser, a player or a game. Only reads, and only while a wallpaper wants to know.
@MainActor
final class NowPlayingReader {
    struct Report: Sendable {
        var snapshot = WallpaperMediaSnapshot(enabled: true)
        /// Tells songs apart, so a picture stays with its song.
        var key = ""
    }

    var onReport: ((Report) -> Void)?
    /// macOS will not say; other ways have to do.
    var onUnavailable: (() -> Void)?
    private var process: Process?
    /// Tells what an earlier process still says from what this one does.
    private var run = 0
    private var restart: Task<Void, Never>?
    private var failures = 0

    func start() {
        guard process == nil, restart == nil else { return }
        guard let url = Bundle.module.url(forResource: "NowPlaying", withExtension: "js"), let script = try? String(contentsOf: url, encoding: .utf8) else { onUnavailable?(); return }
        let made = Process(), pipe = Pipe(), lines = Lines()
        made.executableURL = URL(filePath: "/usr/bin/osascript")
        made.arguments = ["-l", "JavaScript", "-e", script]
        made.standardInput = FileHandle.nullDevice; made.standardError = FileHandle.nullDevice; made.standardOutput = pipe
        run += 1
        let own = run
        let heard: @MainActor @Sendable (Data) -> Void = { [weak self] line in
            guard let self, self.process != nil, self.run == own else { return }
            self.hear(line)
        }
        let ended: @MainActor @Sendable () -> Void = { [weak self] in
            guard let self, self.process != nil, self.run == own else { return }
            self.process = nil
            self.failed()
        }
        pipe.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            guard !data.isEmpty else { handle.readabilityHandler = nil; return }
            for line in lines.add(data) { Task { @MainActor in heard(line) } }
        }
        made.terminationHandler = { _ in Task { @MainActor in ended() } }
        do { try made.run(); process = made } catch { onUnavailable?() }
    }

    func stop() {
        restart?.cancel(); restart = nil; failures = 0
        let old = process
        process = nil
        old?.terminate()
    }

    private var latest = Report()
    private func hear(_ line: Data) {
        guard let next = Self.report(line, after: latest) else { return giveUp() }
        failures = 0; latest = next
        onReport?(next)
    }
    private func failed() {
        failures += 1
        guard failures < 3 else { return giveUp() }
        restart = Task { [weak self] in
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled, let self else { return }
            self.restart = nil
            self.start()
        }
    }
    private func giveUp() { stop(); onUnavailable?() }

    /// What one line says; nothing if macOS keeps it to itself. The picture comes once and stays until the song changes.
    nonisolated static func report(_ line: Data, after last: Report, at date: Date = Date()) -> Report? {
        guard let said = try? JSONSerialization.jsonObject(with: line) as? [String: Any] else { return last }
        guard said["unavailable"] == nil else { return nil }
        func text(_ name: String) -> String { String((said[name] as? String ?? "").prefix(4096)) }
        func number(_ name: String, _ most: Double) -> Double { let value = said[name] as? Double ?? 0; return value.isFinite ? min(most, max(0, value)) : 0 }
        var next = Report(key: said["key"] as? String ?? "")
        next.snapshot.state = [1, 2].contains(said["state"] as? Int) ? said["state"] as! Int : 0
        next.snapshot.receivedAt = date
        guard next.snapshot.state != 0 else { return next }
        next.snapshot.title = text("title"); next.snapshot.artist = text("artist"); next.snapshot.albumTitle = text("album"); next.snapshot.albumArtist = text("albumArtist")
        // Live broadcasts have no end.
        next.snapshot.duration = number("duration", 604_800)
        next.snapshot.position = number("position", next.snapshot.duration > 0 ? next.snapshot.duration : 604_800)
        if let coded = said["artwork"] as? String, let data = Data(base64Encoded: coded), data.count <= 8 * 1024 * 1024, CGImageSourceCreateWithData(data as CFData, nil).map(CGImageSourceGetCount) ?? 0 > 0 {
            next.snapshot.artwork = data
        } else if next.key == last.key { next.snapshot.artwork = last.snapshot.artwork }
        return next
    }

    /// Joins what arrives into whole lines. Used only from the pipe's own queue.
    private final class Lines: @unchecked Sendable {
        private var rest = Data()
        func add(_ data: Data) -> [Data] {
            rest.append(data)
            var found: [Data] = []
            while let end = rest.firstIndex(of: 10) { found.append(Data(rest[rest.startIndex..<end])); rest = Data(rest[(end + 1)...]) }
            if rest.count > 16 * 1024 * 1024 { rest = Data() }
            return found
        }
    }
}
