import CoreAudio
import Foundation
import Testing
@testable import Syrup

struct MicrophonePreferencesTests {
    @Test func mutatorsEnforceMutualExclusionOrderUniquenessAndCaps() {
        var prefs = MicrophonePreferences()
        #expect(prefs.version == MicrophonePreferences.currentVersion)
        #expect(prefs.starred.isEmpty)
        #expect(prefs.excluded.isEmpty)

        // Empty UID ignored everywhere.
        prefs.star(uid: "", name: "Empty")
        prefs.exclude(uid: "", name: "Empty")
        #expect(prefs.starred.isEmpty && prefs.excluded.isEmpty)

        // Star adds in priority order; re-starring updates name in place without duplicating.
        prefs.star(uid: "u1", name: "USB 1")
        prefs.star(uid: "u2", name: "USB 2")
        prefs.star(uid: "u3", name: "USB 3")
        prefs.star(uid: "u1", name: "USB One")
        #expect(prefs.starred == [
            RememberedMicrophone(uid: "u1", name: "USB One"),
            RememberedMicrophone(uid: "u2", name: "USB 2"),
            RememberedMicrophone(uid: "u3", name: "USB 3"),
        ])
        #expect(prefs.starredUIDs == ["u1", "u2", "u3"])

        // Move up/down, no-op at ends, offset 0, and missing UID.
        prefs.moveStarred(uid: "u1", by: -1)
        prefs.moveStarred(uid: "u3", by: 1)
        prefs.moveStarred(uid: "u2", by: 0)
        prefs.moveStarred(uid: "missing", by: 1)
        #expect(prefs.starredUIDs == ["u1", "u2", "u3"])

        prefs.moveStarred(uid: "u3", by: -1)
        #expect(prefs.starredUIDs == ["u1", "u3", "u2"])
        prefs.moveStarred(uid: "u1", by: 2)
        #expect(prefs.starredUIDs == ["u3", "u2", "u1"])

        // Excluding a starred mic removes only that mic from starred; re-excluding updates name in place.
        prefs.exclude(uid: "u2", name: "USB Two")
        prefs.exclude(uid: "e-keep", name: "Keep Excluded")
        #expect(prefs.starredUIDs == ["u3", "u1"])
        #expect(prefs.excluded == [
            RememberedMicrophone(uid: "u2", name: "USB Two"),
            RememberedMicrophone(uid: "e-keep", name: "Keep Excluded"),
        ])
        #expect(prefs.excludedUIDs == ["u2", "e-keep"])
        prefs.exclude(uid: "u2", name: "USB Two Renamed")
        #expect(prefs.excluded == [
            RememberedMicrophone(uid: "u2", name: "USB Two Renamed"),
            RememberedMicrophone(uid: "e-keep", name: "Keep Excluded"),
        ])

        // Starring an excluded mic moves only that mic out of excluded and appends to starred.
        prefs.star(uid: "u2", name: "USB Back")
        #expect(prefs.excluded == [RememberedMicrophone(uid: "e-keep", name: "Keep Excluded")])
        #expect(prefs.starredUIDs == ["u3", "u1", "u2"])

        // Unstar and include remove only the targeted entry cleanly.
        prefs.unstar(uid: "u1")
        #expect(prefs.starredUIDs == ["u3", "u2"])
        prefs.exclude(uid: "u2", name: "USB 2")
        prefs.include(uid: "u2")
        #expect(prefs.excluded == [RememberedMicrophone(uid: "e-keep", name: "Keep Excluded")])
        prefs.include(uid: "e-keep")
        #expect(prefs.excluded.isEmpty)

        // 200-entry cap on both starred and excluded, including updating existing entry at cap
        // and not dropping from the opposite list when the target list is full.
        var capped = MicrophonePreferences()
        for i in 0..<MicrophonePreferences.maximumEntriesPerList {
            capped.star(uid: "s\(i)", name: "Star \(i)")
            capped.exclude(uid: "e\(i)", name: "Excl \(i)")
        }
        #expect(capped.starred.count == 200)
        #expect(capped.excluded.count == 200)

        // Updating an existing item at cap works.
        capped.star(uid: "s0", name: "Star Zero")
        capped.exclude(uid: "e0", name: "Excl Zero")
        #expect(capped.starred[0].name == "Star Zero")
        #expect(capped.excluded[0].name == "Excl Zero")

        // Adding a 201st entry or moving across from the opposite list when full is ignored without losing opposite entry.
        capped.star(uid: "s200", name: "Overflow")
        capped.star(uid: "e0", name: "Should Stay Excluded")
        #expect(capped.starred.count == 200)
        #expect(capped.excludedUIDs.contains("e0"))

        capped.exclude(uid: "e200", name: "Overflow")
        capped.exclude(uid: "s0", name: "Should Stay Starred")
        #expect(capped.excluded.count == 200)
        #expect(capped.starredUIDs.contains("s0"))
    }

    @Test func decodeAndInitNormalizeDuplicatesOverlapsEmptyUIDsAndCaps() throws {
        // Excluded wins over starred on overlap; duplicates and empty UIDs removed; lists capped at 200.
        let extraStarred = (0..<205).map { RememberedMicrophone(uid: "s\($0)", name: "S\($0)") }
        let extraExcluded = (0..<205).map { RememberedMicrophone(uid: "e\($0)", name: "E\($0)") }
        let initialized = MicrophonePreferences(
            starred: [RememberedMicrophone(uid: "", name: "Empty"), RememberedMicrophone(uid: "e0", name: "Overlap")]
                + extraStarred
                + [RememberedMicrophone(uid: "s0", name: "Dup")],
            excluded: [RememberedMicrophone(uid: "", name: "Empty")]
                + extraExcluded
                + [RememberedMicrophone(uid: "e0", name: "Dup")]
        )
        #expect(initialized.excluded.count == 200)
        #expect(initialized.starred.count == 200)
        #expect(initialized.starredUIDs.contains("e0") == false)
        #expect(initialized.starredUIDs.contains("") == false)
        #expect(initialized.excludedUIDs.contains("") == false)

        // Decode with overlap gives excluded precedence and handles missing arrays.
        let overlapJSON = Data("""
        {
            "version": 1,
            "starred": [{"uid": "dup", "name": "Starred"}, {"uid": "keep", "name": "Keep"}],
            "excluded": [{"uid": "dup", "name": "Excluded"}]
        }
        """.utf8)
        let decoded = try JSONDecoder().decode(MicrophonePreferences.self, from: overlapJSON)
        #expect(decoded.starred == [RememberedMicrophone(uid: "keep", name: "Keep")])
        #expect(decoded.excluded == [RememberedMicrophone(uid: "dup", name: "Excluded")])

        let minimal = try JSONDecoder().decode(MicrophonePreferences.self, from: Data(#"{"version":1}"#.utf8))
        #expect(minimal == MicrophonePreferences())
    }

    @Test func refreshNamesUpdatesOnlyChangedConnectedNamesWithoutPruningDisconnected() {
        var prefs = MicrophonePreferences(
            starred: [
                RememberedMicrophone(uid: "usb", name: "Old USB"),
                RememberedMicrophone(uid: "unplugged", name: "Studio Mic"),
            ],
            excluded: [
                RememberedMicrophone(uid: "bt", name: "Old Headset"),
            ]
        )
        let devices = [
            AudioInputDevice(id: "", name: "Ignored Empty ID", sampleRate: 48_000, channelCount: 1),
            AudioInputDevice(id: "usb", name: "New USB", sampleRate: 48_000, channelCount: 1),
            AudioInputDevice(id: "usb", name: "Duplicate Ignored", sampleRate: 48_000, channelCount: 1),
            AudioInputDevice(id: "bt", name: "", sampleRate: 16_000, channelCount: 1),
        ]
        #expect(prefs.refreshNames(from: devices) == true)
        #expect(prefs.starred == [
            RememberedMicrophone(uid: "usb", name: "New USB"),
            RememberedMicrophone(uid: "unplugged", name: "Studio Mic"),
        ])
        #expect(prefs.excluded == [RememberedMicrophone(uid: "bt", name: "Old Headset")])

        // Second refresh with same names returns false.
        #expect(prefs.refreshNames(from: devices) == false)

        // Updating excluded device name returns true.
        let renamedBT = [AudioInputDevice(id: "bt", name: "AirPods Pro", sampleRate: 16_000, channelCount: 1)]
        #expect(prefs.refreshNames(from: renamedBT) == true)
        #expect(prefs.excluded == [RememberedMicrophone(uid: "bt", name: "AirPods Pro")])
        #expect(prefs.refreshNames(from: renamedBT) == false)
    }

    @MainActor @Test func appSettingsPersistsBlobResetsExcludedSelectionAndProtectsNewerOrUnreadableBlobs() throws {
        let suite = testDomainName("MicPrefsSettings")
        let defaults = try #require(TestDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let settings = AppSettings(userDefaults: defaults, defaultMicrophoneIDProvider: { "" })
        settings.selectedMicrophoneID = "usb-1"
        settings.starMicrophone(uid: "usb-1", name: "USB 1")
        settings.starMicrophone(uid: "usb-2", name: "USB 2")
        settings.moveStarredMicrophone(uid: "usb-2", by: -1)
        #expect(settings.microphonePreferences.starredUIDs == ["usb-2", "usb-1"])

        // Excluding the active selectedMicrophoneID resets selectedMicrophoneID to "".
        settings.excludeMicrophone(uid: "usb-1", name: "USB 1")
        #expect(settings.selectedMicrophoneID == "")
        #expect(settings.microphonePreferences.excludedUIDs == ["usb-1"])

        // Excluding a non-selected mic leaves selectedMicrophoneID intact.
        settings.selectedMicrophoneID = "usb-2"
        settings.excludeMicrophone(uid: "bt-1", name: "Headset")
        #expect(settings.selectedMicrophoneID == "usb-2")

        // Reload preserves preferences.
        let reloaded = AppSettings(userDefaults: defaults, defaultMicrophoneIDProvider: { "" })
        #expect(reloaded.microphonePreferences == settings.microphonePreferences)

        // Unstar, include, refresh names through AppSettings.
        reloaded.unstarMicrophone(uid: "usb-2")
        reloaded.includeMicrophone(uid: "bt-1")
        reloaded.refreshRememberedMicrophoneNames(from: [
            AudioInputDevice(id: "usb-1", name: "Renamed USB 1", sampleRate: 48_000, channelCount: 1),
        ])
        #expect(reloaded.microphonePreferences.starred.isEmpty)
        #expect(reloaded.microphonePreferences.excluded == [RememberedMicrophone(uid: "usb-1", name: "Renamed USB 1")])

        // Newer-version blob loads empty, is never overwritten, and does NOT set hasAnyNewerVersionBlob.
        let futureBlob = Data(#"{"version":99,"starred":[{"uid":"x","name":"Future"}]}"#.utf8)
        defaults.set(futureBlob, forKey: "microphonePreferencesV1")
        let futureSettings = AppSettings(userDefaults: defaults, defaultMicrophoneIDProvider: { "" })
        #expect(futureSettings.microphonePreferences == MicrophonePreferences())
        #expect(futureSettings.hasAnyNewerVersionBlob == false)
        futureSettings.starMicrophone(uid: "local", name: "Local")
        #expect(defaults.data(forKey: "microphonePreferencesV1") == futureBlob)

        // Unreadable blob is backed up once before replacement.
        let corrupt = Data("not-json".utf8)
        defaults.set(corrupt, forKey: "microphonePreferencesV1")
        let corruptSettings = AppSettings(userDefaults: defaults, defaultMicrophoneIDProvider: { "" })
        #expect(corruptSettings.microphonePreferences == MicrophonePreferences())
        let backupKey = AppSettings.unusableBlobBackupKey(for: corrupt, key: "microphonePreferencesV1")
        #expect(defaults.data(forKey: backupKey) == corrupt)
    }
}

