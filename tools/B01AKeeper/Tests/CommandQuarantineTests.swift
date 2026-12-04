import XCTest
import KeeperCore
final class CommandQuarantineTests:XCTestCase {
    func testConfirmedReadTimeoutCanBeIsolatedWithoutOpcodeReuse() {
        var q=CommandQuarantine()
        XCTAssertTrue(q.isolate(.readSleep,attConfirmed:true))
        XCTAssertFalse(q.allows(.readSleep));XCTAssertFalse(q.allows(.setSleep(180)))
        XCTAssertTrue(q.allows(.readVolume));XCTAssertTrue(q.allows(.readSN))
        q.clear();XCTAssertTrue(q.allows(.readSleep))
    }
    func testUnconfirmedWritesAndKeeperSNAreNeverIsolated() {
        for c:PanelCommand in [.readSN,.setVolume(1),.setLamp(true),.setName("测试"),.setPacketSize(40),.record(.stop),.stopIncomingData] {
            var q=CommandQuarantine();XCTAssertFalse(q.isolate(c,attConfirmed:true));XCTAssertTrue(q.allows(c))
        }
        var q=CommandQuarantine();XCTAssertFalse(q.isolate(.readVolume,attConfirmed:false))
    }
    func testSharedSleepRenewalOpcodeCannotBeIsolatedWhileEngineKeepsConnection() {
        var q=CommandQuarantine()
        XCTAssertFalse(q.isolate(.readLamp,attConfirmed:true),"0x16 is reused by engine keepalive; timeout must disconnect rather than permit stale business reply reuse")
        XCTAssertTrue(q.allows(.readLamp))
    }
    func testFailedNameReadbackPreventsTheRenameBeforeWriting() {
        var q=CommandQuarantine();_=q.isolate(.readName,attConfirmed:true)
        XCTAssertTrue(q.allows(.setName("新名称")))
        XCTAssertFalse(q.allowsVerifiedMutation(.setName("新名称"),readback:.readName))
        XCTAssertTrue(q.allowsVerifiedMutation(.setLamp(true),readback:.readLamp))
    }
}
