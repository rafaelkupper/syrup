import Foundation
import Testing
@testable import Syrup

struct SpeechSegmenterTests {
    private func tone(_ count: Int, amplitude: Float, frequency: Float = 0.15) -> [Float] {
        (0..<count).map { amplitude * sin(Float($0) * frequency) }
    }

    private func noise(_ count: Int, level: Float) -> [Float] {
        var state: UInt64 = 0x9E37_79B9_7F4A_7C15
        return (0..<count).map { _ in
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return (Float(state >> 40) / Float(1 << 24) * 2 - 1) * level * 1.732
        }
    }

    @Test func transcriptionRequestDefaultsEnhanceBatchAudioToFalse() {
        let request = TranscriptionRequest(locale: Locale(identifier: "en-US"))
        #expect(request.enhanceBatchAudio == false)
    }

    @Test func enhanceFalseReturnsRawSamplesOrNil() {
        let clip = [Float](repeating: 0, count: 16_000) + tone(4_800, amplitude: 0.02) + [Float](repeating: 0, count: 16_000)
        let raw = SpeechSegmenter.samplesForDecode(clip, enhance: false)
        #expect(raw == clip)
        #expect(SpeechSegmenter.samplesForDecode([Float](repeating: 0, count: 16_000), enhance: false) == nil)
        #expect(SpeechSegmenter.samplesForDecode([], enhance: false) == nil)
    }

    @Test func enhanceTrueGatesEmptySubFrameSilenceNoiseAndUnderMinFrames() {
        #expect(SpeechSegmenter.samplesForDecode([], enhance: true) == nil)
        #expect(SpeechSegmenter.samplesForDecode([Float](repeating: 0.5, count: SpeechSegmenter.frameLength - 1), enhance: true) == nil)
        #expect(SpeechSegmenter.samplesForDecode([Float](repeating: 0, count: 16_000), enhance: true) == nil)
        for level: Float in [0.0006, 0.002, 0.006, 0.02] {
            #expect(SpeechSegmenter.samplesForDecode(noise(16_000, level: level), enhance: true) == nil)
        }
        // Only 2 frames of tone (40 ms, well under 100 ms / 5 frames even with filter decay) -> gated out.
        let twoFrames = [Float](repeating: 0, count: 8_000) + tone(2 * SpeechSegmenter.frameLength, amplitude: 0.005) + [Float](repeating: 0, count: 8_000)
        #expect(SpeechSegmenter.samplesForDecode(twoFrames, enhance: true) == nil)
    }

    @Test func enhanceTrueHonorsExactThresholdAndMinimumFrameCountBoundaries() {
        // 40 frames of steady alternating +/-0.01 establish roomFloor; 6 frames of +/-0.02 produce
        // 1 transition frame (< 4*floor) followed by exactly 5 frames with energy == 4*floor == threshold.
        let a: Float = 0.01
        let b: Float = 0.02
        var exactBoundary: [Float] = []
        exactBoundary.reserveCapacity(46 * SpeechSegmenter.frameLength)
        for _ in 0..<40 {
            for index in 0..<SpeechSegmenter.frameLength {
                exactBoundary.append(index.isMultiple(of: 2) ? a : -a)
            }
        }
        for _ in 0..<6 {
            for index in 0..<SpeechSegmenter.frameLength {
                exactBoundary.append(index.isMultiple(of: 2) ? b : -b)
            }
        }
        #expect(SpeechSegmenter.samplesForDecode(exactBoundary, enhance: true) != nil)

        // With 1 fewer frame of +/-0.02 (only 4 frames at threshold), it must be gated out.
        let fourHits = Array(exactBoundary.dropLast(SpeechSegmenter.frameLength))
        #expect(SpeechSegmenter.samplesForDecode(fourHits, enhance: true) == nil)
    }

