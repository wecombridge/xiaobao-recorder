import XCTest
import KeeperCore
final class WritePriorityTests:XCTestCase {
    func testStopSubmissionWinsOverQueuedAudioAcknowledgements() {
        XCTAssertFalse(WritePriority.allowsAudioACK(recording:true,stopping:true,panelNeedsWrite:true))
    }
    func testAfterStopATTBarrierAudioFlushCanProceed() {
        XCTAssertTrue(WritePriority.allowsAudioACK(recording:true,stopping:true,panelNeedsWrite:false))
    }
    func testPendingNormalPanelWinsOverContinuousACKQueue() {
        for _ in 0..<100 {
            XCTAssertFalse(WritePriority.allowsAudioACK(recording:true,stopping:false,panelNeedsWrite:true))
        }
    }
    func testACKContinuesWhilePanelWaitsForBusinessReply() {
        XCTAssertTrue(WritePriority.allowsAudioACK(recording:true,stopping:false,panelNeedsWrite:false))
        XCTAssertFalse(WritePriority.allowsAudioACK(recording:false,stopping:false,panelNeedsWrite:false))
    }
}
