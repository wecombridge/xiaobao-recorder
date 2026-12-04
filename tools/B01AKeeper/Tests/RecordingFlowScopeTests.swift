import XCTest
import KeeperCore
final class RecordingFlowScopeTests:XCTestCase {
    func started()->RecordingFlowScope {
        var s=RecordingFlowScope();XCTAssertTrue(s.authorize(now:0))
        XCTAssertTrue(s.enterConfirmed(now:1));XCTAssertTrue(s.startSubmitted(now:2));return s
    }
    func testNoConsentOrUnrelatedTransferNeverCreatesRecordingScope() {
        var s=RecordingFlowScope()
        XCTAssertEqual(s.sessionStarted(now:0),.ignored)
        XCTAssertFalse(s.packet(netBytes:360,now:1));XCTAssertFalse(s.mayPersist)
        XCTAssertTrue(s.authorize(now:2))
        XCTAssertEqual(s.sessionStarted(now:3),.ignored)
        XCTAssertFalse(s.packet(netBytes:360,now:4));XCTAssertEqual(s.receivedBytes,0)
    }
    func testSessionCanPrecedeStartAckButCannotPersistUntilConfirmed() {
        var s=started()
        XCTAssertEqual(s.sessionStarted(now:2.1),.accepted)
        XCTAssertTrue(s.packet(netBytes:360,now:2.2));XCTAssertFalse(s.mayPersist)
        XCTAssertTrue(s.startConfirmed(now:2.3));XCTAssertTrue(s.mayPersist)
        XCTAssertTrue(s.packet(netBytes:360,now:3.4));XCTAssertTrue(s.packet(netBytes:360,now:4.5))
        XCTAssertEqual(s.liveEvidence,.sustainedBeforeEnd)
        XCTAssertTrue(s.stopSubmitted(now:5));XCTAssertTrue(s.packet(netBytes:40,now:5.1))
        XCTAssertTrue(s.lengthReceived(1120,now:5.2));XCTAssertTrue(s.stopConfirmed(now:5.3))
        XCTAssertTrue(s.micStopConfirmed);s.finish(now:5.4)
        XCTAssertFalse(s.mayPersist);XCTAssertFalse(s.packet(netBytes:40,now:5.5))
    }
    func testBulkUploadOnlyAfterStopIsNotLiveEvidence() {
        var s=started();_=s.startConfirmed(now:2.1);_=s.stopSubmitted(now:20)
        XCTAssertEqual(s.sessionStarted(now:20.1),.accepted)
        for i in 0..<6{XCTAssertTrue(s.packet(netBytes:360,now:20.2+Double(i)))}
        XCTAssertEqual(s.liveEvidence,.onlyAfterEnd)
        XCTAssertFalse(s.micStopConfirmed)
    }
    func testEarlyLengthAlsoEndsTheLiveEvidenceWindow() {
        var s=started();_=s.startConfirmed(now:2.1)
        XCTAssertTrue(s.lengthReceived(1080,now:3))
        XCTAssertEqual(s.sessionStarted(now:3.1),.accepted)
        for i in 0..<3{_=s.packet(netBytes:360,now:4+Double(i))}
        XCTAssertEqual(s.liveEvidence,.onlyAfterEnd)
    }
    func testDuplicateSessionWithoutDataIsIdempotentButAfterDataFailsClosed() {
        var s=started();_=s.startConfirmed(now:2.1)
        XCTAssertEqual(s.sessionStarted(now:3),.accepted)
        XCTAssertEqual(s.sessionStarted(now:3.1),.duplicateBeforeData)
        _=s.packet(netBytes:360,now:4)
        XCTAssertEqual(s.sessionStarted(now:5),.ambiguous)
        XCTAssertEqual(s.failure,.ambiguousSession);XCTAssertFalse(s.mayPersist)
        XCTAssertFalse(s.packet(netBytes:360,now:6))
    }
    func testSingleBurstAndDuplicateBytesDoNotProveSustainedLive() {
        var s=started();_=s.startConfirmed(now:2.1);_=s.sessionStarted(now:2.2)
        _=s.packet(netBytes:2000,now:2.3)
        XCTAssertFalse(s.packet(netBytes:0,now:3.4));XCTAssertFalse(s.packet(netBytes:0,now:4.5))
        XCTAssertEqual(s.liveEvidence,.insufficientEvidence)
        XCTAssertEqual(s.liveWindowCount,1)
    }
    func testChangedLengthOrBackwardClockCannotSilentlyJoinTransfers() {
        var s=started();_=s.startConfirmed(now:2.1)
        XCTAssertTrue(s.lengthReceived(360,now:3));XCTAssertFalse(s.lengthReceived(720,now:4))
        XCTAssertEqual(s.failure,.ambiguousLength)
        var t=started();XCTAssertFalse(t.startConfirmed(now:1));XCTAssertEqual(t.failure,.invalidClock)
        var u=RecordingFlowScope();XCTAssertFalse(u.authorize(now:Double.nan))
    }
    func testExpectedLengthCannotShrinkOrBeOverrun() {
        var s=started();_=s.startConfirmed(now:2.1);_=s.sessionStarted(now:2.2)
        _=s.packet(netBytes:360,now:3)
        XCTAssertFalse(s.lengthReceived(320,now:4));XCTAssertEqual(s.failure,.invalidLength)
        var t=started();_=t.startConfirmed(now:2.1);_=t.sessionStarted(now:2.2)
        _=t.lengthReceived(360,now:3)
        XCTAssertFalse(t.packet(netBytes:400,now:4));XCTAssertEqual(t.receivedBytes,0)
        XCTAssertEqual(t.failure,.invalidLength)
    }
    func testCancelInvalidatesAcceptanceAndCannotBeRearmedByLateCallbacks() {
        var s=started();_=s.startConfirmed(now:2.1);_=s.sessionStarted(now:2.2)
        s.cancel();XCTAssertFalse(s.mayPersist)
        XCTAssertFalse(s.startConfirmed(now:3));XCTAssertFalse(s.packet(netBytes:360,now:4))
        XCTAssertEqual(s.liveEvidence,.noData)
    }
}
