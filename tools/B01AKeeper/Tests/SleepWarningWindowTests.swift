import XCTest
@testable import KeeperCore
final class SleepWarningWindowTests:XCTestCase {
 func testWarningHasFiveSecondWindowAndNoTenSecondThrottle(){
  var w=SleepWarningWindow();XCTAssertTrue(w.receive(now:101));XCTAssertTrue(w.needsEnqueue)
  XCTAssertTrue(w.markQueued());XCTAssertFalse(w.needsEnqueue)
  XCTAssertFalse(w.receive(now:103));XCTAssertEqual(w.firstReceivedAt,101)
  XCTAssertTrue(w.submitted(now:104));XCTAssertEqual(w.submitDelay,3)
  XCTAssertFalse(w.noteDeadlineMiss(now:110));w.complete();XCTAssertNil(w.firstReceivedAt)
  XCTAssertTrue(w.receive(now:111));XCTAssertTrue(w.needsEnqueue)
 }
 func testDeadlineReportsOnceWithoutClearingPendingOrStopping(){
  var w=SleepWarningWindow();XCTAssertTrue(w.receive(now:0));XCTAssertTrue(w.markQueued())
  XCTAssertFalse(w.noteDeadlineMiss(now:4.9));XCTAssertTrue(w.noteDeadlineMiss(now:5))
  XCTAssertFalse(w.noteDeadlineMiss(now:6));XCTAssertEqual(w.firstReceivedAt,0)
  XCTAssertTrue(w.submitted(now:7));XCTAssertEqual(w.submitDelay,7)
 }
 func testRejectInvalidTimesAndDuplicates(){
  var w=SleepWarningWindow();XCTAssertFalse(w.receive(now:.nan));XCTAssertFalse(w.receive(now:-1))
  XCTAssertFalse(w.markQueued());XCTAssertFalse(w.submitted(now:1))
  XCTAssertTrue(w.receive(now:3));XCTAssertFalse(w.submitted(now:2))
  XCTAssertTrue(w.markQueued());XCTAssertFalse(w.markQueued());XCTAssertTrue(w.submitted(now:4));XCTAssertFalse(w.submitted(now:5))
 }
}
