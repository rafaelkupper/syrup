import AppKit
import Foundation

/// Audio cues played for recording start/stop and successful completion.
enum FeedbackSound: Equatable, Sendable {
    case recordingStarted
    case recordingStopped
    case success(SuccessSound)

    var systemSoundName: String {
        switch self {
        case .recordingStarted: "Morse"
        case .recordingStopped: "Purr"
        case .success(let sound): sound.systemSoundName
        }
    }
}

@MainActor
protocol SystemSound: AnyObject {
    var volume: Float { get set }
    @discardableResult func stop() -> Bool
    @discardableResult func play() -> Bool
}

extension NSSound: SystemSound {}

@MainActor
struct SoundPlayer {
    var load: @MainActor (String) -> (any SystemSound)? = { name in
        guard let sound = NSSound(named: name) else { return nil }
        return (sound.copy() as? NSSound) ?? sound
    }

    func play(_ sound: FeedbackSound, volume: Double) {
        guard volume > 0, let systemSound = load(sound.systemSoundName) else { return }
        systemSound.stop()
        systemSound.volume = Float(volume)
        _ = systemSound.play()
    }
}

/// Pure gating rules shared by playback and Settings sound controls.
enum SoundGating {
    static func volumeIfEnabled(_ enabled: Bool, volume: Double) -> Double? {
        enabled && volume > 0 ? volume : nil
    }

    static func volumeIsAdjustable(start: Bool, stop: Bool, completion: Bool) -> Bool {
        start || stop || completion
    }
}
