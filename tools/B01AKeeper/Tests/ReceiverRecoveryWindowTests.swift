import XCTest
import KeeperCore
final class ReceiverRecoveryWindowTests:XCTestCase {
 func testRepeatedPacketsAndNACKsCannotExtendFirstConflictDeadline(){
  var w=ReceiverRecoveryWindow();XCTAssertTrue(w.observe(pending:1,now:10));XCTAssertEqual(w.deadline,15)
  XCTAssertTrue(w.observe(pending:2,now:14));XCTAssertEqual(w.deadline,15)
  XCTAssertFalse(w.expired(now:14.99));XCTAssertTrue(w.expired(now:15))
 }
 func testRecoveryCompletesAndOnlyNewEpisodeCanHaveNewDeadline(){
  var w=ReceiverRecoveryWindow();_=w.observe(pending:1,now:2);_=w.observe(pending:0,now:3)
  XCTAssertNil(w.deadline);XCTAssertFalse(w.expired(now:20));_=w.observe(pending:1,now:21);XCTAssertEqual(w.deadline,26)
 }
 func testLateResolutionCannotEraseAnExpiredDeadline(){
  var w=ReceiverRecoveryWindow();_=w.observe(pending:1,now:1)
  XCTAssertFalse(w.observe(pending:0,now:6));XCTAssertEqual(w.deadline,6)
 }
 func testInvalidObservationCannotHideOutstandingRecovery(){
  var w=ReceiverRecoveryWindow();_=w.observe(pending:1,now:1)
  XCTAssertFalse(w.observe(pending:0,now:.nan));XCTAssertEqual(w.deadline,6)
  XCTAssertFalse(w.observe(pending:-1,now:2));XCTAssertEqual(w.deadline,6)
 }
}
