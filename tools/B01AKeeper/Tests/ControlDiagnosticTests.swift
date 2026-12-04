import Foundation
import XCTest
@testable import KeeperCore
final class ControlDiagnosticTests:XCTestCase {
 func testTypedTraceContainsOnlyBoundedProtocolMetadata()throws {
  let trace=try XCTUnwrap(ControlDiagnostic(event:"submit",now:123,opcode:0x16,urgent:true,success:nil,warningAge:0.4,writeOwner:"audio",ackDepth:3,errorDomain:"CBErrorDomain",errorCode:8,appRequested:false))
  let object=trace.exportObject
  XCTAssertEqual(object["opcode"] as? Int,22);XCTAssertEqual(object["warning_age_ms"] as? Int,400)
  XCTAssertEqual(object["error_domain"] as? String,"CBErrorDomain")
  let json=try JSONSerialization.data(withJSONObject:object);XCTAssertLessThan(json.count,1024)
  XCTAssertNil(object["payload"]);XCTAssertNil(object["SN"]);XCTAssertNil(object["device_name"])
 }
 func testIncomingBoundaryMetadataHasActionAndLengthButNoPayload()throws {
  let trace=try XCTUnwrap(ControlDiagnostic(event:"receive",now:8,opcode:11,recordAction:1,declaredBytes:0,startConfirmed:false,sessionSeen:false))
  XCTAssertEqual(trace.exportObject["declared_net_bytes"] as? Int,0)
  XCTAssertEqual(trace.exportObject["record_action"] as? Int,1)
  XCTAssertEqual(trace.exportObject["start_confirmed"] as? Bool,false)
  XCTAssertEqual(trace.exportObject["audio_session_seen"] as? Bool,false)
  XCTAssertNil(trace.exportObject["payload"])
 }
 func testRecoveryEventsLocateAbsoluteGroupsWithoutAudio()throws {
  let t=try XCTUnwrap(ControlDiagnostic(event:"receiver_recovery_started",now:1,ackGroups:2,receivedBytes:1247760,verifiedBytes:1247400,conflictGroup:3464,lastRecoveredGroup:3463))
  XCTAssertEqual(t.exportObject["conflict_group"] as? Int,3464)
  XCTAssertEqual(t.exportObject["last_recovered_group"] as? Int,3463)
  XCTAssertEqual(t.exportObject["receiver_verified_bytes"] as? Int,1247400)
  XCTAssertEqual(t.exportObject["ack_groups"] as? Int,2)
  XCTAssertNil(t.exportObject["payload"])
  let bad=try XCTUnwrap(ControlDiagnostic(event:"receiver_recovered",now:2,ackGroups:13,receivedBytes:-1,verifiedBytes:Int.max,conflictGroup:-1))
  XCTAssertNil(bad.exportObject["ack_groups"]);XCTAssertNil(bad.exportObject["receiver_received_bytes"]);XCTAssertNil(bad.exportObject["receiver_verified_bytes"]);XCTAssertNil(bad.exportObject["conflict_group"])
 }
 func testRejectUnknownEventsAndInvalidClockAndUnsafeDomain(){
  XCTAssertNil(ControlDiagnostic(event:"SN=private",now:1))
  XCTAssertNil(ControlDiagnostic(event:"submit",now:.nan))
  XCTAssertNil(ControlDiagnostic(event:"submit",now:-1))
  let t=ControlDiagnostic(event:"disconnected",now:1,writeOwner:"arbitrary-private",errorDomain:"private token with spaces")
  XCTAssertNil(t?.exportObject["error_domain"]);XCTAssertNil(t?.exportObject["write_owner"])
 }
}
