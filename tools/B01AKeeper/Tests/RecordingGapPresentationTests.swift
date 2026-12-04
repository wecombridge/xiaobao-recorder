import XCTest
@testable import KeeperCore

final class RecordingGapPresentationTests:XCTestCase {
    func testLiveGapIsExplicitButDoesNotClaimStop() {
        let p=RecordingPresentation(phase:.recording,missingAudioFrames:1)
        XCTAssertTrue(p.status.contains("录音"))
        XCTAssertTrue(p.warning.contains("继续录音"))
        XCTAssertTrue(p.warning.contains("0.02"))
    }
    func testSavedGapNeverLooksComplete() {
        let p=RecordingPresentation(phase:.incomplete,missingAudioFrames:1)
        XCTAssertTrue(p.status.contains("缺口"))
        XCTAssertTrue(p.warning.contains("没有补零"))
    }
    func testSafetyUncertaintyOverridesGapInformation() {
        let p=RecordingPresentation(phase:.incomplete,remoteStopUnconfirmed:true,missingAudioFrames:1)
        XCTAssertTrue(p.warning.contains("停录"))
        XCTAssertFalse(p.warning.contains("继续录音"))
        let q=RecordingPresentation(phase:.incomplete,sessionFailed:true,missingAudioFrames:1)
        XCTAssertEqual(q.status,"录音未完整")
    }
}
