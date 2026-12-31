import AVFoundation
import Foundation

/// Plays one sound of a scene. A sound may name several files; each start takes any of them.
@MainActor
final class SceneEngineVoice: NSObject {
    let sound: SceneEngine.Sound
    /// How it goes on; scripts can change it.
    var mode: SceneEngine.Sound.Mode
    private(set) var player: (any SceneEnginePlaying)?
    /// The file that plays, or played last.
    private(set) var track: Int?
    /// Whether the scene wants it to sound; what the person allows is a separate matter.
    private(set) var isOn: Bool
    private var isAllowed = false, volume: Float = 1
    private var next: Task<Void, Never>?, rest: Task<Void, Never>?
    /// What is left of a pause, and when that was so.
    private var pause = 0.0, since = ContinuousClock.now
    /// Where it is heard from; the falloff is that of when the file began.
    private var hearing: SceneEngineHearing?
    /// How long it takes to fade out and in again with the wallpaper.
    private let fade = 0.5
    /// Called when it falls silent by itself.
    var onEnd: () -> Void = {}

    init?(_ sound: SceneEngine.Sound) {
        guard sound.tracks.contains(where: { (try? AVAudioPlayer(data: $0)) != nil }) else { return nil }
        self.sound = sound
        mode = sound.mode
        isOn = !sound.silent
    }

    var isPlaying: Bool { player?.isPlaying ?? false }

    /// `isResting` tells that the whole wallpaper pauses, not only its sound.
    func obey(_ action: String, isResting: Bool = false) {
        switch action {
        case "play":
            // One that was paused goes on. Otherwise it starts over, except for one that comes and goes by itself.
            if isOn, case .sometimes = mode { return }
            if isOn { drop() }
            isOn = true
            // Nobody hears it now, and later would be too late.
            if player == nil, mode == .once, volume <= 0 || !isAllowed && !isResting { isOn = false; onEnd(); return }
        case "pause": isOn = false
        default: isOn = false; drop()
        }
        apply()
    }

    func update(isAllowed: Bool, volume: Double) {
        let wasAllowed = self.isAllowed, old = self.volume
        self.isAllowed = isAllowed; self.volume = Float(min(1, max(0, volume)))
        if wasAllowed, !isAllowed, isOn, let player, player.isPlaying {
            freeze()
            player.setVolume(0, fadeDuration: fade)
            rest?.cancel()
            rest = Task { [weak self] in
                try? await Task.sleep(for: .seconds(self?.fade ?? 0))
                guard !Task.isCancelled, let self else { return }
                rest = nil
                apply()
            }
            return
        }
        if isAllowed, !wasAllowed, isOn, let player {
            rest?.cancel(); rest = nil
            if !player.isPlaying { player.volume = 0; player.play() }
            player.setVolume(self.volume, fadeDuration: fade)
            return
        }
        if isAllowed, old != self.volume { player?.volume = self.volume }
        if rest == nil { apply() }
    }

    /// Tells where it is now, if it is anywhere.
    func hear(_ place: SceneEngineHearing?) {
        upcoming = place
        guard let place else { return }
        if player == nil { return }
        if hearing == nil { hearing = SceneEngineHearing(place: place.place) } else { hearing!.place = place.place }
        if let player, !(player is SceneEngineSpeaker), let track {
            let speaker = speaker(track, at: player.currentTime), isPlaying = player.isPlaying
            (player as? AVAudioPlayer)?.delegate = nil; player.stop()
            self.player = speaker
            if isPlaying { speaker.play() }
        }
        (player as? SceneEngineSpeaker)?.hear(hearing!)
    }
    /// What the next file takes over.
    private var upcoming: SceneEngineHearing?

    func close() { isOn = false; onEnd = {}; drop() }

    private func apply() {
        guard isOn, isAllowed else {
            player?.pause()
            freeze()
            return
        }
        if let player { if !player.isPlaying { player.play() }; return }
        guard volume > 0 else { freeze(); return }
        guard next == nil else { return }
        guard pause > 0 else { start(); return }
        since = .now
        next = Task { [weak self, pause] in
            try? await Task.sleep(for: .seconds(pause))
            guard !Task.isCancelled, let self else { return }
            next = nil; self.pause = 0
            apply()
        }
    }

    /// A pause does not pass while nothing can be heard.
    private func freeze() {
        guard let next else { return }
        next.cancel(); self.next = nil
        let passed = ContinuousClock.now - since
        pause = max(0.001, pause - Double(passed.components.seconds) - Double(passed.components.attoseconds) * 1e-18)
    }

    private func speaker(_ index: Int, at time: TimeInterval = 0) -> SceneEngineSpeaker {
        let speaker = SceneEngineSpeaker(sound.tracks[index], loops: isEndless, at: time)
        speaker.volume = volume
        speaker.onEnd = { [weak self, weak speaker] in if let self, let speaker, self.player === speaker { self.ended() } }
        return speaker
    }

    private var isEndless: Bool { mode == .forever && sound.tracks.count == 1 }

    private func start() {
        // Any of them, also the one that has just played.
        for index in sound.tracks.indices.shuffled() {
            guard let player = try? AVAudioPlayer(data: sound.tracks[index]) else { continue }
            track = index
            hearing = upcoming
            if let hearing {
                let speaker = speaker(index)
                speaker.hear(hearing)
                self.player = speaker
            } else {
                player.numberOfLoops = isEndless ? -1 : 0
                player.volume = volume
                player.delegate = self
                self.player = player
            }
            self.player?.play()
            return
        }
    }

    private func drop() {
        next?.cancel(); next = nil; pause = 0
        rest?.cancel(); rest = nil
        (player as? AVAudioPlayer)?.delegate = nil; player?.stop(); player = nil
    }

    private func ended() {
        drop()
        switch mode {
        case .once:
            isOn = false
            onEnd()
        case .forever: apply()
        case .sometimes(let range):
            pause = .random(in: range)
            apply()
        }
    }
}

extension SceneEngineVoice: AVAudioPlayerDelegate {
    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        let ended = ObjectIdentifier(player)
        Task { @MainActor [weak self] in
            guard let self, let current = self.player, ObjectIdentifier(current) == ended else { return }
            self.ended()
        }
    }
}
