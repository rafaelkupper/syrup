import AppKit
import Foundation
import Testing
import UserNotifications
@testable import Syrup

@MainActor
struct SuccessSoundTests {
    @Test
    func everyCaseMapsToAnInstalledSystemSound() {
        let soundsDirectory = URL(filePath: "/System/Library/Sounds", directoryHint: .isDirectory)
        for sound in SuccessSound.allCases {
            #expect(sound.systemSoundName.isEmpty == false)
            #expect(sound.displayName.isEmpty == false)

            let file = soundsDirectory
                .appending(path: sound.systemSoundName)
                .appendingPathExtension("aiff")
            #expect(
                FileManager.default.fileExists(atPath: file.path(percentEncoded: false)),
                "missing system sound for \(sound.rawValue): \(sound.systemSoundName)"
            )
        }
    }

    @Test
    func recordingStartAndStopCuesExistAndAreDisjointFromSuccessSounds() {
        let soundsDirectory = URL(filePath: "/System/Library/Sounds", directoryHint: .isDirectory)
        let successNames = Set(SuccessSound.allCases.map(\.systemSoundName))

        #expect(FeedbackSound.recordingStarted.systemSoundName == "Morse")
        #expect(FeedbackSound.recordingStopped.systemSoundName == "Purr")
        #expect(FeedbackSound.success(.ping).systemSoundName == "Ping")
        #expect(successNames.contains(FeedbackSound.recordingStarted.systemSoundName) == false)
        #expect(successNames.contains(FeedbackSound.recordingStopped.systemSoundName) == false)

        for cue in [FeedbackSound.recordingStarted, .recordingStopped] {
            let file = soundsDirectory
                .appending(path: cue.systemSoundName)
                .appendingPathExtension("aiff")
            #expect(
                FileManager.default.fileExists(atPath: file.path(percentEncoded: false)),
                "missing system sound for \(cue): \(cue.systemSoundName)"
            )
        }
    }

    @Test
    func defaultChimePreservesLegacyGlassSound() {
        #expect(SuccessSound.default == .chime)
        #expect(SuccessSound.chime.systemSoundName == "Glass")
    }

    @Test
    func rawValuesRoundTrip() {
        for sound in SuccessSound.allCases {
            #expect(SuccessSound(rawValue: sound.rawValue) == sound)
        }
    }

    @Test
    func soundPlayerStopsSetsVolumeAndPlaysAndSkipsZeroVolume() {
        var loadedNames: [String] = []
        let spy = SpySystemSound()
        let player = SoundPlayer { name in
            loadedNames.append(name)
            return spy
        }

        player.play(.recordingStarted, volume: 0.0)
        player.play(.recordingStopped, volume: -0.2)
        #expect(loadedNames.isEmpty)
        #expect(spy.events.isEmpty)

        player.play(.recordingStarted, volume: 0.5)
        #expect(loadedNames == ["Morse"])
        #expect(spy.events == ["stop", "volume:0.5", "play"])

        // Missing sound returns silently.
        let missingPlayer = SoundPlayer { _ in nil }
        missingPlayer.play(.recordingStopped, volume: 0.8)

        // Default loader resolves system sound and returns an NSSound copy without playing.
        let first = SoundPlayer().load("Morse") as? NSSound
        let second = SoundPlayer().load("Morse") as? NSSound
        #expect(first != nil)
        #expect(second != nil)
        #expect(first !== second)
        #expect(SoundPlayer().load("NotARealSyrupSoundName") == nil)
    }

    @Test
    func soundGatingTruthTables() {
        #expect(SoundGating.volumeIfEnabled(false, volume: 1.0) == nil)
        #expect(SoundGating.volumeIfEnabled(true, volume: 0.0) == nil)
        #expect(SoundGating.volumeIfEnabled(true, volume: -0.1) == nil)
        #expect(SoundGating.volumeIfEnabled(true, volume: 0.75) == 0.75)

        #expect(SoundGating.volumeIsAdjustable(start: false, stop: false, completion: false) == false)
        #expect(SoundGating.volumeIsAdjustable(start: true, stop: false, completion: false) == true)
        #expect(SoundGating.volumeIsAdjustable(start: false, stop: true, completion: false) == true)
        #expect(SoundGating.volumeIsAdjustable(start: false, stop: false, completion: true) == true)
    }

    @Test
    func appFeedbackDelegatesSoundPlaybackAndControlsNotificationDelegateRegistration() {
        let center = UNUserNotificationCenter.current()
        let previousDelegate = center.delegate
        defer { center.delegate = previousDelegate }

        let spy = SpySystemSound()
        let sentinel = SentinelNotificationDelegate()
        center.delegate = sentinel

        let feedbackWithoutDelegate = AppFeedback(
            soundPlayer: SoundPlayer { _ in spy },
            registerNotificationDelegate: false
        )
        #expect(center.delegate === sentinel)
        feedbackWithoutDelegate.playSound(.recordingStopped, volume: 0.4)
        #expect(spy.events == ["stop", "volume:0.4", "play"])

        let feedbackWithDelegate = AppFeedback()
        #expect(center.delegate === feedbackWithDelegate)
    }
}

@MainActor
private final class SpySystemSound: SystemSound {
    private(set) var events: [String] = []
    var volume: Float = 1.0 {
        didSet { events.append("volume:\(volume)") }
    }

    @discardableResult
    func stop() -> Bool {
        events.append("stop")
        return true
    }

    @discardableResult
    func play() -> Bool {
        events.append("play")
        return true
    }
}

private final class SentinelNotificationDelegate: NSObject, UNUserNotificationCenterDelegate {}