    @Test func enhanceTrueTrimsOuterSilenceWith250msMarginsAndPreservesInternalPauses() throws {
        // 2.0s leading silence + 0.5s speech + 0.8s internal silence + 0.5s speech + 2.0s trailing silence
        let leading = [Float](repeating: 0, count: 32_000)
        let wordA = tone(8_000, amplitude: 0.25)
        let internalPause = [Float](repeating: 0, count: 12_800)
        let wordB = tone(8_000, amplitude: 0.25)
        let trailing = [Float](repeating: 0, count: 32_000)
        let clip = leading + wordA + internalPause + wordB + trailing

        let result = try #require(SpeechSegmenter.samplesForDecode(clip, enhance: true))
        // Leading silence trimmed to 250ms (4,000 samples); trailing trimmed to 250ms (4,000 samples).
        // Speech span is 8_000 + 12_800 + 8_000 = 28_800; plus 2 * 4_000 margins = 36_800 (allowing 1 frame edge decay).
        let expectedCore = wordA.count + internalPause.count + wordB.count + 2 * SpeechSegmenter.trimMargin
        #expect(result.count >= expectedCore)
        #expect(result.count <= expectedCore + SpeechSegmenter.frameLength * 2)
        #expect(result.count < clip.count - 40_000)

        // Internal pause remains intact in the middle of the trimmed output.
        let pauseStart = SpeechSegmenter.trimMargin + wordA.count + SpeechSegmenter.frameLength
        let pauseEnd = pauseStart + internalPause.count - 2 * SpeechSegmenter.frameLength
        let internalMax = result[pauseStart..<pauseEnd].map(abs).max() ?? 1
        #expect(internalMax < 0.001)

        // Trailing partial samples (< 1 frame) within the 250 ms margin are preserved.
        let withTrailingPartial = [Float](repeating: 0, count: 640) + tone(3_200, amplitude: 0.25) + [Float](repeating: 0.01, count: 123)
        let kept = try #require(SpeechSegmenter.samplesForDecode(withTrailingPartial, enhance: true))
        #expect(kept.count == withTrailingPartial.count)
    }

    @Test func staticGainMatchesTargetCapFloorAndPeakCeilingBoundaries() {
        // Exact quietestRaisedRMS boundary (0.001) applies gain (8x), below stays at 1.0.
        #expect(SpeechSegmenter.staticGain(speechRMS: 0.001, peak: 0.01) == 8.0)
        #expect(SpeechSegmenter.staticGain(speechRMS: 0.000999, peak: 0.01) == 1.0)
        // Moderate RMS boosts toward 0.15 target.
        #expect(abs(SpeechSegmenter.staticGain(speechRMS: 0.05, peak: 0.1) - 3.0) < 1e-9)
        // Loud RMS never attenuates below 1.0 when peak is safe.
        #expect(SpeechSegmenter.staticGain(speechRMS: 0.30, peak: 0.5) == 1.0)
        // Peak ceiling caps upward gain.
        #expect(abs(SpeechSegmenter.staticGain(speechRMS: 0.05, peak: 0.5) - (0.98 / 0.5)) < 1e-9)
        // Overs above 0.98 are scaled down under 0.98.
        #expect(abs(SpeechSegmenter.staticGain(speechRMS: 0.40, peak: 1.4) - (0.98 / 1.4)) < 1e-9)
    }

