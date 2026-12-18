import Foundation
import Testing
@testable import Syrup

@MainActor
struct SpeechModelIdleAndAudioSettingsTests {
    private func makeDefaults(_ name: String) throws -> (TestDefaults, String) {
        let suite = testDomainName(name)
        return (try #require(TestDefaults(suiteName: suite)), suite)
    }

    @Test func idleTimeoutCasesIntervalsAndDisplayNames() {
        #expect(SpeechModelIdleTimeout.allCases == [.never, .fiveMinutes, .fifteenMinutes, .thirtyMinutes, .oneHour])
        #expect(SpeechModelIdleTimeout.allCases.map(\.rawValue) == [0, 5, 15, 30, 60])
        #expect(SpeechModelIdleTimeout.allCases.map(\.id) == [0, 5, 15, 30, 60])
        #expect(SpeechModelIdleTimeout.never.interval == nil)
        #expect(SpeechModelIdleTimeout.fiveMinutes.interval == .seconds(300))
        #expect(SpeechModelIdleTimeout.fifteenMinutes.interval == .seconds(900))
        #expect(SpeechModelIdleTimeout.thirtyMinutes.interval == .seconds(1_800))
        #expect(SpeechModelIdleTimeout.oneHour.interval == .seconds(3_600))
        #expect(SpeechModelIdleTimeout.allCases.map(\.displayName) == [
            "Never",
            "After 5 minutes",
            "After 15 minutes",
            "After 30 minutes",
            "After 1 hour",
        ])
    }

    @Test func idleTimeoutDefaultsAndPersistsEveryValidValue() throws {
        let (defaults, suite) = try makeDefaults("IdleTimeoutPersist")
        defer { defaults.removePersistentDomain(forName: suite) }

        let initial = AppSettings(userDefaults: defaults, defaultMicrophoneIDProvider: { "" })
        #expect(initial.speechModelIdleTimeout == .never)
        #expect(defaults.object(forKey: "speechModelIdleMinutes") == nil)

        for timeout in SpeechModelIdleTimeout.allCases {
            initial.speechModelIdleTimeout = timeout
            let stored = defaults.object(forKey: "speechModelIdleMinutes") as? NSNumber
            #expect(stored?.intValue == timeout.rawValue)
            let reloaded = AppSettings(userDefaults: defaults, defaultMicrophoneIDProvider: { "" })
            #expect(reloaded.speechModelIdleTimeout == timeout)
        }
    }

    @Test func idleTimeoutRejectsInvalidOrFutureValuesWithoutWritingBack() throws {
        let (defaults, suite) = try makeDefaults("IdleTimeoutInvalid")
        defer { defaults.removePersistentDomain(forName: suite) }

        let invalidValues: [Any] = [5.5, true, false, "5", 120, -5]
        for value in invalidValues {
            defaults.set(value, forKey: "speechModelIdleMinutes")
            let settings = AppSettings(userDefaults: defaults, defaultMicrophoneIDProvider: { "" })
            #expect(settings.speechModelIdleTimeout == .never)
            // Read-only fallback: raw stored value must remain untouched.
            if let expectedString = value as? String {
                #expect(defaults.object(forKey: "speechModelIdleMinutes") as? String == expectedString)
            } else if let expectedBool = value as? Bool {
                let stored = try #require(defaults.object(forKey: "speechModelIdleMinutes") as? NSNumber)
                #expect(CFGetTypeID(stored) == CFBooleanGetTypeID())
                #expect(stored.boolValue == expectedBool)
            } else if let expectedDouble = value as? Double {
                let stored = try #require(defaults.object(forKey: "speechModelIdleMinutes") as? NSNumber)
                #expect(stored.doubleValue == expectedDouble)
            } else if let expectedInt = value as? Int {
                let stored = try #require(defaults.object(forKey: "speechModelIdleMinutes") as? NSNumber)
                #expect(stored.intValue == expectedInt)
            }
        }
    }

    @Test func enhanceBatchAudioDefaultsPersistsAndRejectsNonBooleanValuesWithoutWritingBack() throws {
        let (defaults, suite) = try makeDefaults("EnhanceBatchAudio")
        defer { defaults.removePersistentDomain(forName: suite) }

        let initial = AppSettings(userDefaults: defaults, defaultMicrophoneIDProvider: { "" })
        #expect(initial.enhanceBatchAudio == false)
        #expect(defaults.object(forKey: "enhanceBatchAudio") == nil)

        initial.enhanceBatchAudio = true
        let storedTrue = try #require(defaults.object(forKey: "enhanceBatchAudio") as? NSNumber)
        #expect(CFGetTypeID(storedTrue) == CFBooleanGetTypeID())
        #expect(storedTrue.boolValue == true)
        #expect(AppSettings(userDefaults: defaults, defaultMicrophoneIDProvider: { "" }).enhanceBatchAudio == true)

        initial.enhanceBatchAudio = false
        #expect(AppSettings(userDefaults: defaults, defaultMicrophoneIDProvider: { "" }).enhanceBatchAudio == false)

        // Numeric 1 and string "true" must NOT coerce to true, and init must not overwrite them.
        defaults.set(1, forKey: "enhanceBatchAudio")
        #expect(AppSettings(userDefaults: defaults, defaultMicrophoneIDProvider: { "" }).enhanceBatchAudio == false)
        let storedOne = try #require(defaults.object(forKey: "enhanceBatchAudio") as? NSNumber)
        #expect(CFGetTypeID(storedOne) != CFBooleanGetTypeID())
        #expect(storedOne.intValue == 1)

        defaults.set("true", forKey: "enhanceBatchAudio")
        #expect(AppSettings(userDefaults: defaults, defaultMicrophoneIDProvider: { "" }).enhanceBatchAudio == false)
        #expect(defaults.object(forKey: "enhanceBatchAudio") as? String == "true")
    }
}
