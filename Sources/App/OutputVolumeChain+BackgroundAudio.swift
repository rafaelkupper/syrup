import Foundation

extension OutputVolumeChain {
    func begin(_ mode: BackgroundAudioMode) {
        switch mode {
        case .keepPlaying:
            break
        case .lower:
            lower()
        case .mute:
            enqueue { try await $0.mute() }
        }
    }
}