    @Test func enhanceTrueHandlesQuietModerateLoudVeryQuietDCOffsetOversAndNonFiniteSamples() throws {
        // Each synthetic speech burst includes a brief quiet prefix (20% of frames) so roomFloor is
        // the room floor rather than the steady-state tone itself.
        let quietFloor = [Float](repeating: 0, count: 2_560)

        // Quiet speech (~0.01 amplitude): boosted by 8x cap without exceeding ceiling.
        let quiet = quietFloor + tone(8_000, amplitude: 0.01)
        let boostedQuiet = try #require(SpeechSegmenter.samplesForDecode(quiet, enhance: true))
        let boostedQuietPeak = boostedQuiet.map(abs).max() ?? 0
        #expect(abs(boostedQuietPeak - 0.08) < 0.005)

        // Very quiet tone between 0.0005 and 0.001 RMS: passes speech gate, stays at unity gain (1.0).
        let veryQuiet = quietFloor + tone(8_000, amplitude: 0.0011)
        let unboostedVeryQuiet = try #require(SpeechSegmenter.samplesForDecode(veryQuiet, enhance: true))
        let veryQuietPeak = unboostedVeryQuiet.map(abs).max() ?? 0
        #expect(abs(veryQuietPeak - 0.0011) < 0.0001)

        // Loud speech (~0.35 amplitude): stays at unity gain (not attenuated).
        let loud = quietFloor + tone(8_000, amplitude: 0.35)
        let keptLoud = try #require(SpeechSegmenter.samplesForDecode(loud, enhance: true))
        let keptLoudPeak = keptLoud.map(abs).max() ?? 0
        #expect(abs(keptLoudPeak - 0.35) < 0.001)

        // DC offset (+0.30) + quiet AC speech (0.02): high-pass RMS ignores DC offset and safely respects peak ceiling.
        let dcQuiet = (quietFloor + tone(8_000, amplitude: 0.02)).map { $0 + 0.30 }
        let dcEnhanced = try #require(SpeechSegmenter.samplesForDecode(dcQuiet, enhance: true))
        let dcPeak = dcEnhanced.map(abs).max() ?? 0
        #expect(dcPeak > 0.85)
        #expect(dcPeak <= Float(SpeechSegmenter.peakCeiling))

        // Over-ceiling input (> 1.0) scales the whole slice down uniformly under 0.98 rather than hard-clipping.
        var overs = quietFloor + tone(8_000, amplitude: 0.4)
        let spikeIndex = quietFloor.count + 2_000
        overs[spikeIndex] = 1.6
        let clampedOvers = try #require(SpeechSegmenter.samplesForDecode(overs, enhance: true))
        #expect((clampedOvers.map(abs).max() ?? 0) <= Float(SpeechSegmenter.peakCeiling))
        #expect(clampedOvers[spikeIndex] <= Float(SpeechSegmenter.peakCeiling))
        // Uniform peak scaling: a non-spike sample is scaled by 0.98 / 1.6 (~0.6125), not left at 0.4.
        let sampleIndex = quietFloor.count + 10
        let expectedScaled = Float(Double(overs[sampleIndex]) * (SpeechSegmenter.peakCeiling / 1.6))
        #expect(abs(clampedOvers[sampleIndex] - expectedScaled) < 0.001)

        // Peak-limited boost: quiet speech (~0.03) with a single 0.5 transient peak is capped at
        // 0.98 / 0.5 (1.96x) across the whole slice rather than boosting by ~5x and hard-clipping the peak.
        var spikyQuiet = quietFloor + tone(8_000, amplitude: 0.03)
        spikyQuiet[quietFloor.count + 1_000] = 0.5
        let peakLimited = try #require(SpeechSegmenter.samplesForDecode(spikyQuiet, enhance: true))
        let toneCheckIndex = quietFloor.count + 20
        let expectedTone = Float(Double(spikyQuiet[toneCheckIndex]) * (SpeechSegmenter.peakCeiling / 0.5))
        #expect(abs(peakLimited[toneCheckIndex] - expectedTone) < 0.001)

        // Non-finite samples (NaN, +Inf, -Inf) are sanitized to 0 and never poison energies or output.
        var corrupted = quietFloor + tone(8_000, amplitude: 0.05)
        let nanIndex = quietFloor.count + 100
        corrupted[nanIndex] = .nan
        corrupted[nanIndex + 1] = .infinity
        corrupted[nanIndex + 2] = -.infinity
        let sanitized = try #require(SpeechSegmenter.samplesForDecode(corrupted, enhance: true))
        #expect(sanitized.allSatisfy { $0.isFinite })
        #expect(sanitized[nanIndex] == 0)
        #expect(sanitized[nanIndex + 1] == 0)
        #expect(sanitized[nanIndex + 2] == 0)
        #expect((sanitized.map(abs).max() ?? 0) <= Float(SpeechSegmenter.peakCeiling))

        // clampFinite sanitizes non-finite samples and clamps without adding gain.
        let clamped = SpeechSegmenter.clampFinite([.nan, .infinity, -.infinity, 1.5, -1.5, 0.25, -0.25])
        #expect(clamped == [0, 0, 0, Float(SpeechSegmenter.peakCeiling), -Float(SpeechSegmenter.peakCeiling), 0.25, -0.25])
    }
}
