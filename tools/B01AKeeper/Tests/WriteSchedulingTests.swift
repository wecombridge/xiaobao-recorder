import XCTest
import KeeperCore

final class WriteSchedulingTests:XCTestCase {
    func testWarningOnlyAcceptsReadLamp() throws {
        XCTAssertTrue(PanelWritePriority.sleepWarning.allows(.readLamp))
        XCTAssertFalse(PanelWritePriority.sleepWarning.allows(.readSN))
        XCTAssertFalse(PanelWritePriority.sleepWarning.allows(.setLamp(true)))
        XCTAssertFalse(PanelWritePriority.sleepWarning.allows(nil))
        XCTAssertTrue(PanelWritePriority.normal.allows(.readSN))
        XCTAssertEqual(try PanelCommand.readLamp.packet(),[0x16])
    }
    func testStopThenUrgentThenNormalAndACK() {
        let normal=WritePriority.panelRank(command:.readSN,priority:.normal)
        let urgent=WritePriority.panelRank(command:.readLamp,priority:.sleepWarning)
        for action in [PanelRecordAction.stop,.exit] {
            let stop=WritePriority.panelRank(command:.record(action),priority:.normal)
            XCTAssertGreaterThan(stop,urgent)
            XCTAssertEqual(WritePriority.insertionIndex(ranks:[urgent,normal],incoming:stop,front:false),0)
        }
        XCTAssertGreaterThan(urgent,normal)
        XCTAssertEqual(WritePriority.panelRank(command:.readLamp,priority:.normal),normal)
        XCTAssertFalse(WritePriority.allowsAudioACK(recording:true,stopping:false,panelNeedsWrite:true))
    }
    func testUrgentCannotPreemptStartedOperation() {
        XCTAssertFalse(WritePriority.shouldDeferActive(started:true,activeRank:0,incomingRank:1))
        XCTAssertFalse(WritePriority.shouldDeferActive(started:false,activeRank:2,incomingRank:1))
        XCTAssertFalse(WritePriority.shouldDeferActive(started:false,activeRank:1,incomingRank:1))
        XCTAssertTrue(WritePriority.shouldDeferActive(started:false,activeRank:0,incomingRank:1))
    }
    func testUnstartedSwapPreservesIdentityTransactionAndCompletion() {
        final class Job {
            let id:Int; let rank:Int; let transaction=NSObject(); var completed=false
            init(_ id:Int,_ rank:Int){self.id=id;self.rank=rank}
        }
        let ordinary=Job(1,0),urgent=Job(2,1),later=Job(3,0)
        let transaction=ordinary.transaction
        var active=ordinary;var queue=[later]
        if WritePriority.shouldDeferActive(started:false,activeRank:active.rank,incomingRank:urgent.rank) {
            queue.insert(active,at:0)
            queue.insert(urgent,at:WritePriority.insertionIndex(ranks:queue.map(\.rank),incoming:urgent.rank,front:true))
            active=queue.removeFirst()
        }
        XCTAssertTrue(active===urgent)
        XCTAssertEqual(queue.map(\.id),[1,3])
        XCTAssertTrue(queue[0]===ordinary)
        XCTAssertTrue(queue[0].transaction===transaction)
        XCTAssertFalse(ordinary.completed)
        queue[0].completed=true
        XCTAssertTrue(ordinary.completed)
    }
    func testFrontNormalCannotJumpTerminalOrUrgent() {
        XCTAssertEqual(WritePriority.insertionIndex(ranks:[2,1,0,0],incoming:0,front:true),2)
        XCTAssertEqual(WritePriority.insertionIndex(ranks:[2,1,0,0],incoming:0,front:false),4)
        XCTAssertEqual(WritePriority.insertionIndex(ranks:[2,1,0],incoming:1,front:false),2)
    }
}
