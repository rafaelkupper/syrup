import Foundation
import Testing
@testable import Syrup

struct LevelRestoreRecordTests {
    @Test func propertyListRoundTripPreservesDeviceChannelsAndChangedKey() throws {
        let record = LevelRestoreRecord(
            deviceUID: "mic-1",
            original: [0: 0.0, 1: 0.5, 2: 1.0],
            changed: [0: 1.0, 1: 1.0, 2: 1.0]
        )
        let plist = record.propertyList(changedKey: "raised")
        #expect(plist["deviceUID"] as? String == "mic-1")
        #expect(plist["raised"] != nil)
        #expect(plist["lowered"] == nil)

        let decoded = try #require(LevelRestoreRecord(propertyList: plist, changedKey: "raised"))
        #expect(decoded == record)
        #expect(LevelRestoreRecord(propertyList: plist, changedKey: "lowered") == nil)
    }

    @Test func corruptPropertyListsReturnNil() {
        let validChannels: [String: NSNumber] = ["1": NSNumber(value: Float32(0.5))]
        let badInputs: [[String: Any]] = [
            [:],
            ["deviceUID": "", "original": validChannels, "lowered": validChannels],
            ["deviceUID": 42, "original": validChannels, "lowered": validChannels],
            ["deviceUID": "dev", "original": [String: NSNumber](), "lowered": validChannels],
            ["deviceUID": "dev", "original": validChannels, "lowered": [String: NSNumber]()],
            ["deviceUID": "dev", "original": ["1": NSNumber(value: Float32(0.5))], "lowered": ["2": NSNumber(value: Float32(0.2))]],
            ["deviceUID": "dev", "original": ["1": NSNumber(value: Float32(0.5)), "2": NSNumber(value: Float32(0.4))], "lowered": ["1": NSNumber(value: Float32(0.2))]],
            ["deviceUID": "dev", "original": ["left": NSNumber(value: Float32(0.5))], "lowered": ["left": NSNumber(value: Float32(0.2))]],
            ["deviceUID": "dev", "original": ["-1": NSNumber(value: Float32(0.5))], "lowered": ["-1": NSNumber(value: Float32(0.2))]],
            ["deviceUID": "dev", "original": ["1": NSNumber(value: Float32.nan)], "lowered": validChannels],
            ["deviceUID": "dev", "original": ["1": NSNumber(value: Float32.infinity)], "lowered": validChannels],
            ["deviceUID": "dev", "original": ["1": NSNumber(value: Float32(-0.01))], "lowered": validChannels],
            ["deviceUID": "dev", "original": ["1": NSNumber(value: Float32(1.01))], "lowered": validChannels],
            ["deviceUID": "dev", "original": "not-a-dict", "lowered": validChannels],
        ]
        for raw in badInputs {
            #expect(LevelRestoreRecord(propertyList: raw, changedKey: "lowered") == nil)
        }
    }

    @Test func untouchedOriginalsRespectsStrictLessThanToleranceBoundaryAndMissingChannels() {
        let tolerance: Float32 = 1.0 / 64.0
        let record = LevelRestoreRecord(
            deviceUID: "mic",
            original: [1: 0.4, 2: 0.5, 3: 0.6, 4: 0.7],
            changed: [1: 1.0, 2: 1.0, 3: 1.0, 4: 1.0]
        )
        let exactBoundary: Float32 = 1.0 - tolerance
        let justInside: Float32 = exactBoundary.nextUp
        let current: [UInt32: Float32] = [
            1: exactBoundary, // abs(diff) == tolerance -> treated as user change (omitted)
            2: justInside,    // abs(diff) < tolerance -> restored
            3: 0.5,           // far away -> omitted
            // channel 4 missing from current -> omitted
        ]
        #expect(record.untouchedOriginals(current: current, tolerance: tolerance) == [2: 0.5])
    }
}
