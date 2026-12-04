import XCTest
import KeeperCore

final class CommandTransactionTests: XCTestCase {
    func testATTAloneDoesNotMeanBusinessSuccess() {
        var tx=CommandTransaction(command:.readVolume)
        XCTAssertEqual(tx.acknowledge(success:true),.waiting)
        XCTAssertEqual(tx.receive([1,3]),.success(.volume(3)))
        XCTAssertEqual(tx.receive([1,2]),.ignored)
    }
    func testReplyBeforeACKAndDuplicates() {
        var tx=CommandTransaction(command:.readFirmware)
        XCTAssertEqual(tx.receive([0x11]+Array("0.03.27".utf8)),.waiting)
        XCTAssertEqual(tx.receive([0x11]+Array("0.03.27".utf8)),.waiting)
        XCTAssertEqual(tx.acknowledge(success:true),.success(.firmware("0.03.27")))
        XCTAssertEqual(tx.acknowledge(success:true),.ignored)
    }
    func testOtherOpcodeAndMalformedRepliesIgnoredUntilTimeout() {
        var tx=CommandTransaction(command:.readSleep)
        XCTAssertEqual(tx.receive([4,0xB4,0,0,0,0,0]),.ignored)
        XCTAssertEqual(tx.receive([2,255]),.ignored)
        XCTAssertEqual(tx.timeout(),.failure(.timeout))
        XCTAssertEqual(tx.receive([2,0xB4]),.ignored)
        XCTAssertEqual(tx.acknowledge(success:true),.ignored)
    }
    func testATTFailureWinsOverReceivedReply() {
        var tx=CommandTransaction(command:.readLamp)
        _=tx.receive([0x16,0])
        XCTAssertEqual(tx.acknowledge(success:false),.failure(.transport))
    }
    func testBusinessRefusalStillWaitsForATTBarrier() {
        var tx=CommandTransaction(command:.setName("测试"))
        XCTAssertEqual(tx.receive([0x15,0]),.waiting)
        XCTAssertEqual(tx.acknowledge(success:true),.failure(.refused))
    }
    func testWrongRecordingStateCannotCompleteRequestedStart() {
        var tx=CommandTransaction(command:.record(.start))
        _=tx.acknowledge(success:true)
        XCTAssertEqual(tx.receive([0x14,5]),.ignored)
        XCTAssertEqual(tx.receive([0x14,1]),.success(.recordingState(1)))
    }
    func testEverySettingMustMatchTheActualReply() {
        let cases:[(PanelCommand,[UInt8])]=[(.setVolume(1),[1,2]),(.setSleep(180),[2,0x58]),(.setLamp(true),[0x16,1]),(.setPacketSize(40),[0x20,0])]
        for (command,packet) in cases {
            var tx=CommandTransaction(command:command);_=tx.acknowledge(success:true)
            XCTAssertEqual(tx.receive(packet),.failure(.mismatch))
            XCTAssertEqual(tx.timeout(),.ignored)
        }
    }
    func testFailureBeforeReplyAndCancelBeforeAck() {
        var tx=CommandTransaction(command:.readVolume)
        XCTAssertEqual(tx.acknowledge(success:false),.failure(.transport))
        XCTAssertEqual(tx.receive([1,2]),.ignored)
        XCTAssertEqual(tx.cancel(),.ignored)
    }
    func testCancellationMakesEveryLateEventInert() {
        var tx=CommandTransaction(command:.readSN)
        XCTAssertEqual(tx.cancel(),.failure(.cancelled))
        XCTAssertEqual(tx.receive([0x0F,65]),.ignored)
        XCTAssertEqual(tx.acknowledge(success:true),.ignored)
        XCTAssertEqual(tx.timeout(),.ignored)
        XCTAssertEqual(tx.cancel(),.ignored)
    }
}
