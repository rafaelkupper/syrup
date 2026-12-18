import Foundation

/// Energy-based checks on 16 kHz mono samples, shared by the batch speech models.
enum SpeechSegmenter {
    static let sampleRate = 16_000
    static let frameLength = samples(milliseconds: 20)
    static let trimMargin = samples(milliseconds: 250)
    private static let pauseFrames = samples(milliseconds: 300) / frameLength
    private static let rumbleFilterPole: Float = 0.97
    private static let speechRise: Float = 4
    private static let quietestSpeechEnergy: Float = 0.0005 * 0.0005
    private static let shortestSpeechFrames = samples(milliseconds: 100) / frameLength
    private static let targetRMS = 0.15
    private static let quietestRaisedRMS = 0.001
    private static let maxGain = 8.0
    static let peakCeiling = 0.98

    /// Batch models invent short words such as "Yeah." for audio without speech.
    static func containsSpeech(_ samples: [Float]) -> Bool {
        let energies = frameEnergies(samples)
        guard energies.isEmpty == false else { return false }
        let threshold = speechThreshold(energies)
        return energies.count(where: { $0 >= threshold }) >= shortestSpeechFrames
    }

    /// Prepares a batch segment for decoding. When `enhance` is false, returns the raw samples
    /// unchanged after the speech check. When `enhance` is true, gates on the raw signal first,
    /// trims outer silence leaving a 250 ms margin on each side, sanitizes non-finite samples, and
    /// applies a single bounded static gain under the peak ceiling.
    static func samplesForDecode(_ samples: [Float], enhance: Bool) -> [Float]? {
        guard enhance else {
            return containsSpeech(samples) ? samples : nil
        }
        let energies = frameEnergies(samples)
        guard energies.isEmpty == false else { return nil }
        let threshold = speechThreshold(energies)
        let hitIndices = energies.indices.filter { energies[$0] >= threshold }
        guard hitIndices.count >= shortestSpeechFrames else { return nil }

        let start = max(0, hitIndices[0] * frameLength - trimMargin)
        let end = min(samples.count, (hitIndices[hitIndices.count - 1] + 1) * frameLength + trimMargin)
        let slice = samples[start..<end]

        let meanEnergy = hitIndices.reduce(0.0) { $0 + Double(energies[$1]) } / Double(hitIndices.count)
        let speechRMS = meanEnergy.squareRoot()
        var peak = 0.0
        for sample in slice {
            peak = max(peak, abs(Double(finite(sample))))
        }
        let gain = staticGain(speechRMS: speechRMS, peak: peak)
        return slice.map { sample in
            Float(min(max(Double(finite(sample)) * gain, -peakCeiling), peakCeiling))
        }
    }

    static func staticGain(speechRMS: Double, peak: Double) -> Double {
        let wanted = speechRMS >= quietestRaisedRMS ? min(maxGain, max(1.0, targetRMS / speechRMS)) : 1.0
        return min(wanted, peakCeiling / peak)
    }

    /// Replaces non-finite samples with zero and clamps to the peak ceiling without adding gain.
    static func clampFinite(_ samples: [Float]) -> [Float] {
        let limit = Float(peakCeiling)
        return samples.map { min(max(finite($0), -limit), limit) }
    }

    /// The middle of the quietest 300 ms in the last `search` samples. Without `force`,
    /// returns nil when even that stretch sounds like speech.
    static func pauseCut(in samples: [Float], search: Int, force: Bool) -> Int? {
        let searchStart = max(0, samples.count - search)
        let energies = frameEnergies(Array(samples[searchStart...]))
        guard energies.count >= pauseFrames else { return force ? samples.count : nil }
        let loudest = (0...(energies.count - pauseFrames)).map { energies[$0..<($0 + pauseFrames)].max() ?? 0 }
        guard let quietest = loudest.indices.min(by: { loudest[$0] < loudest[$1] }),
              force || loudest[quietest] < speechThreshold(energies) else { return nil }
        return searchStart + (quietest + pauseFrames / 2) * frameLength
    }

    static func samples(milliseconds: Int) -> Int {
        sampleRate * milliseconds / 1_000
    }

    private static func speechThreshold(_ energies: [Float]) -> Float {
        let roomFloor = energies.sorted()[energies.count / 10]
        return max(roomFloor * speechRise, quietestSpeechEnergy)
    }

    private static func finite(_ sample: Float) -> Float {
        sample.isFinite ? sample : 0
    }

    private static func frameEnergies(_ samples: [Float]) -> [Float] {
        var previousInput: Float = 0
        var previousOutput: Float = 0
        return stride(from: 0, to: samples.count - frameLength + 1, by: frameLength).map { start in
            var sum: Float = 0
            for sample in samples[start..<(start + frameLength)] {
                let clean = finite(sample)
                let output = clean - previousInput + rumbleFilterPole * previousOutput
                previousInput = clean
                previousOutput = output
                sum += output * output
            }
            return sum / Float(frameLength)
        }
    }
}