struct MicrophonePriorityResolutionTests {
    static let B = AudioInputDevice(id: AudioInputDevice.builtInMicrophoneID, name: "Built-in", sampleRate: 48_000, channelCount: 1, transportType: kAudioDeviceTransportTypeBuiltIn)
    static let U = AudioInputDevice(id: "U", name: "USB U", sampleRate: 48_000, channelCount: 1, transportType: kAudioDeviceTransportTypeUSB)
    static let W = AudioInputDevice(id: "W", name: "USB W", sampleRate: 48_000, channelCount: 1, transportType: kAudioDeviceTransportTypeUSB)
    static let H = AudioInputDevice(id: "H", name: "Bluetooth H", sampleRate: 16_000, channelCount: 1, transportType: kAudioDeviceTransportTypeBluetooth)
    static let V = AudioInputDevice(id: "V", name: "Virtual V", sampleRate: 48_000, channelCount: 1, transportType: kAudioDeviceTransportTypeVirtual)
    static let zeroChannel = AudioInputDevice(id: "Z", name: "Output Only", sampleRate: 48_000, channelCount: 0, transportType: kAudioDeviceTransportTypeUSB)
    static let builtInZero = AudioInputDevice(id: AudioInputDevice.builtInMicrophoneID, name: "Built-in Zero", sampleRate: 48_000, channelCount: 0, transportType: kAudioDeviceTransportTypeBuiltIn)

