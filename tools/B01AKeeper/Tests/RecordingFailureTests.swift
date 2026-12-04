import XCTest
import KeeperCore

final class RecordingFailureTests:XCTestCase {
 func testFirstFaultRemainsAvailableAfterCleanupAndCannotBeOverwritten()throws {
  var state=RecordingFailureState()
  let f=try XCTUnwrap(RecordingFailure(now:8,code:.receiverValidation,packetLength:20,sequence:17,expectedSequence:13,observedPackets:65661,acceptedPackets:65660,receivedBytes:1244085,verifiedBytes:1243800,receiverFailure:"conflictingDuplicate"))
  XCTAssertTrue(state.capture(f));XCTAssertFalse(state.capture(try XCTUnwrap(RecordingFailure(now:9,code:.stopUnconfirmed))))
  XCTAssertEqual(state.first?.exportObject["code"] as? String,"receiver_validation")
  XCTAssertEqual(state.first?.exportObject["receiver_failure"] as? String,"conflictingDuplicate")
  XCTAssertEqual(state.first?.exportObject["observed_packets"] as? Int,65661)
  XCTAssertNil(state.first?.exportObject["payload"])
 }
 func testOnlySafeErrorDomainAndKnownReceiverErrorAreStored()throws {
  let f=try XCTUnwrap(RecordingFailure(now:1,code:.audioACKWrite,errorDomain:"CBATTErrorDomain",errorCode:13,receiverFailure:"private message",scopeFailure:"invalidClock"))
  XCTAssertEqual(f.exportObject["error_domain"] as? String,"CBATTErrorDomain")
  XCTAssertEqual(f.exportObject["error_code"] as? Int,13)
  XCTAssertNil(f.exportObject["receiver_failure"])
  XCTAssertEqual(f.exportObject["scope_failure"] as? String,"invalidClock")
  let bad=try XCTUnwrap(RecordingFailure(now:1,code:.audioNotification,errorDomain:"/Users/<example>/voice.wav"))
  XCTAssertNil(bad.exportObject["error_domain"])
  XCTAssertNil(RecordingFailure(now:.nan,code:.unclassified))
 }
 func testACKOverflowRecordsDepthAndUniqueGroupsWithoutPacketContents()throws {
  let f=try XCTUnwrap(RecordingFailure(now:1,code:.ackBacklog,ackDepth:12,ackGroups:2))
  XCTAssertEqual(f.exportObject["ack_queue_depth"] as? Int,12)
  XCTAssertEqual(f.exportObject["ack_unique_groups"] as? Int,2)
  XCTAssertNil(f.exportObject["ack_packets"])
 }
 func testResetOnlyWhenNewUserSessionIsExplicitlyCreated()throws {
  var s=RecordingFailureState();_=s.capture(try XCTUnwrap(RecordingFailure(now:1,code:.receiveStall)))
  XCTAssertNotNil(s.first);s.beginNewSession();XCTAssertNil(s.first)
 }
}