    enum Outcome: Equatable, Sendable {
        case device(String?)
        case throwsOnlyExcluded
        case throwsClosedLid
    }

    struct Row: Sendable {
        let number: Int
        let devices: [AudioInputDevice]
        let manual: String
        let starred: [String]
        let excluded: Set<String>
        let systemDefault: String?
        let lid: LidState
        let avoidBT: Bool
        let expected: Outcome

        init(
            _ number: Int,
            devices: [AudioInputDevice],
            manual: String = "",
            starred: [String] = [],
            excluded: Set<String> = [],
            default systemDefault: String?,
            lid: LidState = .open,
            avoidBT: Bool = true,
            expected: Outcome
        ) {
            self.number = number
            self.devices = devices
            self.manual = manual
            self.starred = starred
            self.excluded = excluded
            self.systemDefault = systemDefault
            self.lid = lid
            self.avoidBT = avoidBT
            self.expected = expected
        }
    }

    // All 28 truth-table rows from the design plus edge cases for zero-channel & closed-lid excluded defaults.
    static let rows: [Row] = [
        Row(1, devices: [B, U], default: B.id, expected: .device(nil)),
        Row(2, devices: [B, U], manual: "U", starred: [B.id], default: B.id, expected: .device("U")),
        Row(3, devices: [B, U], starred: ["U", B.id], default: B.id, expected: .device("U")),
        Row(4, devices: [B, U], starred: ["W", "U"], default: B.id, expected: .device("U")),
        Row(5, devices: [B], starred: ["W", "U"], default: B.id, expected: .device(nil)),
        Row(6, devices: [B, U], manual: "missing", starred: ["U"], default: B.id, expected: .device("U")),
        Row(7, devices: [B, U, H], starred: ["H"], default: B.id, expected: .device("H")),
        Row(8, devices: [B, H], default: "H", expected: .device(B.id)),
        Row(9, devices: [B, H], excluded: [B.id], default: "H", expected: .device("H")),
        Row(10, devices: [B, U, H], excluded: [B.id], default: "H", expected: .device("U")),
        Row(11, devices: [B, U], excluded: ["U"], default: "U", expected: .device(B.id)),
        Row(12, devices: [U, W], excluded: ["U"], default: "U", expected: .device("W")),
        Row(13, devices: [H, U], excluded: ["U"], default: "U", expected: .device("H")),
        Row(14, devices: [V, U], excluded: ["U"], default: "U", expected: .device("V")),
        Row(15, devices: [U], excluded: ["U"], default: "U", expected: .throwsOnlyExcluded),
        Row(16, devices: [B, U], excluded: [B.id, "U"], default: B.id, expected: .throwsOnlyExcluded),
        Row(17, devices: [B, U], manual: "U", excluded: ["U"], default: B.id, expected: .device(nil)),
        Row(18, devices: [B, U], manual: "U", starred: [B.id], excluded: ["U"], default: B.id, expected: .device(B.id)),
        Row(19, devices: [B, U, W], manual: B.id, starred: ["W"], default: B.id, lid: .closed, expected: .device("W")),
        Row(20, devices: [B, U, W], starred: [B.id, "W"], default: B.id, lid: .closed, expected: .device("W")),
        Row(21, devices: [B, U], starred: [B.id], default: B.id, lid: .closed, expected: .device("U")),
        Row(22, devices: [B, U, W], excluded: ["U"], default: B.id, lid: .closed, expected: .device("W")),
        Row(23, devices: [B, U], excluded: ["U"], default: B.id, lid: .closed, expected: .throwsOnlyExcluded),
        Row(24, devices: [B, U], excluded: ["U"], default: "U", lid: .closed, expected: .throwsOnlyExcluded),
        Row(25, devices: [B], default: B.id, lid: .closed, expected: .throwsClosedLid),
        Row(26, devices: [B, U], starred: ["U"], default: B.id, lid: .unknown, expected: .device("U")),
        Row(27, devices: [B, H], default: "H", avoidBT: false, expected: .device(nil)),
        Row(28, devices: [], starred: ["U"], excluded: ["W"], default: nil, expected: .device(nil)),
        // Edge cases pinning channelCount > 0, nil default, and closed-lid real vs virtual/Bluetooth fallbacks.
        Row(29, devices: [U], excluded: ["U"], default: nil, expected: .throwsOnlyExcluded),
        Row(30, devices: [B, zeroChannel], starred: ["Z"], default: B.id, expected: .device(nil)),
        Row(31, devices: [B, V, U, W], excluded: ["U"], default: "U", lid: .closed, expected: .device("W")),
        Row(32, devices: [B, H, U], excluded: ["U"], default: "U", lid: .closed, expected: .device("H")),
        Row(33, devices: [B, zeroChannel], excluded: ["Z"], default: B.id, lid: .closed, expected: .throwsClosedLid),
        Row(34, devices: [U, zeroChannel], excluded: ["U"], default: nil, expected: .throwsOnlyExcluded),
        Row(35, devices: [builtInZero, H, U], default: "H", expected: .device("U")),
        Row(36, devices: [B, H, U], excluded: [B.id], default: "H", expected: .device("U")),
        Row(37, devices: [builtInZero, V, H, U, W], excluded: ["U"], default: "U", expected: .device("W")),
        Row(38, devices: [zeroChannel, B, H, U], excluded: ["U"], default: "U", lid: .closed, expected: .device("H")),
        Row(39, devices: [B, U], starred: [B.id], default: "U", lid: .open, expected: .device(B.id)),
        Row(40, devices: [B], excluded: ["U"], default: "U", lid: .closed, expected: .throwsOnlyExcluded),
    ]

    @Test(arguments: rows)
    func resolvesAccordingToPriorityAndExclusionTruthTable(_ row: Row) throws {
        switch row.expected {
        case .device(let expectedUID):
            let actual = try InputResolution.resolve(
                devices: row.devices,
                savedUID: row.manual,
                defaultUID: row.systemDefault,
                lidState: row.lid,
                avoidBluetoothMicrophone: row.avoidBT,
                starredUIDs: row.starred,
                excludedUIDs: row.excluded
            )
            #expect(actual == expectedUID, "Row \(row.number) failed")
        case .throwsOnlyExcluded:
            #expect(throws: AudioRecordingError.onlyExcludedMicrophonesAvailable) {
                try InputResolution.resolve(
                    devices: row.devices,
                    savedUID: row.manual,
                    defaultUID: row.systemDefault,
                    lidState: row.lid,
                    avoidBluetoothMicrophone: row.avoidBT,
                    starredUIDs: row.starred,
                    excludedUIDs: row.excluded
                )
            }
        case .throwsClosedLid:
            #expect(throws: AudioRecordingError.builtInMicrophoneUnavailableWithClosedLid) {
                try InputResolution.resolve(
                    devices: row.devices,
                    savedUID: row.manual,
                    defaultUID: row.systemDefault,
                    lidState: row.lid,
                    avoidBluetoothMicrophone: row.avoidBT,
                    starredUIDs: row.starred,
                    excludedUIDs: row.excluded
                )
            }
        }
    }

    @Test func resolveDefaultsToAvoidingBluetooth() throws {
        let resolved = try InputResolution.resolve(
            devices: [Self.B, Self.H],
            savedUID: "",
            defaultUID: Self.H.id,
            lidState: .open
        )
        #expect(resolved == Self.B.id)
    }
}
